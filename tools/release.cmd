@echo off
rem Release the Android app: bump version, test, build, push, publish GitHub Release.
rem Usage:  tools\release.cmd            (patch bump)
rem         tools\release.cmd -Minor
rem         tools\release.cmd -Version 2.5.0
rem         tools\release.cmd -Plan
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0release.ps1" %*
exit /b %ERRORLEVEL%
