function Find-GitHubCliExecutable {
    $gh = Get-Command gh -ErrorAction SilentlyContinue
    if ($gh) {
        return $gh.Source
    }

    $candidates = @(
        "$env:ProgramFiles\GitHub CLI\gh.exe",
        "$env:LocalAppData\Programs\GitHub CLI\gh.exe"
    )

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }

    return $null
}

function Invoke-GitHubCli {
    param(
        [string[]]$Arguments
    )

    if (-not $script:GhPath) {
        throw "GitHub CLI nao encontrado. Execute instalar-dependencias.bat."
    }

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $lines = @(& $script:GhPath @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output = ($lines | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
    }
}

function Invoke-GitHubCliChecked {
    param(
        [string[]]$Arguments
    )

    $result = Invoke-GitHubCli -Arguments $Arguments
    if ($result.ExitCode -ne 0) {
        throw "GitHub CLI falhou: gh $($Arguments -join ' ')`n$($result.Output)"
    }
    return $result
}

function Show-InputBox {
    param(
        [string]$Prompt,
        [string]$Title,
        [string]$Default = ""
    )

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = $Title
    $dialog.Size = New-Object System.Drawing.Size(460, 175)
    $dialog.StartPosition = "CenterParent"
    $dialog.FormBorderStyle = "FixedDialog"
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false

    $label = New-Object System.Windows.Forms.Label
    $label.Text = $Prompt
    $label.Location = New-Object System.Drawing.Point(20, 20)
    $label.Size = New-Object System.Drawing.Size(410, 42)

    $textBox = New-Object System.Windows.Forms.TextBox
    $textBox.Location = New-Object System.Drawing.Point(20, 68)
    $textBox.Size = New-Object System.Drawing.Size(410, 24)
    $textBox.Text = $Default

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "OK"
    $okButton.DialogResult = "OK"
    $okButton.Location = New-Object System.Drawing.Point(245, 105)
    $okButton.Size = New-Object System.Drawing.Size(85, 30)

    $cancelButton = New-Object System.Windows.Forms.Button
    $cancelButton.Text = "Cancelar"
    $cancelButton.DialogResult = "Cancel"
    $cancelButton.Location = New-Object System.Drawing.Point(340, 105)
    $cancelButton.Size = New-Object System.Drawing.Size(90, 30)

    $dialog.Controls.AddRange(@($label, $textBox, $okButton, $cancelButton))
    $dialog.AcceptButton = $okButton
    $dialog.CancelButton = $cancelButton

    if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        return $textBox.Text.Trim()
    }
    return $null
}

function Get-ProjectChangedFiles {
    param([string]$ProjectPath)

    $result = Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("status", "--porcelain=v1")
    if (-not $result.Output) {
        return @()
    }

    $files = @()
    foreach ($line in $result.Output -split "`r?`n") {
        if ($line -match '^.. (.+)$') {
            $path = $Matches[1]
            if ($path -match ' -> ') {
                $path = ($path -split ' -> ')[-1]
            }
            $path = $path.Trim('"')
            if ($path) {
                $files += $path
            }
        }
    }
    return $files | Select-Object -Unique
}

