$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$script:GitPath = $null
$script:GhPath = $null
$script:ProjectRoot = Split-Path $PSScriptRoot -Parent
$script:VersionFileName = "VERSION"
$script:SelectedFiles = $null

. (Join-Path $PSScriptRoot "publicar-no-github-avancado.ps1")

$folderPickerSource = @"
using System;
using System.Runtime.InteropServices;

namespace GitPublisher
{
    [ComImport]
    [Guid("42f85136-db7e-439c-85f1-e4075d135fc8")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IFileDialog
    {
        [PreserveSig] int Show(IntPtr parent);
        void SetFileTypes(uint count, IntPtr filters);
        void SetFileTypeIndex(uint index);
        void GetFileTypeIndex(out uint index);
        void Advise(IntPtr events, out uint cookie);
        void Unadvise(uint cookie);
        void SetOptions(uint options);
        void GetOptions(out uint options);
        void SetDefaultFolder(IntPtr folder);
        void SetFolder(IntPtr folder);
        void GetFolder(out IntPtr folder);
        void GetCurrentSelection(out IntPtr item);
        void SetFileName([MarshalAs(UnmanagedType.LPWStr)] string name);
        void GetFileName(out IntPtr name);
        void SetTitle([MarshalAs(UnmanagedType.LPWStr)] string title);
        void SetOkButtonLabel([MarshalAs(UnmanagedType.LPWStr)] string label);
        void SetFileNameLabel([MarshalAs(UnmanagedType.LPWStr)] string label);
        void GetResult(out IShellItem item);
        void AddPlace(IntPtr item, uint alignment);
        void SetDefaultExtension([MarshalAs(UnmanagedType.LPWStr)] string extension);
        void Close(int result);
        void SetClientGuid(ref Guid guid);
        void ClearClientData();
        void SetFilter(IntPtr filter);
    }

    [ComImport]
    [Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItem
    {
        void BindToHandler(IntPtr bindingContext, ref Guid handlerId, ref Guid interfaceId, out IntPtr result);
        void GetParent(out IShellItem parent);
        void GetDisplayName(uint displayNameType, out IntPtr name);
        void GetAttributes(uint mask, out uint attributes);
        void Compare(IShellItem item, uint hint, out int order);
    }

    [ComImport]
    [Guid("DC1C5A9C-E88A-4DDE-A5A1-60F82A20AEF7")]
    class FileOpenDialogComObject
    {
    }

    public static class FolderPicker
    {
        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();

        public static string SelectFolder(IntPtr owner, string title)
        {
            IFileDialog dialog = (IFileDialog)new FileOpenDialogComObject();
            try
            {
                uint options;
                dialog.GetOptions(out options);
                dialog.SetOptions(options | 0x8 | 0x20 | 0x40 | 0x800);
                dialog.SetTitle(title);
                dialog.SetOkButtonLabel("Selecionar pasta");

                IntPtr parent = owner == IntPtr.Zero ? GetForegroundWindow() : owner;
                int result = dialog.Show(parent);
                if (result == unchecked((int)0x800704C7))
                    return null;
                Marshal.ThrowExceptionForHR(result);

                IShellItem item;
                dialog.GetResult(out item);
                try
                {
                    IntPtr name;
                    item.GetDisplayName(0x80058000, out name);
                    try
                    {
                        return Marshal.PtrToStringUni(name);
                    }
                    finally
                    {
                        Marshal.FreeCoTaskMem(name);
                    }
                }
                finally
                {
                    Marshal.ReleaseComObject(item);
                }
            }
            finally
            {
                Marshal.ReleaseComObject(dialog);
            }
        }
    }
}
"@
Add-Type -TypeDefinition $folderPickerSource -Language CSharp

function Find-GitExecutable {
    $git = Get-Command git -ErrorAction SilentlyContinue
    if ($git) {
        return $git.Source
    }

    $candidates = @(
        "$env:ProgramFiles\Git\cmd\git.exe",
        "$env:LocalAppData\Programs\Git\cmd\git.exe",
        "${env:ProgramFiles(x86)}\Git\cmd\git.exe"
    )

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }
    }

    return $null
}

function Invoke-Git {
    param(
        [string]$ProjectPath,
        [string[]]$Arguments
    )

    if (-not $script:GitPath) {
        throw "Git nao encontrado. Execute scripts\instalar-dependencias.bat primeiro."
    }

    $previousErrorActionPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = "Continue"
        $lines = @(& $script:GitPath -C $ProjectPath @Arguments 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    $output = ($lines | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine

    return [pscustomobject]@{
        ExitCode = $exitCode
        Output = $output.Trim()
    }
}

function Invoke-GitChecked {
    param(
        [string]$ProjectPath,
        [string[]]$Arguments
    )

    $result = Invoke-Git -ProjectPath $ProjectPath -Arguments $Arguments
    if ($result.ExitCode -ne 0) {
        $details = if ($result.Output) { "`n$($result.Output)" } else { "" }
        throw "Comando Git falhou: git $($Arguments -join ' ')$details"
    }
    return $result
}

function Resolve-ProjectDirectory {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        throw "Informe a pasta do projeto."
    }
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        throw "A pasta do projeto nao existe."
    }

    return (Resolve-Path -LiteralPath $Path).ProviderPath
}

