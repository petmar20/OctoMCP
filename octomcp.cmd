@echo off
rem Anything this file prints goes into the MCP stream, so it must stay silent.
rem "exit /b" sits on the same line so cmd never reads past it, even if an update rewrites this file.
set /p OCTOMCP_VERSION=<"%~dp0current"
"%~dp0versions\%OCTOMCP_VERSION%\node\node.exe" "%~dp0versions\%OCTOMCP_VERSION%\server\src\index.js" & exit /b
