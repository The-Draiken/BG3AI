@echo off
title BG3 AI Memory Keeper
cd /d "%~dp0"
where python >nul 2>nul
if errorlevel 1 (
  echo Python was not found. Install Python 3 from https://python.org
  echo and tick "Add python.exe to PATH", then run this again.
  pause
  exit /b 1
)
echo BG3 AI memory keeper. Leave this window open while you play.
echo It closes by itself after you close the BG3 AI app.
echo.
python memory_keeper.py --launch
if errorlevel 1 (
  echo.
  echo The memory keeper stopped with a problem. The message above says what happened.
  pause
  exit /b 1
)
echo.
echo All done. This window closes in 10 seconds.
timeout /t 10 >nul