function Get-ProjectVersionInfo {
    param([string]$ProjectPath)

    $repositoryRootResult = Invoke-Git -ProjectPath $ProjectPath -Arguments @("rev-parse", "--show-toplevel")
    $repositoryRoot = if ($repositoryRootResult.ExitCode -eq 0 -and $repositoryRootResult.Output) {
        [System.IO.Path]::GetFullPath($repositoryRootResult.Output)
    } else {
        $ProjectPath
    }
    $candidateRoots = @($ProjectPath, $repositoryRoot) | Select-Object -Unique

    foreach ($root in $candidateRoots) {
        foreach ($manifestName in @("package.json", "composer.json")) {
            $manifestPath = Join-Path $root $manifestName
            if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
                continue
            }

            try {
                $manifest = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8) |
                    ConvertFrom-Json -ErrorAction Stop
            } catch {
                throw "Nao foi possivel ler a versao em $manifestName`: $($_.Exception.Message)"
            }
            $versionProperty = $manifest.PSObject.Properties |
                Where-Object { $_.Name -ieq "version" } |
                Select-Object -First 1
            if ($versionProperty -and -not [string]::IsNullOrWhiteSpace([string]$versionProperty.Value)) {
                return [pscustomobject]@{
                    Current = ([string]$versionProperty.Value).Trim()
                    Source = $manifestName
                    Path = $manifestPath
                    Format = "Json"
                    Property = "version"
                    Section = ""
                    RepositoryRoot = $repositoryRoot
                }
            }
        }

        foreach ($tomlSource in @(
            @{ Name = "pyproject.toml"; Sections = @("project", "tool.poetry") },
            @{ Name = "Cargo.toml"; Sections = @("package") }
        )) {
            $tomlPath = Join-Path $root $tomlSource.Name
            if (-not (Test-Path -LiteralPath $tomlPath -PathType Leaf)) {
                continue
            }

            $section = ""
            foreach ($line in [System.IO.File]::ReadAllLines($tomlPath)) {
                $sectionMatch = [regex]::Match($line, '^\s*\[(?<section>[^\]]+)\]')
                if ($sectionMatch.Success) {
                    $section = $sectionMatch.Groups["section"].Value.Trim()
                    continue
                }
                if ($tomlSource.Sections -notcontains $section) {
                    continue
                }

                $versionMatch = [regex]::Match($line, '^\s*version\s*=\s*"(?<version>[^"]+)"')
                if (-not $versionMatch.Success) {
                    $versionMatch = [regex]::Match($line, "^\s*version\s*=\s*'(?<version>[^']+)'")
                }
                if ($versionMatch.Success) {
                    return [pscustomobject]@{
                        Current = $versionMatch.Groups["version"].Value
                        Source = $tomlSource.Name
                        Path = $tomlPath
                        Format = "Toml"
                        Property = "version"
                        Section = $section
                        RepositoryRoot = $repositoryRoot
                    }
                }
            }
        }

        $projectFile = Get-ChildItem -LiteralPath $root -Filter "*.csproj" -File -ErrorAction SilentlyContinue |
            Select-Object -First 1
        if ($projectFile) {
            $projectFileText = [System.IO.File]::ReadAllText($projectFile.FullName, [System.Text.Encoding]::UTF8)
            $projectVersion = [regex]::Match(
                $projectFileText,
                '(?is)<(?<tag>Version|VersionPrefix)\s*>(?<version>[^<]+)</\k<tag>\s*>'
            )
            if ($projectVersion.Success) {
                return [pscustomobject]@{
                    Current = $projectVersion.Groups["version"].Value.Trim()
                    Source = $projectFile.Name
                    Path = $projectFile.FullName
                    Format = "Xml"
                    Property = $projectVersion.Groups["tag"].Value
                    Section = ""
                    RepositoryRoot = $repositoryRoot
                }
            }
        }
    }

    foreach ($root in $candidateRoots) {
        $versionPath = Join-Path $root $script:VersionFileName
        if (Test-Path -LiteralPath $versionPath -PathType Leaf) {
            $currentVersion = [System.IO.File]::ReadAllText($versionPath).Trim()
            if (-not $currentVersion) {
                throw "O arquivo VERSION esta vazio."
            }
            return [pscustomobject]@{
                Current = $currentVersion
                Source = $script:VersionFileName
                Path = $versionPath
                Format = "Text"
                Property = ""
                Section = ""
                RepositoryRoot = $repositoryRoot
            }
        }
    }

    $committedVersion = Invoke-Git -ProjectPath $repositoryRoot -Arguments @("show", "HEAD:VERSION")
    if ($committedVersion.ExitCode -eq 0 -and $committedVersion.Output) {
        return [pscustomobject]@{
            Current = $committedVersion.Output.Trim()
            Source = $script:VersionFileName
            Path = (Join-Path $repositoryRoot $script:VersionFileName)
            Format = "Text"
            Property = ""
            Section = ""
            RepositoryRoot = $repositoryRoot
        }
    }

    return [pscustomobject]@{
        Current = $null
        Source = $script:VersionFileName
        Path = (Join-Path $repositoryRoot $script:VersionFileName)
        Format = "Text"
        Property = ""
        Section = ""
        RepositoryRoot = $repositoryRoot
    }
}

function Set-ProjectVersion {
    param(
        [pscustomobject]$VersionInfo,
        [string]$Version
    )

    $path = $VersionInfo.Path
    $updatedContent = $null

    switch ($VersionInfo.Format) {
        "Json" {
            $content = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $match = [regex]::Match($content, '(?i)("version"\s*:\s*")[^"]*(")')
            if (-not $match.Success) {
                throw "Nao foi possivel localizar o campo version em $($VersionInfo.Source)."
            }
            $updatedContent = $content.Substring(0, $match.Index) +
                $match.Groups[1].Value + $Version + $match.Groups[2].Value +
                $content.Substring($match.Index + $match.Length)
        }
        "Toml" {
            $content = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $newline = if ($content.Contains("`r`n")) { "`r`n" } elseif ($content.Contains("`r")) { "`r" } else { "`n" }
            $lines = [regex]::Split($content, "\r\n|\n|\r")
            $section = ""
            $found = $false
            for ($index = 0; $index -lt $lines.Length; $index++) {
                $sectionMatch = [regex]::Match($lines[$index], '^\s*\[(?<section>[^\]]+)\]')
                if ($sectionMatch.Success) {
                    $section = $sectionMatch.Groups["section"].Value.Trim()
                    continue
                }
                if ($section -ne $VersionInfo.Section) {
                    continue
                }

                $match = [regex]::Match(
                    $lines[$index],
                    '^(?<prefix>\s*version\s*=\s*")(?<old>[^"]*)(?<suffix>".*)$'
                )
                if (-not $match.Success) {
                    $match = [regex]::Match(
                        $lines[$index],
                        "^(?<prefix>\s*version\s*=\s*')(?<old>[^']*)(?<suffix>'.*)$"
                    )
                }
                if ($match.Success) {
                    $lines[$index] = $match.Groups["prefix"].Value + $Version + $match.Groups["suffix"].Value
                    $found = $true
                    break
                }
            }
            if (-not $found) {
                throw "Nao foi possivel atualizar a versao em $($VersionInfo.Source)."
            }
            $updatedContent = [string]::Join($newline, $lines)
        }
        "Xml" {
            $content = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
            $tag = [regex]::Escape($VersionInfo.Property)
            $match = [regex]::Match($content, "(?is)(<$tag\s*>)[^<]*(</$tag\s*>)")
            if (-not $match.Success) {
                throw "Nao foi possivel atualizar a versao em $($VersionInfo.Source)."
            }
            $updatedContent = $content.Substring(0, $match.Index) +
                $match.Groups[1].Value + $Version + $match.Groups[2].Value +
                $content.Substring($match.Index + $match.Length)
        }
        default {
            [System.IO.File]::WriteAllText(
                $path,
                "$Version`r`n",
                [System.Text.Encoding]::ASCII
            )
            return
        }
    }

    $utf8WithoutBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($path, $updatedContent, $utf8WithoutBom)
}

function Get-GitIdentity {
    $name = Invoke-Git -ProjectPath $script:ProjectRoot -Arguments @("config", "--global", "--get", "user.name")
    $email = Invoke-Git -ProjectPath $script:ProjectRoot -Arguments @("config", "--global", "--get", "user.email")

    return [pscustomobject]@{
        Name = if ($name.ExitCode -eq 0) { $name.Output } else { "" }
        Email = if ($email.ExitCode -eq 0) { $email.Output } else { "" }
    }
}

function Get-ProjectInfo {
    param([string]$Path)

    $projectPath = Resolve-ProjectDirectory $Path
    $repository = Invoke-Git -ProjectPath $projectPath -Arguments @("rev-parse", "--is-inside-work-tree")
    $isRepository = $repository.ExitCode -eq 0
    $identity = Get-GitIdentity
    $branch = "main"
    $remote = ""
    $name = $identity.Name
    $email = $identity.Email

    if ($isRepository) {
        $branchResult = Invoke-Git -ProjectPath $projectPath -Arguments @("symbolic-ref", "--short", "HEAD")
        if ($branchResult.ExitCode -eq 0 -and $branchResult.Output) {
            $branch = $branchResult.Output
        }

        $remoteResult = Invoke-Git -ProjectPath $projectPath -Arguments @("remote", "get-url", "origin")
        if ($remoteResult.ExitCode -eq 0) {
            $remote = $remoteResult.Output
            if ($remote -match '^https?://[^/]*@') {
                $remote = ""
            }
        }

        $nameResult = Invoke-Git -ProjectPath $projectPath -Arguments @("config", "--local", "--get", "user.name")
        $emailResult = Invoke-Git -ProjectPath $projectPath -Arguments @("config", "--local", "--get", "user.email")
        if ($nameResult.ExitCode -eq 0) { $name = $nameResult.Output }
        if ($emailResult.ExitCode -eq 0) { $email = $emailResult.Output }
    }

    return [pscustomobject]@{
        ProjectPath = $projectPath
        IsRepository = $isRepository
        Branch = $branch
        Remote = $remote
        Name = $name
        Email = $email
        Version = (Get-ProjectVersionInfo $projectPath)
    }
}

