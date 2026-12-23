@echo off
rem For the technician: lists what would be deleted. Deletes nothing.
if not exist "%~dp0FreeSpaceTool.ps1" (
  echo.
  echo  Extract all files from the ZIP to a folder before opening.
  echo.
  pause
  exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0FreeSpaceTool.ps1" -Simulate
