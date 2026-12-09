@echo off
setlocal
title Preparar computador para publicar no GitHub

echo ==========================================
echo   Instalador de dependencias para GitHub
echo ==========================================
echo.
echo O unico programa necessario e o Git for Windows.
echo Ele inclui o Git Credential Manager para autenticacao.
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
echo este arquivo novamente. Nenhum outro programa e necessario.
goto :finish

:git_ready
echo Git encontrado:
git --version
echo.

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
echo Preparacao concluida. O Git Credential Manager cuidara do login
echo quando voce enviar o projeto ao GitHub.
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