function Test-RemoteUrl {
    param([string]$Url)

    if ($Url -match '^https?://[^/]*@') {
        throw "A URL nao deve conter usuario, senha ou token. Use o Git Credential Manager ou SSH."
    }
    if ($Url -match '^git://') {
        throw "Use HTTPS com o Git Credential Manager ou autentique-se por SSH."
    }
    if ($Url -match '^[^/]+@[^:]+:') {
        return
    }
    if ($Url -match '^https://github\.com/.+/.+(\.git)?/?$') {
        return
    }
    throw "Informe uma URL HTTPS ou SSH valida do GitHub."
}

function Get-Review {
    param([string]$Path)

    $projectPath = Resolve-ProjectDirectory $Path
    $repo = Invoke-Git -ProjectPath $projectPath -Arguments @("rev-parse", "--is-inside-work-tree")
    if ($repo.ExitCode -ne 0) {
        return "Pasta ainda nao possui repositorio Git. Os arquivos dessa pasta serao adicionados no primeiro commit."
    }

    $status = Invoke-GitChecked -ProjectPath $projectPath -Arguments @("status", "--short", "--branch")
    $diff = Invoke-Git -ProjectPath $projectPath -Arguments @("diff", "--stat", "HEAD")
    if ($diff.ExitCode -ne 0) {
        $diff = Invoke-Git -ProjectPath $projectPath -Arguments @("diff", "--stat")
    }

    $output = $status.Output
    if ($diff.Output) {
        $output += [Environment]::NewLine + [Environment]::NewLine + $diff.Output
    }
    if (-not $output) {
        $output = "Nenhuma alteracao encontrada."
    }

    return $output
}

function Publish-Project {
    param([pscustomobject]$Data)

    $projectPath = Resolve-ProjectDirectory ([string]$Data.projectPath)
    $remoteUrl = ([string]$Data.remoteUrl).Trim()
    $branch = ([string]$Data.branch).Trim()
    $name = ([string]$Data.name).Trim()
    $email = ([string]$Data.email).Trim()
    $message = ([string]$Data.message).Trim()
    $requestedVersion = ([string]$Data.version).Trim()

    if (-not $branch) { throw "Informe o nome do ramo." }
    if (-not $message) { $message = "Atualizacao do projeto" }
    if ($requestedVersion -and $requestedVersion -notmatch '^(0|[1-9]\d*)(\.(0|[1-9]\d*)){0,2}$') {
        throw "A versao precisa seguir o formato 1, 1.1 ou 1.1.1."
    }
    $branchCheck = Invoke-Git -ProjectPath $projectPath -Arguments @("check-ref-format", "--branch", $branch)
    if ($branchCheck.ExitCode -ne 0) { throw "O nome do ramo informado e invalido." }
    if ($remoteUrl) { Test-RemoteUrl $remoteUrl }

    $repository = Invoke-Git -ProjectPath $projectPath -Arguments @("rev-parse", "--is-inside-work-tree")
    if ($repository.ExitCode -ne 0) {
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("init"))
    }

    $existingRemote = Invoke-Git -ProjectPath $projectPath -Arguments @("remote", "get-url", "origin")
    if ($remoteUrl) {
        if ($existingRemote.ExitCode -eq 0) {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("remote", "set-url", "origin", $remoteUrl))
        } else {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("remote", "add", "origin", $remoteUrl))
        }
    } elseif ($existingRemote.ExitCode -ne 0) {
        throw "Informe a URL do repositorio GitHub."
    } elseif ($existingRemote.Output -match '^https?://[^/]*@') {
        throw "A URL salva em origin contem credenciais. Altere-a para uma URL sem senha ou token."
    }

    if ($name) {
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("config", "--local", "user.name", $name))
    }
    if ($email) {
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("config", "--local", "user.email", $email))
    }

    $unmerged = Invoke-Git -ProjectPath $projectPath -Arguments @("diff", "--name-only", "--diff-filter=U")
    if ($unmerged.ExitCode -eq 0 -and $unmerged.Output) {
        throw "Existem conflitos Git pendentes. Resolva-os antes de publicar."
    }
    foreach ($stateName in @("rebase-merge", "rebase-apply")) {
        $statePathResult = Invoke-Git -ProjectPath $projectPath -Arguments @("rev-parse", "--git-path", $stateName)
        if ($statePathResult.ExitCode -eq 0) {
            $statePath = [System.IO.Path]::GetFullPath((Join-Path $projectPath $statePathResult.Output))
            if (Test-Path -LiteralPath $statePath) {
                throw "Existe um rebase em andamento. Conclua-o pelo Git antes de publicar novamente."
            }
        }
    }

    $versionInfo = $null
    if ($requestedVersion) {
        $versionInfo = Get-ProjectVersionInfo $projectPath
        Set-ProjectVersion -VersionInfo $versionInfo -Version $requestedVersion
    }

    $selectedFiles = $Data.selectedFiles
    if ($null -ne $selectedFiles) {
        $head = Invoke-Git -ProjectPath $projectPath -Arguments @("rev-parse", "--verify", "HEAD")
        if ($head.ExitCode -eq 0) {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("reset", "--mixed", "HEAD"))
        } else {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @(
                "rm", "--cached", "-r", "-q", "--ignore-unmatch", "."
            ))
        }
        if (@($selectedFiles).Count -gt 0) {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments (
                @("add", "--") + @($selectedFiles)
            ))
        }
    } else {
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("add", "-A"))
    }
    if ($requestedVersion) {
        $versionDirectory = Split-Path -Parent $versionInfo.Path
        $versionFile = Split-Path -Leaf $versionInfo.Path
        [void](Invoke-GitChecked -ProjectPath $versionDirectory -Arguments @("add", "--", $versionFile))
    }
    $stagedDiff = Invoke-Git -ProjectPath $projectPath -Arguments @("diff", "--cached", "--quiet")
    $versionUsed = $null

    if ($stagedDiff.ExitCode -eq 1) {
        $commitMessage = $message
        if ($requestedVersion) {
            $versionUsed = $requestedVersion
            $commitMessage = "v$versionUsed - $message"
        }
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("commit", "-m", $commitMessage))
    } elseif ($stagedDiff.ExitCode -ne 0) {
        throw "Nao foi possivel verificar as alteracoes preparadas."
    }

    $currentBranch = Invoke-Git -ProjectPath $projectPath -Arguments @("symbolic-ref", "--short", "HEAD")
    if ($currentBranch.ExitCode -ne 0 -or $currentBranch.Output -ne $branch) {
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("branch", "-M", $branch))
    }

    $remoteHeads = Invoke-GitChecked -ProjectPath $projectPath -Arguments @("ls-remote", "--heads", "origin", "refs/heads/$branch")
    if ($remoteHeads.Output) {
        [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @(
            "fetch",
            "origin",
            "+refs/heads/${branch}:refs/remotes/origin/${branch}"
        ))

        $mergeBase = Invoke-Git -ProjectPath $projectPath -Arguments @(
            "merge-base",
            "HEAD",
            "refs/remotes/origin/$branch"
        )
        if ($mergeBase.ExitCode -eq 0) {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @("pull", "--rebase", "origin", $branch))
        } elseif ($mergeBase.ExitCode -eq 1) {
            [void](Invoke-GitChecked -ProjectPath $projectPath -Arguments @(
                "pull",
                "--no-rebase",
                "--allow-unrelated-histories",
                "origin",
                $branch
            ))
        } else {
            throw "Nao foi possivel comparar os historicos local e remoto."
        }
    }

    $push = Invoke-GitChecked -ProjectPath $projectPath -Arguments @(
        "push",
        "-u",
        "origin",
        "HEAD:refs/heads/$branch"
    )

    return [pscustomobject]@{
        Version = $versionUsed
        Output = $push.Output
    }
}

