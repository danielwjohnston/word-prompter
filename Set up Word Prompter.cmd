@echo off
if not exist "%~dp0Start-Prompter.ps1" (
  echo Extract the whole zip file first: right-click it and choose Extract All.
  echo Then run this file from the extracted folder.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Start-Prompter.ps1" -Setup %*
