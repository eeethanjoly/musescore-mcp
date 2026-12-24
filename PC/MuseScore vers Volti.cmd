@echo off
title MuseScore vers Volti
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0Volti-MuseScore.ps1" -Surveiller
pause
