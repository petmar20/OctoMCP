@echo off
rem Anything this file prints goes into the MCP stream, so it must stay silent.
"%~dp0node\node.exe" "%~dp0server\src\index.js"
