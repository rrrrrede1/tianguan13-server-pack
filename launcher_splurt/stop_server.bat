@echo off
title SPLURT Stop Server
setlocal

echo ============================================================
echo   Stopping SPLURT server ...
echo ============================================================
echo.

echo [1/3] Asking DreamDaemon to exit ...
taskkill /IM dreamdaemon.exe >nul 2>&1
taskkill /IM dd.exe >nul 2>&1
timeout /t 2 >nul

echo [2/3] Force-stopping remaining processes ...
taskkill /IM dreamdaemon.exe /F >nul 2>&1
taskkill /IM dd.exe /F >nul 2>&1
timeout /t 1 >nul

echo [3/3] Stopping BYOND tray process ...
taskkill /IM byond.exe /F >nul 2>&1

echo.
echo Server stopped.
timeout /t 3 >nul