function Show-FileSelectionDialog {
    param([string]$ProjectPath)

    $files = @(Get-ProjectChangedFiles $ProjectPath)
    if ($files.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show(
            "Nenhuma alteracao encontrada.",
            "Arquivos",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
        return [pscustomobject]@{
            Cancelled = $true
            Files = @()
        }
    }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = "Selecionar arquivos para publicar"
    $dialog.Size = New-Object System.Drawing.Size(620, 500)
    $dialog.StartPosition = "CenterParent"

    $list = New-Object System.Windows.Forms.CheckedListBox
    $list.Location = New-Object System.Drawing.Point(20, 20)
    $list.Size = New-Object System.Drawing.Size(570, 380)
    $list.Anchor = "Top, Bottom, Left, Right"
    $list.CheckOnClick = $true
    foreach ($file in $files) {
        [void]$list.Items.Add($file, $true)
    }

    $selectAll = New-Object System.Windows.Forms.Button
    $selectAll.Text = "Marcar todos"
    $selectAll.Location = New-Object System.Drawing.Point(20, 420)
    $selectAll.Size = New-Object System.Drawing.Size(120, 32)
    $selectAll.Add_Click({
        for ($index = 0; $index -lt $list.Items.Count; $index++) {
            $list.SetItemChecked($index, $true)
        }
    })

    $clearAll = New-Object System.Windows.Forms.Button
    $clearAll.Text = "Desmarcar todos"
    $clearAll.Location = New-Object System.Drawing.Point(150, 420)
    $clearAll.Size = New-Object System.Drawing.Size(130, 32)
    $clearAll.Add_Click({
        for ($index = 0; $index -lt $list.Items.Count; $index++) {
            $list.SetItemChecked($index, $false)
        }
    })

    $okButton = New-Object System.Windows.Forms.Button
    $okButton.Text = "Usar selecionados"
    $okButton.DialogResult = "OK"
    $okButton.Location = New-Object System.Drawing.Point(430, 420)
    $okButton.Size = New-Object System.Drawing.Size(160, 32)

    $dialog.Controls.AddRange(@($list, $selectAll, $clearAll, $okButton))
    $dialog.AcceptButton = $okButton

    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) {
        return [pscustomobject]@{
            Cancelled = $true
            Files = @()
        }
    }

    $selected = @()
    foreach ($index in $list.CheckedIndices) {
        $selected += [string]$list.Items[$index]
    }
    return [pscustomobject]@{
        Cancelled = $false
        Files = $selected
    }
}

function Find-SensitiveFiles {
    param(
        [string]$ProjectPath,
        [string[]]$Files = @()
    )

    if (-not $PSBoundParameters.ContainsKey("Files")) {
        $Files = @(Get-ProjectChangedFiles $ProjectPath)
    }

    $namePatterns = @(
        '\.(env|pem|key|p12|pfx)$',
        '(^|[/\\])(id_(rsa|dsa|ecdsa|ed25519)|credentials?|secrets?)($|[/\\])',
        '(password|passwd|token|private[_-]?key)'
    )
    $contentPatterns = @(
        '(?i)(password|passwd|api[_-]?key|secret|access[_-]?token|private[_-]?key)\s*[:=]\s*["''][^"'']+',
        '(?i)-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----'
    )

    $warnings = @()
    foreach ($file in $Files) {
        $fullPath = Join-Path $ProjectPath $file
        if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            continue
        }

        $nameWarning = $false
        foreach ($pattern in $namePatterns) {
            if ($file -match $pattern) {
                $nameWarning = $true
                break
            }
        }

        $contentWarning = $false
        if ((Get-Item -LiteralPath $fullPath).Length -le 2MB) {
            $content = [System.IO.File]::ReadAllText($fullPath)
            foreach ($pattern in $contentPatterns) {
                if ($content -match $pattern) {
                    $contentWarning = $true
                    break
                }
            }
        }

        if ($nameWarning -or $contentWarning) {
            $warnings += [pscustomobject]@{
                File = $file
                Reason = if ($nameWarning) { "nome suspeito" } else { "conteudo suspeito" }
            }
        }
    }
    return $warnings
}

function Get-DryRunReport {
    param([string]$ProjectPath)

    $status = Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("status", "--short", "--branch")
    $diff = Invoke-Git -ProjectPath $ProjectPath -Arguments @("diff", "--stat", "HEAD")
    if ($diff.ExitCode -ne 0) {
        $diff = Invoke-Git -ProjectPath $ProjectPath -Arguments @("diff", "--stat")
    }
    $sensitive = @(Find-SensitiveFiles $ProjectPath)

    $lines = @(
        "SIMULACAO - nenhuma alteracao sera feita",
        "",
        $status.Output
    )
    if ($diff.Output) {
        $lines += "", "Resumo das alteracoes:", $diff.Output
    }
    if ($sensitive.Count -gt 0) {
        $lines += "", "Arquivos sensiveis detectados:"
        foreach ($item in $sensitive) {
            $lines += " - $($item.File) [$($item.Reason)]"
        }
    } else {
        $lines += "", "Nenhum arquivo sensivel detectado."
    }
    return ($lines -join [Environment]::NewLine)
}

