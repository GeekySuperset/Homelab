@echo off
REM Purpose: Build Aseprite Windows container and extract compiled binaries
REM Date: 2026-11-22

echo [1/4] Building Aseprite Docker image...
docker build -m 8GB -t aseprite-builder .
if errorlevel 1 (
    echo Docker build failed!
    exit /b 1
)

echo [2/4] Creating temporary container for extraction...
docker rm -f temp-extract >nul 2>&1
docker create --name temp-extract aseprite-builder
if errorlevel 1 (
    echo Failed to create temporary container!
    exit /b 1
)

echo [3/4] Copying build artifacts to .\build-output...
REM LINT:IGNORE SEC003
if exist ".\build-output" rmdir /s /q ".\build-output"
REM LINT:IGNORE SEC006
docker cp temp-extract:C:\aseprite\build\bin .\build-output
if errorlevel 1 (
    echo Failed to copy build artifacts!
    docker rm -f temp-extract >nul 2>&1
    exit /b 1
)

echo [4/4] Cleaning up container...
docker rm temp-extract >nul

echo Done! Aseprite binaries are in .\build-output
exit /b 0
