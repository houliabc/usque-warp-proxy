@echo off
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0daili_core.ps1" -RestoreOnly
timeout /t 2 /nobreak >nul
