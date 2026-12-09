@echo off
setlocal
cd /d "%~dp0"

if not exist "server\.venv\Scripts\python.exe" (
    echo [EasilyListen] Dang tao moi truong Python...
    python -m venv server\.venv
    if errorlevel 1 goto :error
)

server\.venv\Scripts\python.exe -c "import fastapi, uvicorn, httpx, yt_dlp" >nul 2>&1
if errorlevel 1 (
    echo [EasilyListen] Dang cai dat thu vien Python...
    server\.venv\Scripts\python.exe -m pip install --upgrade pip
    if errorlevel 1 goto :error
    server\.venv\Scripts\python.exe -m pip install -r server\requirements.txt
    if errorlevel 1 goto :error
)

if not exist "web\public" mkdir "web\public"
copy /Y "Icon.png" "web\public\icon.png" >nul

if not exist "web\dist\index.html" (
    echo [EasilyListen] Dang build Web PWA...
    pushd web
    call npm install
    if errorlevel 1 (
        popd
        goto :error
    )
    call npm run build
    if errorlevel 1 (
        popd
        goto :error
    )
    popd
)

if exist "web\dist" copy /Y "Icon.png" "web\dist\icon.png" >nul

echo [EasilyListen] Khoi dong server tai http://127.0.0.1:8787 ...
start "" /b cmd /c "timeout /t 2 /nobreak >nul & start http://127.0.0.1:8787"
server\.venv\Scripts\python.exe -m uvicorn server.main:app --host 127.0.0.1 --port 8787
if errorlevel 1 goto :error
goto :eof

:error
echo.
echo [EasilyListen] LOI khoi dong. Xem chi tiet phia tren.
pause
exit /b 1
