@echo off
rem Builds client\native\bin\belt_sim.windows.template_release.x86_64.dll with MSVC (docs/RUNNING.md).
rem Works from cmd, PowerShell and agent shells (Git Bash: cmd //c "client/native/belt_sim/build.bat"), in the
rem main checkout or a worktree. Extra arguments go to SCons (e.g. -j8, godot_cpp=<dir>).
rem   MSVC:      found with vswhere (Visual Studio Installer's own tool), any edition or version; looked for in
rem              the usual places even when the shell lacks ProgramFiles(x86) (some agent shells), and without
rem              it vcvars64.bat under Program Files\Microsoft Visual Studio\<version>\<edition>.
rem              BUILD_BAT_SHOW_MSVC=1 prints the vcvars64.bat found and stops (no build).
rem   Python:    the main checkout's .venv (AGENTS.md), else python on PATH; needs SCons (pip install scons).
rem   godot-cpp: godot_cpp=<dir> if given, else client\native\godot-cpp, else the main checkout's shared
rem              art-src\godot-cpp-cache\godot-cpp (6.5 GB built, so worktrees share one).
setlocal EnableExtensions
cd /d "%~dp0"

set "VSWHERE="
call :try_vswhere "%ProgramFiles(x86)%"
call :try_vswhere "%SystemDrive%\Program Files (x86)"
call :try_vswhere "%ProgramFiles%"
call :try_vswhere "%ProgramW6432%"
set "VSPATH="
if not defined VSWHERE goto find_vcvars
for /f "usebackq delims=" %%i in (`call "%%VSWHERE%%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSPATH=%%i"
:find_vcvars
set "VCVARS="
if defined VSPATH if exist "%VSPATH%\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%VSPATH%\VC\Auxiliary\Build\vcvars64.bat"
if not defined VCVARS call :try_vcvars "%SystemDrive%\Program Files\Microsoft Visual Studio"
if not defined VCVARS call :try_vcvars "%SystemDrive%\Program Files (x86)\Microsoft Visual Studio"
if not defined VCVARS (echo MSVC not found: install Visual Studio with C++ build tools & exit /b 1)
if "%BUILD_BAT_SHOW_MSVC%"=="1" goto show_msvc
call "%VCVARS%" >nul
if errorlevel 1 (echo vcvars64.bat failed & exit /b 1)
cd /d "%~dp0"

rem The main checkout (the folder holding the shared .git), also from a worktree.
set "MAIN="
for /f "usebackq delims=" %%i in (`git rev-parse --path-format^=absolute --git-common-dir 2^>nul`) do set "MAIN=%%~dpi"
if defined MAIN if "%MAIN:~-1%"=="\" set "MAIN=%MAIN:~0,-1%"

set "PY=python"
if defined MAIN if exist "%MAIN%\.venv\Scripts\python.exe" set "PY=%MAIN%\.venv\Scripts\python.exe"

set "GCPP="
echo(%* | findstr /c:"godot_cpp=" >nul
if not errorlevel 1 goto build
if exist "..\godot-cpp\SConstruct" goto build
if defined MAIN if exist "%MAIN%\art-src\godot-cpp-cache\godot-cpp\SConstruct" set "GCPP=godot_cpp=%MAIN:\=/%/art-src/godot-cpp-cache/godot-cpp"

:build
if not defined GCPP goto build_plain
"%PY%" -m SCons target=template_release -j4 "%GCPP%" %*
exit /b %errorlevel%
:build_plain
"%PY%" -m SCons target=template_release -j4 %*
exit /b %errorlevel%

:show_msvc
echo vcvars: %VCVARS%
exit /b 0

rem Sets VSWHERE if %1\Microsoft Visual Studio\Installer\vswhere.exe exists and none was found yet.
:try_vswhere
if defined VSWHERE exit /b 0
if "%~1"=="" exit /b 0
if exist "%~1\Microsoft Visual Studio\Installer\vswhere.exe" set "VSWHERE=%~1\Microsoft Visual Studio\Installer\vswhere.exe"
exit /b 0

rem Sets VCVARS to a <version>\<edition>\VC\Auxiliary\Build\vcvars64.bat under %1 (the last one found).
:try_vcvars
if not exist "%~1\" exit /b 0
for /d %%v in ("%~1\*") do for /d %%e in ("%%~v\*") do if exist "%%~e\VC\Auxiliary\Build\vcvars64.bat" set "VCVARS=%%~e\VC\Auxiliary\Build\vcvars64.bat"
exit /b 0