if ($env:GIT_PUBLISHER_CORE_ONLY -eq "1") {
    $script:GitPath = Find-GitExecutable
    if (-not $script:GitPath) {
        [Console]::Error.WriteLine("Git nao encontrado.")
        exit 1
    }

    try {
        $data = $env:GIT_PUBLISHER_DATA | ConvertFrom-Json
        Publish-Project $data | ConvertTo-Json -Depth 5 -Compress
    } catch {
        [Console]::Error.WriteLine($_.Exception.Message)
        exit 1
    }
    return
}

$form = New-Object System.Windows.Forms.Form
$form.Text = "Assistente GitHub"
$form.Size = New-Object System.Drawing.Size(1120, 760)
$form.StartPosition = "CenterScreen"
$form.MinimumSize = New-Object System.Drawing.Size(900, 700)
$form.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$form.FormBorderStyle = "None"
$form.ControlBox = $false

$bottomActionsPanel = New-Object System.Windows.Forms.FlowLayoutPanel
$bottomActionsPanel.Dock = "Bottom"
$bottomActionsPanel.Height = 90
$bottomActionsPanel.FlowDirection = "LeftToRight"
$bottomActionsPanel.WrapContents = $true
$bottomActionsPanel.AutoScroll = $false
$bottomActionsPanel.BackColor = [System.Drawing.Color]::Transparent
$bottomActionsPanel.Padding = New-Object System.Windows.Forms.Padding
$bottomActionsPanel.Padding.Left = 188
$bottomActionsPanel.Padding.Top = 10
$bottomActionsPanel.Padding.Right = 20
$bottomActionsPanel.Padding.Bottom = 10

$titleBar = New-Object System.Windows.Forms.Panel
$titleBar.Size = New-Object System.Drawing.Size(1120, 36)
$titleBar.BackColor = [System.Drawing.Color]::FromArgb(5, 15, 26)
$titleBar.Anchor = "Top, Left, Right"

$titleIcon = New-Object System.Windows.Forms.Label
$titleIcon.Text = "GH"
$titleIcon.Location = New-Object System.Drawing.Point(12, 7)
$titleIcon.Size = New-Object System.Drawing.Size(24, 22)
$titleIcon.ForeColor = [System.Drawing.Color]::FromArgb(220, 248, 255)
$titleIcon.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9)
$titleIcon.TextAlign = "MiddleCenter"
$titleIcon.BackColor = [System.Drawing.Color]::Transparent

$titleLabel = New-Object System.Windows.Forms.Label
$titleLabel.Text = "Assistente GitHub"
$titleLabel.Location = New-Object System.Drawing.Point(42, 7)
$titleLabel.Size = New-Object System.Drawing.Size(180, 22)
$titleLabel.ForeColor = [System.Drawing.Color]::FromArgb(220, 248, 255)
$titleLabel.Font = New-Object System.Drawing.Font("Segoe UI", 9)
$titleLabel.BackColor = [System.Drawing.Color]::Transparent

$minimizeButton = New-Object System.Windows.Forms.Button
$minimizeButton.Text = "_"
$minimizeButton.Location = New-Object System.Drawing.Point(1025, 4)
$minimizeButton.Size = New-Object System.Drawing.Size(26, 26)
$minimizeButton.Anchor = "Top, Right"

$maximizeButton = New-Object System.Windows.Forms.Button
$maximizeButton.Text = "[]"
$maximizeButton.Location = New-Object System.Drawing.Point(1055, 4)
$maximizeButton.Size = New-Object System.Drawing.Size(26, 26)
$maximizeButton.Anchor = "Top, Right"

$closeButton = New-Object System.Windows.Forms.Button
$closeButton.Text = "X"
$closeButton.Location = New-Object System.Drawing.Point(1085, 4)
$closeButton.Size = New-Object System.Drawing.Size(26, 26)
$closeButton.Anchor = "Top, Right"

foreach ($windowButton in @($minimizeButton, $maximizeButton, $closeButton)) {
    $windowButton.FlatStyle = "Flat"
    $windowButton.FlatAppearance.BorderSize = 0
    $windowButton.BackColor = [System.Drawing.Color]::Transparent
    $windowButton.ForeColor = [System.Drawing.Color]::FromArgb(220, 248, 255)
    $windowButton.Font = New-Object System.Drawing.Font("Segoe UI", 11)
    $windowButton.Cursor = [System.Windows.Forms.Cursors]::Hand
    $windowButton.UseVisualStyleBackColor = $false
    $windowButton.Add_MouseEnter({
        $this.BackColor = [System.Drawing.Color]::FromArgb(27, 66, 82)
    })
    $windowButton.Add_MouseLeave({
        $this.BackColor = [System.Drawing.Color]::Transparent
    })
}
$closeButton.Add_MouseEnter({
    $this.BackColor = [System.Drawing.Color]::FromArgb(174, 54, 62)
})

$titleBar.Controls.AddRange(@(
    $titleIcon, $titleLabel,
    $minimizeButton, $maximizeButton, $closeButton
))

$sidebarPanel = New-Object System.Windows.Forms.Panel
$sidebarPanel.Location = New-Object System.Drawing.Point(0, 36)
$sidebarPanel.Size = New-Object System.Drawing.Size(170, 724)
$sidebarPanel.BackColor = [System.Drawing.Color]::FromArgb(7, 27, 45)
$sidebarPanel.Anchor = "Top, Bottom, Left"
$sidebarArtPath = Join-Path $script:ProjectRoot "assets\sidebar-art-no-buttons.png"
if (-not (Test-Path -LiteralPath $sidebarArtPath -PathType Leaf)) {
    throw "Imagem do menu lateral nao encontrada: $sidebarArtPath"
}
$sidebarPanel.BackgroundImage = [System.Drawing.Image]::FromFile($sidebarArtPath)
$sidebarPanel.BackgroundImageLayout = "Zoom"
$form.Add_FormClosed({
    $sidebarPanel.BackgroundImage.Dispose()
})

$sidebarMenuPanel = New-Object System.Windows.Forms.Panel
$sidebarMenuPanel.Size = New-Object System.Drawing.Size(130, 212)
$sidebarMenuPanelLocation = New-Object System.Drawing.Point
$sidebarMenuPanelLocation.X = 20
$sidebarMenuPanelLocation.Y = [int]((
    $sidebarPanel.ClientSize.Height - $sidebarMenuPanel.Height
) / 2)
$sidebarMenuPanel.Location = $sidebarMenuPanelLocation
$sidebarMenuPanel.BackColor = [System.Drawing.Color]::Transparent

$sidebarUploadButton = New-Object System.Windows.Forms.Button
$sidebarUploadButton.Text = "Subir projeto"
$sidebarUploadButton.Location = New-Object System.Drawing.Point(0, 168)
$sidebarUploadButton.Size = New-Object System.Drawing.Size(130, 44)

$sidebarProjectButton = New-Object System.Windows.Forms.Button
$sidebarProjectButton.Text = ">>  Projeto"
$sidebarProjectButton.Location = New-Object System.Drawing.Point(0, 0)
$sidebarProjectButton.Size = New-Object System.Drawing.Size(130, 44)

