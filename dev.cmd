@echo off
rem Copyright (c) 2026 Jeremy Collins
rem SPDX-License-Identifier: BSD-2-Clause
rem
rem The entry of the dev tool on Windows (docs/dev/dev-tool.md): dev help
rem
rem It runs tools\dev.tcl with the runner of this tree if it is built,
rem else with tclsh.

set "ztcl=%~dp0zig-out\bin\ztcl.exe"
if exist "%ztcl%" (
    "%ztcl%" --allow file,channels,exec,env,clock,event --tclsh "%~dp0tools\dev.tcl" %*
) else (
    tclsh "%~dp0tools\dev.tcl" %*
)
exit /b %errorlevel%