function Invoke-GitHubAuthentication {
    if (-not $script:GhPath) {
        throw "GitHub CLI nao encontrado."
    }
    Start-Process -FilePath $script:GhPath -ArgumentList @("auth", "login", "--web") -Wait
}

function New-GitHubRepository {
    param([string]$ProjectPath)

    $name = Show-InputBox -Prompt "Nome do repositorio:" -Title "Criar repositorio no GitHub"
    if (-not $name) {
        return
    }
    $private = [System.Windows.Forms.MessageBox]::Show(
        "Deseja criar o repositorio como privado?",
        "Visibilidade",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )

    $visibility = if ($private -eq [System.Windows.Forms.DialogResult]::Yes) { "--private" } else { "--public" }
    [void](Invoke-GitHubCliChecked -Arguments @("repo", "create", $name, $visibility))
    $urlResult = Invoke-GitHubCliChecked -Arguments @(
        "repo", "view", $name, "--json", "url", "--jq", ".url"
    )
    $url = $urlResult.Output.Trim()
    if (-not $url) {
        throw "Nao foi possivel obter a URL do repositorio criado."
    }

    $existingRemote = Invoke-Git -ProjectPath $ProjectPath -Arguments @("remote", "get-url", "origin")
    if ($existingRemote.ExitCode -eq 0) {
        [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("remote", "set-url", "origin", $url))
    } else {
        [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("remote", "add", "origin", $url))
    }
    return $url
}

function New-GitHubRelease {
    param([string]$ProjectPath)

    $version = Show-InputBox -Prompt "Versao/tag (ex.: 1.2.0):" -Title "Criar tag e Release"
    if (-not $version) {
        return
    }
    $tag = if ($version -match '^v') { $version } else { "v$version" }
    $notes = Show-InputBox -Prompt "Notas da Release:" -Title "Criar tag e Release"
    if ($null -eq $notes) {
        return
    }

    [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("tag", "-a", $tag, "-m", "Release $tag"))
    [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("push", "origin", $tag))
    [void](Invoke-GitHubCliChecked -Arguments @(
        "release", "create", $tag, "--title", $tag, "--notes", $notes
    ))
    return $tag
}

function Get-GitHistory {
    param([string]$ProjectPath)

    $result = Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @(
        "log", "--oneline", "--decorate", "--graph", "-15"
    )
    return $result.Output
}

function Invoke-BranchOperation {
    param(
        [string]$ProjectPath,
        [ValidateSet("create", "switch", "delete")]
        [string]$Operation
    )

    $prompt = switch ($Operation) {
        "create" { "Nome do novo branch:" }
        "switch" { "Nome do branch para trocar:" }
        "delete" { "Nome do branch para excluir:" }
    }
    $branch = Show-InputBox -Prompt $prompt -Title "Gerenciar branches"
    if (-not $branch) {
        return
    }

    switch ($Operation) {
        "create" {
            [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("switch", "-c", $branch))
        }
        "switch" {
            [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("switch", $branch))
        }
        "delete" {
            $confirm = [System.Windows.Forms.MessageBox]::Show(
                "Excluir o branch '$branch'?",
                "Excluir branch",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
                return
            }
            [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("branch", "-D", $branch))
        }
    }
    return $branch
}

function Get-ProfilePath {
    $directory = Join-Path $env:APPDATA "GitPublisher"
    if (-not (Test-Path -LiteralPath $directory)) {
        [void](New-Item -ItemType Directory -Path $directory)
    }
    return Join-Path $directory "profiles.json"
}

