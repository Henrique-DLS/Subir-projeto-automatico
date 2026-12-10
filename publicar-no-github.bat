@echo off
setlocal
title Publicar projeto no GitHub

powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\publicar-no-github-app.ps1"
endlocal
