@echo off
rem Host IngatRX from this PC: backend + tunnel + push tunnel.json. See host.ps1.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0host.ps1"
pause
