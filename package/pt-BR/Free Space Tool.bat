@echo off
rem Opens the Free Space Tool window. Windows asks for the administrator permission.
if not exist "%~dp0FreeSpaceTool.ps1" (
  echo.
  echo  Extraia todos os arquivos do ZIP para uma pasta antes de abrir.
  echo.
  pause
  exit /b 1
)
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0FreeSpaceTool.ps1"
