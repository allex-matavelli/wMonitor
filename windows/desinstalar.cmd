@echo off
rem Remove o Monitor Widget do usuario atual.
setlocal
title Monitor Widget - desinstalar
copy /y "%~dp0instalar.ps1" "%TEMP%\MonitorWidget-remover.ps1" >nul
cd /d "%TEMP%"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy RemoteSigned -File "%TEMP%\MonitorWidget-remover.ps1" -Uninstall & del "%TEMP%\MonitorWidget-remover.ps1" & timeout /t 4 >nul