$sidebarSettingsButton = New-Object System.Windows.Forms.Button
$sidebarSettingsButton.Text = "[*]  Configuracoes"
$sidebarSettingsButton.Location = New-Object System.Drawing.Point(0, 56)
$sidebarSettingsButton.Size = New-Object System.Drawing.Size(130, 44)

$sidebarAboutButton = New-Object System.Windows.Forms.Button
$sidebarAboutButton.Text = "[i]  Sobre"
$sidebarAboutButton.Location = New-Object System.Drawing.Point(0, 112)
$sidebarAboutButton.Size = New-Object System.Drawing.Size(130, 44)

$sidebarMenuPanel.Controls.AddRange(@(
    $sidebarUploadButton, $sidebarProjectButton,
    $sidebarSettingsButton, $sidebarAboutButton
))
$sidebarPanel.Controls.Add($sidebarMenuPanel)

$sidebarPanel.Add_Resize({
    $sidebarMenuPanel.Top = [int]((
        $sidebarPanel.ClientSize.Height - $sidebarMenuPanel.Height
    ) / 2)
})

$projectLabel = New-Object System.Windows.Forms.Label
$projectLabel.Text = "Pasta do projeto:"
$projectLabel.Location = New-Object System.Drawing.Point(188, 72)
$projectLabel.Size = New-Object System.Drawing.Size(130, 22)

$projectText = New-Object System.Windows.Forms.TextBox
$projectText.Location = New-Object System.Drawing.Point(335, 70)
$projectText.Size = New-Object System.Drawing.Size(580, 24)
$projectText.Anchor = "Top, Left, Right"

$browseButton = New-Object System.Windows.Forms.Button
$browseButton.Text = "Selecionar..."
$browseButton.Location = New-Object System.Drawing.Point(935, 68)
$browseButton.Size = New-Object System.Drawing.Size(160, 28)
$browseButton.Anchor = "Top, Right"

$remoteLabel = New-Object System.Windows.Forms.Label
$remoteLabel.Text = "URL do GitHub:"
$remoteLabel.Location = New-Object System.Drawing.Point(188, 112)
$remoteLabel.Size = New-Object System.Drawing.Size(130, 22)

$remoteText = New-Object System.Windows.Forms.TextBox
$remoteText.Location = New-Object System.Drawing.Point(335, 110)
$remoteText.Size = New-Object System.Drawing.Size(760, 24)
$remoteText.Anchor = "Top, Left, Right"

$branchLabel = New-Object System.Windows.Forms.Label
$branchLabel.Text = "Ramo:"
$branchLabel.Location = New-Object System.Drawing.Point(188, 162)
$branchLabel.Size = New-Object System.Drawing.Size(130, 22)

$branchText = New-Object System.Windows.Forms.TextBox
$branchText.Location = New-Object System.Drawing.Point(335, 160)
$branchText.Size = New-Object System.Drawing.Size(760, 24)
$branchText.Text = "main"
$branchText.Anchor = "Top, Left, Right"

$nameLabel = New-Object System.Windows.Forms.Label
$nameLabel.Text = "Nome do Git:"
$nameLabel.Location = New-Object System.Drawing.Point(188, 212)
$nameLabel.Size = New-Object System.Drawing.Size(130, 22)

$nameText = New-Object System.Windows.Forms.TextBox
$nameText.Location = New-Object System.Drawing.Point(335, 210)
$nameText.Size = New-Object System.Drawing.Size(760, 24)
$nameText.Anchor = "Top, Left, Right"

$emailLabel = New-Object System.Windows.Forms.Label
$emailLabel.Text = "Email do Git:"
$emailLabel.Location = New-Object System.Drawing.Point(188, 262)
$emailLabel.Size = New-Object System.Drawing.Size(130, 22)

$emailText = New-Object System.Windows.Forms.TextBox
$emailText.Location = New-Object System.Drawing.Point(335, 260)
$emailText.Size = New-Object System.Drawing.Size(760, 24)
$emailText.Anchor = "Top, Left, Right"

$messageLabel = New-Object System.Windows.Forms.Label
$messageLabel.Text = "Mensagem:"
$messageLabel.Location = New-Object System.Drawing.Point(188, 312)
$messageLabel.Size = New-Object System.Drawing.Size(130, 22)

$messageText = New-Object System.Windows.Forms.TextBox
$messageText.Location = New-Object System.Drawing.Point(335, 310)
$messageText.Size = New-Object System.Drawing.Size(760, 24)
$messageText.Text = "Atualizacao do projeto"
$messageText.Anchor = "Top, Left, Right"

$currentVersionLabel = New-Object System.Windows.Forms.Label
$currentVersionLabel.Text = "Versao atual:"
$currentVersionLabel.Location = New-Object System.Drawing.Point(188, 362)
$currentVersionLabel.Size = New-Object System.Drawing.Size(130, 22)

$currentVersionText = New-Object System.Windows.Forms.TextBox
$currentVersionText.Location = New-Object System.Drawing.Point(335, 360)
$currentVersionText.Size = New-Object System.Drawing.Size(760, 24)
$currentVersionText.ReadOnly = $true
$currentVersionText.Anchor = "Top, Left, Right"

$versionLabel = New-Object System.Windows.Forms.Label
$versionLabel.Text = "Nova versao (opcional):"
$versionLabel.Location = New-Object System.Drawing.Point(188, 412)
$versionLabel.Size = New-Object System.Drawing.Size(145, 22)

$versionText = New-Object System.Windows.Forms.TextBox
$versionText.Location = New-Object System.Drawing.Point(335, 410)
$versionText.Size = New-Object System.Drawing.Size(760, 24)
$versionText.Anchor = "Top, Left, Right"

$statusBox = New-Object System.Windows.Forms.TextBox
$statusBox.Multiline = $true
$statusBox.ReadOnly = $true
$statusBox.ScrollBars = "Vertical"
$statusBox.Location = New-Object System.Drawing.Point(188, 462)
$statusBox.Size = New-Object System.Drawing.Size(910, 160)
$statusBox.Anchor = "Top, Bottom, Left, Right"
$statusBox.Font = New-Object System.Drawing.Font("Consolas", 9)

$reviewButton = New-Object System.Windows.Forms.Button
$reviewButton.Text = "Revisar alteracoes"
$reviewButton.Location = New-Object System.Drawing.Point(188, 720)
$reviewButton.Size = New-Object System.Drawing.Size(150, 32)
$reviewButton.Anchor = "Bottom, Left"

$filesButton = New-Object System.Windows.Forms.Button
$filesButton.Text = "Selecionar arquivos"
$filesButton.Location = New-Object System.Drawing.Point(348, 720)
$filesButton.Size = New-Object System.Drawing.Size(150, 32)
$filesButton.Anchor = "Bottom, Left"

$dryRunButton = New-Object System.Windows.Forms.Button
$dryRunButton.Text = "Simular"
$dryRunButton.Location = New-Object System.Drawing.Point(508, 720)
$dryRunButton.Size = New-Object System.Drawing.Size(110, 32)
$dryRunButton.Anchor = "Bottom, Left"

$clearButton = New-Object System.Windows.Forms.Button
$clearButton.Text = "Limpar logs"
$clearButton.Location = New-Object System.Drawing.Point(628, 720)
$clearButton.Size = New-Object System.Drawing.Size(120, 32)
$clearButton.Anchor = "Bottom, Left"

$toolsButton = New-Object System.Windows.Forms.Button
$toolsButton.Text = "Ferramentas"
$toolsButton.Location = New-Object System.Drawing.Point(758, 720)
$toolsButton.Size = New-Object System.Drawing.Size(120, 32)
$toolsButton.Anchor = "Bottom, Right"

