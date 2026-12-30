@echo off
rem Borra el Emacs portable y sus accesos directos (conserva tus favoritos).
if not exist "%~dp0instalar.ps1" (
  echo Falta instalar.ps1. Descomprime primero todo el ZIP en una carpeta
  echo y ejecuta este archivo desde ella, no desde dentro del ZIP.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0instalar.ps1" -Desinstalar %*
echo.
pause
