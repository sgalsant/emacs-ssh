@echo off
rem Prepara Emacs portable + plink + extension Sudo remoto.
rem No necesita permisos de administrador. Opciones: ver instalar.ps1
if not exist "%~dp0instalar.ps1" (
  echo Falta instalar.ps1. Descomprime primero todo el ZIP en una carpeta
  echo y ejecuta este archivo desde ella, no desde dentro del ZIP.
  pause
  exit /b 1
)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0instalar.ps1" %*
if not errorlevel 1 exit /b 0
echo.
pause
exit /b 1
