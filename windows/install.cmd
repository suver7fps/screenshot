@echo off
chcp 65001 >nul
rem Установка «Скриншота» для текущего пользователя. Права администратора не нужны.
setlocal
set "DEST=%LOCALAPPDATA%\Programs\Screenshot"
set "SRC=%~dp0Screenshot.exe"
if not exist "%SRC%" (
  echo Не найден Screenshot.exe рядом с install.cmd
  pause
  exit /b 1
)
taskkill /im Screenshot.exe /f >nul 2>&1
if not exist "%DEST%" mkdir "%DEST%"
copy /y "%SRC%" "%DEST%\Screenshot.exe" >nul || (echo Не удалось скопировать файл & pause & exit /b 1)
rem Снимаем отметку «скачано из интернета», чтобы Windows не спрашивала при каждом запуске
powershell -NoProfile -ExecutionPolicy Bypass -Command "Unblock-File -LiteralPath '%DEST%\Screenshot.exe'" >nul 2>&1
rem Автозапуск при входе в Windows (только для этого пользователя)
reg add "HKCU\Software\Microsoft\Windows\CurrentVersion\Run" /v Screenshot /t REG_SZ /d "\"%DEST%\Screenshot.exe\" --background" /f >nul
rem Ярлык в меню «Пуск»
powershell -NoProfile -ExecutionPolicy Bypass -Command "$s=(New-Object -ComObject WScript.Shell).CreateShortcut([Environment]::GetFolderPath('Programs')+'\Screenshot.lnk'); $s.TargetPath='%DEST%\Screenshot.exe'; $s.Description='Снимок области экрана с редактором'; $s.Save()" >nul 2>&1
start "" "%DEST%\Screenshot.exe" --background
echo Готово. «Скриншот» установлен и запущен: значок в трее, снимок области — Ctrl+Shift+4.
timeout /t 5 >nul
