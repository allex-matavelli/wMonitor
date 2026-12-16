@echo off
rem Instalador do Monitor Widget (por usuario, sem administrador).
rem Uso silencioso: instalar.cmd /S   (inicia com o Windows, sem perguntar)
setlocal
title Monitor Widget - instalar
set "PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"

if not exist "%~dp0widget.ps1" (
  echo Extraia o zip inteiro para uma pasta antes de rodar o instalador.
  pause
  exit /b 1
)

rem arquivos vindos de um zip baixado ficam marcados como "da internet"
"%PS%" -NoProfile -Command "Get-ChildItem -LiteralPath '%~dp0.' -File | Unblock-File"

set "OPT=-Startup"
if /i "%~1"=="/S" goto instalar
choice /c SN /n /m "Iniciar o widget junto com o Windows? (S/N) "
if errorlevel 2 set "OPT="

:instalar
"%PS%" -NoProfile -ExecutionPolicy RemoteSigned -File "%~dp0instalar.ps1" %OPT%
if errorlevel 1 (
  echo.
  echo A instalacao falhou. Se a mensagem acima fala em politica de execucao,
  echo a maquina so aceita scripts assinados: veja o LEIAME.txt.
  pause
  exit /b 1
)
echo.
echo Pronto. O widget abre no canto superior esquerdo da tela.
echo Botao direito no widget abre o menu. Para abrir de novo: Menu Iniciar ^> Monitor Widget.
if /i not "%~1"=="/S" timeout /t 6 >nul
endlocal