$publishButton = New-Object System.Windows.Forms.Button
$publishButton.Text = "Subir projeto"
$publishButton.Location = New-Object System.Drawing.Point(928, 720)
$publishButton.Size = New-Object System.Drawing.Size(170, 32)
$publishButton.Anchor = "Bottom, Right"

foreach ($bottomButton in @(
    $reviewButton, $filesButton, $dryRunButton,
    $clearButton, $toolsButton, $publishButton
)) {
    $bottomButton.Anchor = "None"
    $bottomButton.Margin = New-Object System.Windows.Forms.Padding(0, 0, 10, 10)
}
$bottomActionsPanel.Controls.AddRange(@(
    $reviewButton, $filesButton, $dryRunButton,
    $clearButton, $toolsButton, $publishButton
))

$form.Controls.AddRange(@(
    $titleBar, $sidebarPanel,
    $projectLabel, $projectText, $browseButton,
    $remoteLabel, $remoteText,
    $branchLabel, $branchText,
    $nameLabel, $nameText,
    $emailLabel, $emailText,
    $messageLabel, $messageText,
    $currentVersionLabel, $currentVersionText,
    $versionLabel, $versionText,
    $statusBox, $bottomActionsPanel
))

function Start-WindowDrag {
    $script:WindowDragPoint = [System.Windows.Forms.Cursor]::Position
    $script:WindowStartLocation = $form.Location
}

function Move-WindowDrag {
    if (-not $script:WindowDragPoint) {
        return
    }
    $cursor = [System.Windows.Forms.Cursor]::Position
    $newLocation = New-Object System.Drawing.Point
    $newLocation.X = [int]$script:WindowStartLocation.X +
        [int]$cursor.X - [int]$script:WindowDragPoint.X
    $newLocation.Y = [int]$script:WindowStartLocation.Y +
        [int]$cursor.Y - [int]$script:WindowDragPoint.Y
    $form.Location = $newLocation
}

function Stop-WindowDrag {
    $script:WindowDragPoint = $null
}

foreach ($dragControl in @($titleBar, $titleIcon, $titleLabel)) {
    $dragControl.Add_MouseDown({ Start-WindowDrag })
    $dragControl.Add_MouseMove({ Move-WindowDrag })
    $dragControl.Add_MouseUp({ Stop-WindowDrag })
}

$titleBar.Add_DoubleClick({
    if ($form.WindowState -eq "Maximized") {
        $form.WindowState = "Normal"
    } else {
        $form.WindowState = "Maximized"
    }
})

$minimizeButton.Add_Click({
    $form.WindowState = "Minimized"
})

$maximizeButton.Add_Click({
    if ($form.WindowState -eq "Maximized") {
        $form.WindowState = "Normal"
    } else {
        $form.WindowState = "Maximized"
    }
})

$closeButton.Add_Click({
    $form.Close()
})

function Set-AquaGlassStyle {
    $form.BackColor = [System.Drawing.Color]::FromArgb(6, 24, 38)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(220, 248, 255)
    $form.Opacity = 0.97

    $form.Add_Paint({
        $rectangle = $form.ClientRectangle
        $gradient = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
            $rectangle,
            [System.Drawing.Color]::FromArgb(5, 19, 34),
            [System.Drawing.Color]::FromArgb(10, 79, 103),
            [System.Drawing.Drawing2D.LinearGradientMode]::ForwardDiagonal
        )
        try {
            $_.Graphics.FillRectangle($gradient, $rectangle)
        } finally {
            $gradient.Dispose()
        }
    })
    $form.Add_Resize({
        $form.Invalidate()
    })

    $labelControls = @(
        $projectLabel, $remoteLabel, $branchLabel, $nameLabel,
        $emailLabel, $messageLabel, $currentVersionLabel, $versionLabel
    )
    foreach ($label in $labelControls) {
        $label.BackColor = [System.Drawing.Color]::Transparent
        $label.ForeColor = [System.Drawing.Color]::FromArgb(190, 236, 245)
        $label.Font = New-Object System.Drawing.Font("Segoe UI Semibold", 9)
    }

    $textControls = @(
        $projectText, $remoteText, $branchText, $nameText, $emailText,
        $messageText, $currentVersionText, $versionText
    )
    foreach ($textControl in $textControls) {
        Set-AquaTextFieldStyle -TextBox $textControl
    }

    Set-AquaTextFieldStyle -TextBox $statusBox -Status

    $secondaryButtons = @(
        $browseButton, $reviewButton, $filesButton, $dryRunButton,
        $clearButton, $toolsButton
    )
    foreach ($button in $secondaryButtons) {
        Set-AquaButtonStyle -Button $button
    }

    Set-AquaButtonStyle -Button $publishButton -Primary
}

function Add-Status {
    param([string]$Text)
    $statusBox.AppendText($Text.TrimEnd() + [Environment]::NewLine)
}

function Start-AsyncPublish {
    param([pscustomobject]$Data)

    $publishButton.Enabled = $false
    $sidebarUploadButton.Enabled = $false
    $script:PublishJob = Start-Job -ScriptBlock {
        param($ScriptPath, $JsonData)
        $env:GIT_PUBLISHER_CORE_ONLY = "1"
        $env:GIT_PUBLISHER_DATA = $JsonData
        & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File $ScriptPath
    } -ArgumentList $PSCommandPath, ($Data | ConvertTo-Json -Depth 5 -Compress)

    $script:PublishTimer = New-Object System.Windows.Forms.Timer
    $script:PublishTimer.Interval = 500
    $script:PublishTimer.Add_Tick({
        if ($script:PublishJob.State -notin @("Completed", "Failed", "Stopped")) {
            return
        }

        $script:PublishTimer.Stop()
        $output = @(Receive-Job -Job $script:PublishJob -ErrorAction Continue)
        $json = $output | Where-Object { $_ -is [string] -and $_.Trim().StartsWith("{") } |
            Select-Object -Last 1

        if ($json) {
            try {
                $result = $json | ConvertFrom-Json
                if ($result.Version) {
                    Add-Status "Versao publicada: $($result.Version)"
                    $updatedVersionInfo = Get-ProjectVersionInfo $projectText.Text.Trim().Trim('"')
                    $currentVersionText.Text = "$($result.Version) ($($updatedVersionInfo.Source))"
                }
                if ($result.Output) {
                    Add-Status $result.Output
                }
                Add-Status "Publicacao concluida com sucesso."
            } catch {
                Add-Status ("ERRO: " + $_.Exception.Message)
            }
        } else {
            $errorText = ($output | ForEach-Object { $_.ToString() }) -join [Environment]::NewLine
            Add-Status ("ERRO: " + $(if ($errorText) { $errorText } else { "Falha na publicacao." }))
        }

        Remove-Job -Job $script:PublishJob -Force
        $script:PublishJob = $null
        $publishButton.Enabled = $true
        $sidebarUploadButton.Enabled = $true
    })
    $script:PublishTimer.Start()
}

function Get-CurrentProjectPath {
    if ([string]::IsNullOrWhiteSpace($projectText.Text)) {
        throw "Selecione uma pasta do projeto."
    }
    return Resolve-ProjectDirectory $projectText.Text.Trim().Trim('"')
}

function Get-CurrentProfileData {
    return [pscustomobject]@{
        projectPath = $projectText.Text.Trim().Trim('"')
        remoteUrl = $remoteText.Text.Trim()
        branch = $branchText.Text.Trim()
        name = $nameText.Text.Trim()
        email = $emailText.Text.Trim()
        message = $messageText.Text.Trim()
        version = $versionText.Text.Trim()
    }
}

