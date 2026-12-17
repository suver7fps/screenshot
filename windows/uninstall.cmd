@echo off
chcp 65001 >nul
rem Удаление «Скриншота». Сохранённые снимки в Загрузки\Screenshots остаются.
taskkill /im Screenshot.exe /f >nul 2>&1
reg delete "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v Screenshot /f >nul 2>&1
reg delete "HKCU\Software\LocalScreenshot" /f >nul 2>&1
del "%APPDATA%\Microsoft\Windows\Start Menu\Programs\Screenshot.lnk" >nul 2>&1
rmdir /s /q "%LOCALAPPDATA%\Programs\Screenshot" >nul 2>&1
echo «Скриншот» удалён.
timeout /t 4 >nul
