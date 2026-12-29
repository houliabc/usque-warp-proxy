@echo off
chcp 65001 >nul
title daili - UU socks only
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0daili_core.ps1" -Mode socks
if errorlevel 1 pause