function Get-SavedProfiles {
    $path = Get-ProfilePath
    if (-not (Test-Path -LiteralPath $path)) {
        return @()
    }
    $profiles = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    return @($profiles.PSObject.Properties.Name)
}

function Save-ProjectProfile {
    param([pscustomobject]$Data)

    $name = Show-InputBox -Prompt "Nome do perfil:" -Title "Salvar perfil"
    if (-not $name) {
        return
    }
    $path = Get-ProfilePath
    $profiles = if (Test-Path -LiteralPath $path) {
        Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    } else {
        [pscustomobject]@{}
    }
    $profiles | Add-Member -NotePropertyName $name -NotePropertyValue $Data -Force
    $profiles | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $path -Encoding UTF8
}

function Load-ProjectProfile {
    $profiles = @(Get-SavedProfiles)
    if ($profiles.Count -eq 0) {
        throw "Nenhum perfil salvo."
    }
    $name = Show-InputBox -Prompt "Perfil ($($profiles -join ', ')):" -Title "Carregar perfil"
    if (-not $name) {
        return $null
    }
    $path = Get-ProfilePath
    $all = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    return $all.PSObject.Properties[$name].Value
}

function Suggest-CommitMessage {
    param([string]$ProjectPath)

    $files = @(Get-ProjectChangedFiles $ProjectPath)
    if ($files.Count -eq 0) {
        return "Atualizacao do projeto"
    }

    $joined = ($files -join "`n").ToLowerInvariant()
    if ($joined -match 'readme|docs?|\.md$') {
        return "docs: atualiza documentacao"
    }
    if ($joined -match 'test|spec') {
        return "test: ajusta testes"
    }
    if ($joined -match 'package\.json|requirements|pyproject|csproj') {
        return "chore: atualiza dependencias"
    }
    if ($joined -match '\.(ps1|bat|cmd|sh)$') {
        return "chore: ajusta scripts"
    }
    return "feat: atualiza projeto"
}

function Ensure-BasicProjectFiles {
    param([string]$ProjectPath)

    $created = @()
    $gitignorePath = Join-Path $ProjectPath ".gitignore"
    if (-not (Test-Path -LiteralPath $gitignorePath)) {
        @(
            ".env",
            "*.key",
            "*.pem",
            ".vs/",
            ".vscode/",
            "bin/",
            "obj/",
            "node_modules/",
            "dist/",
            "build/",
            "__pycache__/",
            "*.pyc",
            ".pytest_cache/",
            ".venv/",
            "venv/"
        ) | Set-Content -LiteralPath $gitignorePath -Encoding UTF8
        $created += ".gitignore"
    }

    $readmePath = Join-Path $ProjectPath "README.md"
    if (-not (Test-Path -LiteralPath $readmePath)) {
        $name = Split-Path -Leaf $ProjectPath
        @(
            "# $name",
            "",
            "Projeto publicado com o Assistente GitHub.",
            "",
            "## Como executar",
            "",
            "Consulte os arquivos do projeto para instrucoes de instalacao e execucao."
        ) | Set-Content -LiteralPath $readmePath -Encoding UTF8
        $created += "README.md"
    }

    $licensePath = Join-Path $ProjectPath "LICENSE"
    if (-not (Test-Path -LiteralPath $licensePath)) {
        $identity = Get-GitIdentity
        $owner = if ($identity.Name) { $identity.Name } else { "Autor" }
        $year = (Get-Date).Year
        @(
            "MIT License",
            "",
            "Copyright (c) $year $owner",
            "",
            "Permission is hereby granted, free of charge, to any person obtaining a copy",
            "of this software and associated documentation files (the `"Software`"), to deal",
            "in the Software without restriction, including without limitation the rights",
            "to use, copy, modify, merge, publish, distribute, sublicense, and/or sell",
            "copies of the Software, and to permit persons to whom the Software is",
            "furnished to do so, subject to the following conditions:",
            "",
            "The above copyright notice and this permission notice shall be included in",
            "all copies or substantial portions of the Software.",
            "",
            "THE SOFTWARE IS PROVIDED `"AS IS`", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR",
            "IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,",
            "FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE",
            "AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER",
            "LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,",
            "OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN",
            "THE SOFTWARE."
        ) | Set-Content -LiteralPath $licensePath -Encoding UTF8
        $created += "LICENSE"
    }
    return $created
}

