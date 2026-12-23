@echo off
title BG3 AI Memory Keeper - status
cd /d "%~dp0"
python memory_keeper.py --status
echo.
echo To see one character's full memory, run:  python memory_keeper.py --preview "Lae'zel"
echo No character card was changed.
pause