function Load-ProjectDetails {
    if ([string]::IsNullOrWhiteSpace($projectText.Text)) {
        return
    }

    $info = Get-ProjectInfo $projectText.Text.Trim().Trim('"')
    $projectText.Text = $info.ProjectPath
    $remoteText.Text = $info.Remote
    $branchText.Text = $info.Branch
    $nameText.Text = $info.Name
    $emailText.Text = $info.Email
    if ($info.Version.Current) {
        $currentVersionText.Text = "$($info.Version.Current) ($($info.Version.Source))"
    } else {
        $currentVersionText.Text = "Nao encontrada"
    }

    $statusBox.Clear()
    Add-Status "Projeto: $($info.ProjectPath)"
    if ($info.IsRepository) {
        Add-Status "Repositorio Git existente detectado."
    } else {
        Add-Status "Pasta ainda nao possui repositorio Git."
    }
    if ($info.Version.Current) {
        Add-Status "Versao atual: $($info.Version.Current) ($($info.Version.Source))"
    } else {
        Add-Status "Nenhuma versao definida."
    }
    Add-Status ""
    Add-Status (Get-Review $info.ProjectPath)
}

$script:GitPath = Find-GitExecutable
$script:GhPath = Find-GitHubCliExecutable
if (-not $script:GitPath) {
    [System.Windows.Forms.MessageBox]::Show(
        "Git nao encontrado. Execute scripts\instalar-dependencias.bat primeiro.",
        "Git ausente",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
    exit 1
}

$identity = Get-GitIdentity
$nameText.Text = $identity.Name
$emailText.Text = $identity.Email
$currentVersionText.Text = "Selecione um projeto"
$statusBox.Text = "Selecione a pasta do projeto para comecar."

$toolsMenu = New-Object System.Windows.Forms.ContextMenuStrip
$toolsMenu.BackColor = [System.Drawing.Color]::FromArgb(10, 47, 64)
$toolsMenu.ForeColor = [System.Drawing.Color]::FromArgb(220, 248, 255)
$toolsMenu.RenderMode = "System"
$createRepoItem = $toolsMenu.Items.Add("Criar repositorio no GitHub")
$authItem = $toolsMenu.Items.Add("Autenticar GitHub CLI")
[void]($toolsMenu.Items.Add("-"))
$releaseItem = $toolsMenu.Items.Add("Criar tag e Release")
$historyItem = $toolsMenu.Items.Add("Mostrar status e historico")
[void]($toolsMenu.Items.Add("-"))
$createBranchItem = $toolsMenu.Items.Add("Criar branch")
$switchBranchItem = $toolsMenu.Items.Add("Trocar branch")
$deleteBranchItem = $toolsMenu.Items.Add("Excluir branch")
[void]($toolsMenu.Items.Add("-"))
$saveProfileItem = $toolsMenu.Items.Add("Salvar perfil")
$loadProfileItem = $toolsMenu.Items.Add("Carregar perfil")
$suggestMessageItem = $toolsMenu.Items.Add("Sugerir mensagem")
[void]($toolsMenu.Items.Add("-"))
$basicFilesItem = $toolsMenu.Items.Add("Criar arquivos basicos")
$ciItem = $toolsMenu.Items.Add("Criar workflow de CI")
$lfsItem = $toolsMenu.Items.Add("Configurar Git LFS")
$backupItem = $toolsMenu.Items.Add("Criar backup")
$undoItem = $toolsMenu.Items.Add("Desfazer ultimo commit local")

$sidebarSettingsButton.Add_Click({
    $toolsMenu.Show($sidebarSettingsButton, 0, $sidebarSettingsButton.Height)
})

$sidebarAboutButton.Add_Click({
    [System.Windows.Forms.MessageBox]::Show(
        "Assistente GitHub`n`nPublicacao de projetos com Git e GitHub CLI.",
        "Sobre",
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Information
    ) | Out-Null
})

$sidebarUploadButton.Add_Click({
    $publishButton.PerformClick()
})

$toolsButton.Add_Click({
    $toolsMenu.Show($toolsButton, 0, $toolsButton.Height)
})

$createRepoItem.Add_Click({
    try {
        $path = Get-CurrentProjectPath
        $remoteText.Text = New-GitHubRepository $path
        Add-Status "Repositorio criado no GitHub."
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$authItem.Add_Click({
    try {
        Invoke-GitHubAuthentication
        Add-Status "Autenticacao do GitHub CLI concluida."
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$releaseItem.Add_Click({
    try {
        $tag = New-GitHubRelease (Get-CurrentProjectPath)
        if ($tag) {
            Add-Status "Release criada: $tag"
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$historyItem.Add_Click({
    try {
        $path = Get-CurrentProjectPath
        Add-Status (Get-Review $path)
        Add-Status ""
        Add-Status (Get-GitHistory $path)
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$createBranchItem.Add_Click({
    try {
        $branch = Invoke-BranchOperation (Get-CurrentProjectPath) "create"
        if ($branch) {
            $branchText.Text = $branch
            Add-Status "Branch criado: $branch"
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$switchBranchItem.Add_Click({
    try {
        $branch = Invoke-BranchOperation (Get-CurrentProjectPath) "switch"
        if ($branch) {
            $branchText.Text = $branch
            Add-Status "Branch atual: $branch"
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$deleteBranchItem.Add_Click({
    try {
        $branch = Invoke-BranchOperation (Get-CurrentProjectPath) "delete"
        if ($branch) {
            Add-Status "Branch excluido: $branch"
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$saveProfileItem.Add_Click({
    try {
        Save-ProjectProfile (Get-CurrentProfileData)
        Add-Status "Perfil salvo."
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$loadProfileItem.Add_Click({
    try {
        $profile = Load-ProjectProfile
        if ($profile) {
            $projectText.Text = $profile.projectPath
            $remoteText.Text = $profile.remoteUrl
            $branchText.Text = $profile.branch
            $nameText.Text = $profile.name
            $emailText.Text = $profile.email
            $messageText.Text = $profile.message
            $versionText.Text = $profile.version
            Load-ProjectDetails
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$suggestMessageItem.Add_Click({
    try {
        $messageText.Text = Suggest-CommitMessage (Get-CurrentProjectPath)
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$basicFilesItem.Add_Click({
    try {
        $created = @(Ensure-BasicProjectFiles (Get-CurrentProjectPath))
        Add-Status $(if ($created.Count) { "Arquivos criados: $($created -join ', ')" } else { "Arquivos basicos ja existem." })
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$ciItem.Add_Click({
    try {
        $workflow = New-CIWorkflow (Get-CurrentProjectPath)
        Add-Status "Workflow criado: $workflow"
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$lfsItem.Add_Click({
    try {
        $pattern = Configure-GitLfs (Get-CurrentProjectPath)
        if ($pattern) {
            Add-Status "Git LFS configurado para: $pattern"
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$backupItem.Add_Click({
    try {
        $backup = New-ProjectBackup (Get-CurrentProjectPath)
        Add-Status "Backup criado: $backup"
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$undoItem.Add_Click({
    try {
        Undo-LastLocalCommit (Get-CurrentProjectPath)
        Add-Status "Ultimo commit local desfeito; alteracoes mantidas."
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$browseButton.Add_Click({
    try {
        $selectedPath = [GitPublisher.FolderPicker]::SelectFolder(
            $form.Handle,
            "Selecione a pasta do projeto"
        )
        if ($selectedPath) {
            $projectText.Text = $selectedPath
            Load-ProjectDetails
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$projectText.Add_KeyDown({
    if ($_.KeyCode -eq [System.Windows.Forms.Keys]::Enter) {
        $_.SuppressKeyPress = $true
        try {
            Load-ProjectDetails
        } catch {
            Add-Status ("ERRO: " + $_.Exception.Message)
        }
    }
})

$clearButton.Add_Click({
    $statusBox.Clear()
})

$filesButton.Add_Click({
    try {
        $path = Get-CurrentProjectPath
        $selection = Show-FileSelectionDialog $path
        if (-not $selection.Cancelled) {
            $script:SelectedFiles = @($selection.Files)
            Add-Status "Arquivos selecionados: $($script:SelectedFiles.Count)"
        }
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$dryRunButton.Add_Click({
    $statusBox.Clear()
    try {
        Add-Status (Get-DryRunReport (Get-CurrentProjectPath))
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$reviewButton.Add_Click({
    $statusBox.Clear()
    try {
        Add-Status (Get-Review $projectText.Text)
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
    }
})

$publishButton.Add_Click({
    $statusBox.Clear()
    $projectPath = $projectText.Text.Trim().Trim('"')
    $remoteUrl = $remoteText.Text.Trim()
    $branch = $branchText.Text.Trim()
    $gitName = $nameText.Text.Trim()
    $gitEmail = $emailText.Text.Trim()
    $commitMessage = $messageText.Text.Trim()
    $version = $versionText.Text.Trim()

    try {
        $projectPath = Resolve-ProjectDirectory $projectPath
        if ($version -and $version -notmatch '^(0|[1-9]\d*)(\.(0|[1-9]\d*)){0,2}$') {
            throw "A versao precisa seguir o formato 1, 1.1 ou 1.1.1."
        }
        if ($remoteUrl) {
            Test-RemoteUrl $remoteUrl
        }
        if (-not $branch) {
            throw "Informe o nome do ramo."
        }
        if (-not $commitMessage) {
            $commitMessage = "Atualizacao do projeto"
        }

        Add-Status "Alteracoes encontradas:"
        Add-Status (Get-Review $projectPath)
        $sensitiveFiles = if ($null -ne $script:SelectedFiles) {
            @(Find-SensitiveFiles $projectPath @($script:SelectedFiles))
        } else {
            @(Find-SensitiveFiles $projectPath)
        }
        if ($sensitiveFiles.Count -gt 0) {
            $warning = "Arquivos sensiveis detectados:`n"
            foreach ($item in $sensitiveFiles) {
                $warning += " - $($item.File) [$($item.Reason)]`n"
            }
            $warning += "`nDeseja continuar mesmo assim?"
            $continueSensitive = [System.Windows.Forms.MessageBox]::Show(
                $warning,
                "Arquivos sensiveis",
                [System.Windows.Forms.MessageBoxButtons]::YesNo,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            )
            if ($continueSensitive -ne [System.Windows.Forms.DialogResult]::Yes) {
                Add-Status "Operacao cancelada por arquivo sensivel."
                return
            }
        }
        $confirmation = [System.Windows.Forms.MessageBox]::Show(
            "Subir o projeto para o GitHub?`n`nConfirme que nao ha senhas, tokens ou chaves privadas.",
            "Confirmar envio",
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        )
        if ($confirmation -ne [System.Windows.Forms.DialogResult]::Yes) {
            Add-Status "Operacao cancelada."
            return
        }

        $publishButton.Enabled = $false
        $data = [pscustomobject]@{
            projectPath = $projectPath
            remoteUrl = $remoteUrl
            branch = $branch
            name = $gitName
            email = $gitEmail
            message = $commitMessage
            version = $version
            selectedFiles = $script:SelectedFiles
        }
        Start-AsyncPublish $data
    } catch {
        Add-Status ("ERRO: " + $_.Exception.Message)
        $publishButton.Enabled = $true
        $sidebarUploadButton.Enabled = $true
    }
})

# ==========================================
# TEMA MODERNO - ASSISTENTE GITHUB
# ==========================================

$CorFundo       = [System.Drawing.Color]::FromArgb(10, 16, 29)
$CorPainel      = [System.Drawing.Color]::FromArgb(17, 27, 47)
$CorCampo       = [System.Drawing.Color]::FromArgb(25, 37, 59)
$CorBorda       = [System.Drawing.Color]::FromArgb(52, 72, 105)
$CorAzul        = [System.Drawing.Color]::FromArgb(25, 125, 245)
$CorAzulHover   = [System.Drawing.Color]::FromArgb(55, 150, 255)
$CorTexto       = [System.Drawing.Color]::FromArgb(235, 242, 255)
$CorSecundaria  = [System.Drawing.Color]::FromArgb(150, 170, 200)

$FontePadrao = New-Object System.Drawing.Font(
    "Segoe UI", 10, [System.Drawing.FontStyle]::Regular
)

$FonteTitulo = New-Object System.Drawing.Font(
    "Segoe UI", 15, [System.Drawing.FontStyle]::Bold
)

function Aplicar-Tema {
    param(
        [System.Windows.Forms.Control]$Controle
    )

    $Controle.Font = $FontePadrao

    if ($Controle -is [System.Windows.Forms.Label]) {
        $Controle.ForeColor = $CorTexto
        $Controle.BackColor = [System.Drawing.Color]::Transparent
    }
    elseif ($Controle -is [System.Windows.Forms.TextBox]) {
        $Controle.BackColor = $CorCampo
        $Controle.ForeColor = $CorTexto
        $Controle.BorderStyle = "FixedSingle"

        if ($Controle.Multiline) {
            $Controle.Font = New-Object System.Drawing.Font(
                "Consolas", 10
            )
        }
    }
    elseif ($Controle -is [System.Windows.Forms.ComboBox]) {
        $Controle.BackColor = $CorCampo
        $Controle.ForeColor = $CorTexto
        $Controle.FlatStyle = "Flat"
    }
    elseif ($Controle -is [System.Windows.Forms.Button]) {
        $Controle.FlatStyle = "Flat"
        $Controle.FlatAppearance.BorderSize = 1
        $Controle.FlatAppearance.BorderColor = $CorBorda
        $Controle.BackColor = $CorPainel
        $Controle.ForeColor = $CorTexto
        $Controle.Cursor = [System.Windows.Forms.Cursors]::Hand

        if ($Controle.Text -match "Subir projeto") {
            $Controle.BackColor = $CorAzul
            $Controle.ForeColor = [System.Drawing.Color]::White
            $Controle.FlatAppearance.BorderSize = 0
        }

        $Controle.Add_MouseEnter({
            param($sender, $eventArgs)

            if ($sender.Text -match "Subir projeto") {
                $sender.BackColor = $CorAzulHover
            }
            else {
                $sender.BackColor = [System.Drawing.Color]::FromArgb(
                    35, 55, 85
                )
            }
        })

        $Controle.Add_MouseLeave({
            param($sender, $eventArgs)

            if ($sender.Text -match "Subir projeto") {
                $sender.BackColor = $CorAzul
            }
            else {
                $sender.BackColor = $CorPainel
            }
        })
    }
    elseif ($Controle -is [System.Windows.Forms.Panel] -or
            $Controle -is [System.Windows.Forms.GroupBox]) {
        $Controle.BackColor = $CorPainel
        $Controle.ForeColor = $CorTexto
    }
    elseif ($Controle -is [System.Windows.Forms.Form]) {
        $Controle.BackColor = $CorFundo
        $Controle.ForeColor = $CorTexto
    }

    foreach ($Filho in $Controle.Controls) {
        Aplicar-Tema -Controle $Filho
    }
}

$form.BackColor = $CorFundo
$form.ForeColor = $CorTexto
$form.Font = $FontePadrao
$form.StartPosition = "CenterScreen"

Aplicar-Tema -Controle $form
$sidebarMenuPanel.BackColor = [System.Drawing.Color]::Transparent

[void]$form.ShowDialog()
