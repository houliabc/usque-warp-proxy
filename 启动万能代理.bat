@echo off
chcp 65001 >nul
title daili - ON
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0daili_core.ps1" -Mode http
if errorlevel 1 pause
