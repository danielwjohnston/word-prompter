@echo off
rem Keeps today's and tomorrow's shared shows in WinPlus-IP's Shared Directory folder. Close this window to stop.
rem The first time, sign in with an account at the station when asked.
cd /d "%~dp0"
if not exist "%LOCALAPPDATA%\WordPrompter\winplus-sync.json" node winplus-sync.mjs sign-in
node winplus-sync.mjs %*
pause
