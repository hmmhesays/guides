@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0ncpipe.ps1"
pause

:: %~dp0 is the folder the .bat lives in, so this works wherever you put the pair.
:: pause keeps the window open at the end so you can read "Done." or any error. Remove it if you'd rather the window close by itself.
::tcpdump -i eth0 -U -w - | nc <windows-ip> 9999