function New-CIWorkflow {
    param([string]$ProjectPath)

    $workflowDirectory = Join-Path $ProjectPath ".github\workflows"
    $workflowPath = Join-Path $workflowDirectory "ci.yml"
    if (Test-Path -LiteralPath $workflowPath) {
        throw "O workflow .github/workflows/ci.yml ja existe."
    }
    if (-not (Test-Path -LiteralPath $workflowDirectory)) {
        [void](New-Item -ItemType Directory -Path $workflowDirectory -Force)
    }

    if (Test-Path -LiteralPath (Join-Path $ProjectPath "package.json")) {
        $workflow = @(
            "name: CI",
            "on: [push, pull_request]",
            "jobs:",
            "  build:",
            "    runs-on: ubuntu-latest",
            "    steps:",
            "      - uses: actions/checkout@v4",
            "      - uses: actions/setup-node@v4",
            "        with:",
            "          node-version: 20",
            "      - run: npm ci",
            "      - run: npm test"
        )
    } elseif (Test-Path -LiteralPath (Join-Path $ProjectPath "pyproject.toml")) {
        $workflow = @(
            "name: CI",
            "on: [push, pull_request]",
            "jobs:",
            "  build:",
            "    runs-on: ubuntu-latest",
            "    steps:",
            "      - uses: actions/checkout@v4",
            "      - uses: actions/setup-python@v5",
            "        with:",
            "          python-version: 3.x",
            "      - run: pip install .",
            "      - run: pytest"
        )
    } elseif (Get-ChildItem -LiteralPath $ProjectPath -Filter "*.csproj" -File -ErrorAction SilentlyContinue) {
        $workflow = @(
            "name: CI",
            "on: [push, pull_request]",
            "jobs:",
            "  build:",
            "    runs-on: ubuntu-latest",
            "    steps:",
            "      - uses: actions/checkout@v4",
            "      - uses: actions/setup-dotnet@v4",
            "      - run: dotnet restore",
            "      - run: dotnet build --no-restore",
            "      - run: dotnet test --no-build"
        )
    } else {
        throw "Tipo de projeto nao reconhecido para gerar workflow."
    }

    $workflow | Set-Content -LiteralPath $workflowPath -Encoding UTF8
    return $workflowPath
}

function Configure-GitLfs {
    param([string]$ProjectPath)

    $pattern = Show-InputBox -Prompt "Padrao para Git LFS (ex.: *.zip):" -Title "Configurar Git LFS"
    if (-not $pattern) {
        return
    }
    [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("lfs", "install"))
    [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("lfs", "track", $pattern))
    return $pattern
}

function New-ProjectBackup {
    param([string]$ProjectPath)

    $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $backupDirectory = [Environment]::GetFolderPath([Environment+SpecialFolder]::Desktop)
    $backupPath = Join-Path $backupDirectory "backup-$timestamp.bundle"
    [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("bundle", "create", $backupPath, "--all"))
    return $backupPath
}

function Undo-LastLocalCommit {
    param([string]$ProjectPath)

    $confirm = [System.Windows.Forms.MessageBox]::Show(
        "Desfazer o ultimo commit local mantendo as alteracoes?",
        "Desfazer commit",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning
    )
    if ($confirm -ne [System.Windows.Forms.DialogResult]::Yes) {
        return
    }
    [void](Invoke-GitChecked -ProjectPath $ProjectPath -Arguments @("reset", "--soft", "HEAD~1"))
}
