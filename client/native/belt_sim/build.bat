@echo off
rem Builds client\native\bin\belt_sim.windows.template_release.x86_64.dll with MSVC (docs/RUNNING.md).
rem Works from cmd, PowerShell and agent shells (Git Bash: cmd //c "client/native/belt_sim/build.bat"), in the
rem main checkout or a worktree. Extra arguments go to SCons (e.g. -j8, godot_cpp=<dir>).
rem   MSVC:      found with vswhere (Visual Studio Installer's own tool), any edition or version.
rem   Python:    the main checkout's .venv (AGENTS.md), else python on PATH; needs SCons (pip install scons).
rem   godot-cpp: godot_cpp=<dir> if given, else client\native\godot-cpp, else the main checkout's shared
rem              art-src\godot-cpp-cache\godot-cpp (6.5 GB built, so worktrees share one).
setlocal EnableExtensions
cd /d "%~dp0"

set "PF86=%ProgramFiles(x86)%"
if not defined PF86 set "PF86=%ProgramFiles%"
set "VSWHERE=%PF86%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (echo vswhere not found: install Visual Studio with C++ build tools & exit /b 1)
set "VSPATH="
for /f "usebackq delims=" %%i in (`call "%%VSWHERE%%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSPATH=%%i"
if not defined VSPATH (echo MSVC not found: Visual Studio's C++ build tools are needed & exit /b 1)
call "%VSPATH%\VC\Auxiliary\Build\vcvars64.bat" >nul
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
