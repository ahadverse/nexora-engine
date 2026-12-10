@echo off
rem Opens the Nexora Engine Builder window (it asks Windows for administrator rights itself).
cd /d "%~dp0"
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0gui.ps1"
