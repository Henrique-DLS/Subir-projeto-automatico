@echo off
setlocal
title Preparar computador para publicar no GitHub

echo ==========================================
echo   Instalador de dependencias para GitHub
echo ==========================================
echo.
echo Serao instalados o Git for Windows e o GitHub CLI.
echo O Git inclui o Credential Manager para autenticacao.
echo.

where git >nul 2>&1
if not errorlevel 1 goto :git_ready

if exist "%ProgramFiles%\Git\cmd\git.exe" set "PATH=%ProgramFiles%\Git\cmd;%PATH%"
if exist "%LocalAppData%\Programs\Git\cmd\git.exe" set "PATH=%LocalAppData%\Programs\Git\cmd;%PATH%"
if exist "%ProgramFiles(x86)%\Git\cmd\git.exe" set "PATH=%ProgramFiles(x86)%\Git\cmd;%PATH%"
where git >nul 2>&1
if not errorlevel 1 goto :git_ready

where winget >nul 2>&1
if errorlevel 1 goto :manual_install

echo Instalando Git for Windows pelo Gerenciador de Pacotes do Windows...
echo Talvez seja solicitada confirmacao ou permissao de administrador.
winget install --id Git.Git --exact --source winget --accept-source-agreements --accept-package-agreements
if errorlevel 1 goto :manual_install

if exist "%ProgramFiles%\Git\cmd\git.exe" set "PATH=%ProgramFiles%\Git\cmd;%PATH%"
if exist "%LocalAppData%\Programs\Git\cmd\git.exe" set "PATH=%LocalAppData%\Programs\Git\cmd;%PATH%"
if exist "%ProgramFiles(x86)%\Git\cmd\git.exe" set "PATH=%ProgramFiles(x86)%\Git\cmd;%PATH%"
where git >nul 2>&1
if errorlevel 1 goto :manual_install
goto :git_ready

:manual_install
echo.
echo Nao foi possivel instalar o Git automaticamente.
echo Abrindo a pagina oficial para instalar manualmente.
start "" "https://git-scm.com/download/win"
echo.
echo Instale o Git for Windows com as opcoes recomendadas e execute
echo este arquivo novamente.
goto :finish

:git_ready
echo Git encontrado:
git --version
echo.
goto :check_gh

:check_gh
where gh >nul 2>&1
if not errorlevel 1 goto :gh_ready

where winget >nul 2>&1
if errorlevel 1 goto :gh_manual

echo Instalando GitHub CLI pelo Gerenciador de Pacotes do Windows...
winget install --id GitHub.cli --exact --source winget --accept-source-agreements --accept-package-agreements
if errorlevel 1 goto :gh_manual

if exist "%ProgramFiles%\GitHub CLI\gh.exe" set "PATH=%ProgramFiles%\GitHub CLI;%PATH%"
if exist "%LocalAppData%\Programs\GitHub CLI\gh.exe" set "PATH=%LocalAppData%\Programs\GitHub CLI;%PATH%"
where gh >nul 2>&1
if errorlevel 1 goto :gh_manual
goto :gh_ready

:gh_manual
echo.
echo Nao foi possivel instalar o GitHub CLI automaticamente.
echo As funcoes de criar repositorio e Release ficarao indisponiveis.
echo Instale o GitHub CLI manualmente em:
echo   https://cli.github.com/
echo.
goto :check_name

:gh_ready
echo GitHub CLI encontrado:
gh --version
echo.
goto :check_name

:check_name
git config --global user.name >nul 2>&1
if errorlevel 1 goto :configure_name
goto :check_email

:configure_name
set /p "GIT_NAME=Nome para identificar seus commits (Enter para configurar depois): "
if not defined GIT_NAME goto :check_email
git config --global user.name "%GIT_NAME%"
if errorlevel 1 goto :config_error

:check_email
git config --global user.email >nul 2>&1
if errorlevel 1 goto :configure_email
goto :success

:configure_email
set /p "GIT_EMAIL=Email para identificar seus commits (Enter para configurar depois): "
if not defined GIT_EMAIL goto :success
git config --global user.email "%GIT_EMAIL%"
if errorlevel 1 goto :config_error

:success
echo.
echo Preparacao concluida. O Git Credential Manager cuidara da autenticacao
echo quando voce enviar o projeto ao GitHub.
echo Use a opcao "Autenticar GitHub CLI" no app para criar repositorios e Releases.
echo Se o nome ou email foram deixados em branco, configure-os depois com:
echo   git config --global user.name "Seu nome"
echo   git config --global user.email "seu-email"
echo.
echo Agora execute publicar-no-github.bat.
goto :finish

:config_error
echo.
echo ERRO: Nao foi possivel salvar a configuracao global do Git.
echo O Git foi instalado, mas configure nome e email antes de criar commits.

:finish
echo.
pause
endlocal
