@echo off
rem ===================================================================
rem  build-rex-m2ex.cmd - build REX (romans.sln) and/or M2EX
rem  (medieval2.sln) from the m2tw engine source tree.
rem
rem  Run it from a plain cmd.exe prompt (not the VS developer prompt):
rem  it finds MSBuild itself through vswhere.
rem
rem  Usage:  build-rex-m2ex.cmd [Config] [Target]
rem      Config : Fast ^| Debug (default) ^| Release ^| Bench ^| Retail
rem               (Debug-san / Bench-clang / Retail-clang need ClangCL and are not
rem               supported by this script; see the upstream docs/HOW_COMPILE.md)
rem      Target : all (default) ^| romans ^| medieval2
rem
rem  Example: build-rex-m2ex.cmd Release all
rem
rem  Prerequisites (see BUILD-GUIDE.md):
rem    - Visual Studio 2026 with the v145 / Preview MSVC toolset
rem    - nuget.exe on PATH, or MSBuild: packages.config restore falls back to
rem      msbuild <sln> /t:Restore /p:RestorePackagesConfig=true
rem    - network access on first run (vcpkg + NuGet restore)
rem ===================================================================
setlocal EnableExtensions EnableDelayedExpansion

set "CFG=%~1"
if "%CFG%"=="" set "CFG=Debug"
set "WHAT=%~2"
if "%WHAT%"=="" set "WHAT=all"

set "REPO=%~dp0"
if "%REPO:~-1%"=="\" set "REPO=%REPO:~0,-1%"

echo(
echo === m2tw build: config=%CFG% target=%WHAT%
echo === repo: %REPO%
echo(

rem --- 0. validate the config ------------------------------------------
set "CFGOK="
for %%C in (Fast Debug Release Bench Retail) do if /i "%CFG%"=="%%C" set "CFGOK=%%C"
if not defined CFGOK (
    echo [x] unsupported config "%CFG%"
    echo     Use one of: Fast ^| Debug ^| Release ^| Bench ^| Retail.
    echo     Debug-san / Bench-clang / Retail-clang need ClangCL ^+ clang vcpkg
    echo     triplets; see the upstream docs/HOW_COMPILE.md.
    exit /b 1
)
rem Normalise to the canonical name so the MSBuild configuration matches.
set "CFG=%CFGOK%"

if "%REPO:~0,2%"=="\\" (
    echo [x] This script is on a UNC path ^(shared folder^): %REPO%
    echo     Copy the source tree to a local disk first, e.g. C:\dev\m2tw.
    exit /b 1
)
if not exist "%REPO%\romans.sln" (
    echo [x] romans.sln not found in %REPO%
    echo     Put this script in the repo root, next to romans.sln / medieval2.sln.
    exit /b 1
)
cd /d "%REPO%" || (echo [x] cannot cd to %REPO% & exit /b 1)

rem --- 1. locate MSBuild ------------------------------------------------
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" set "VSWHERE=%ProgramFiles%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (
    echo [x] vswhere.exe not found - Visual Studio is not installed.
    echo     Install Visual Studio 2026 with "Desktop development with C++".
    exit /b 1
)
set "MSBUILD="
set "VSINSTALL="
set "TMPF=%TEMP%\m2tw_vswhere.txt"

"%VSWHERE%" -latest -prerelease -products * -requires Microsoft.Component.MSBuild -find MSBuild\**\Bin\amd64\MSBuild.exe > "%TMPF%" 2>nul
set /p MSBUILD=<"%TMPF%"
"%VSWHERE%" -latest -prerelease -products * -property installationPath > "%TMPF%" 2>nul
set /p VSINSTALL=<"%TMPF%"
del "%TMPF%" >nul 2>nul

if not defined MSBUILD (
    echo [x] No MSBuild.exe found - install the C++ workload of Visual Studio 2026.
    exit /b 1
)
echo [i] MSBuild: !MSBUILD!
echo [i] VS install: !VSINSTALL!

rem --- 2. check the pinned toolset --------------------------------------
if exist "!VSINSTALL!\VC\Auxiliary\Build\Microsoft.VCToolsVersion.Preview.txt" (
    set /p M2TW_TOOLSET=<"!VSINSTALL!\VC\Auxiliary\Build\Microsoft.VCToolsVersion.Preview.txt"
    echo [i] Preview MSVC toolset: !M2TW_TOOLSET!
) else (
    echo [warn] Microsoft.VCToolsVersion.Preview.txt not found in the VS install.
    echo     The project pins the *Preview* MSVC toolset; without it MSBuild
    echo     falls back to the stable toolset and may mismatch the vcpkg binaries.
    echo     Fix: VS Installer ^> Modify ^> add "MSVC Build Tools for x64/x86 (Preview)"
    echo     and/or switch the update channel to Insiders.
    echo(
)

rem --- 3. vcpkg ---------------------------------------------------------
rem Retry a failed bootstrap 3 times, 30 s apart (upstream CI parity); the first
rem run on a slow network often needs more than one attempt. ping is the
rem cmd-compatible ~30 s sleep (timeout fails when stdin is redirected).
if not exist "vcpkg\vcpkg.exe" (
    echo [i] bootstrapping vcpkg ...
    call "%REPO%\bootstrap_vcpkg.bat"
    if errorlevel 1 (
        echo [warn] vcpkg bootstrap failed ^(attempt 1/3^); retrying in 30 s ...
        ping -n 31 127.0.0.1 >nul
        call "%REPO%\bootstrap_vcpkg.bat"
    )
    if errorlevel 1 (
        echo [warn] vcpkg bootstrap failed ^(attempt 2/3^); retrying in 30 s ...
        ping -n 31 127.0.0.1 >nul
        call "%REPO%\bootstrap_vcpkg.bat"
    )
    if errorlevel 1 (
        echo [x] vcpkg bootstrap failed after 3 attempts.
        echo     Check the network/proxy/antivirus, delete the vcpkg folder and re-run.
        exit /b 1
    )
)
echo [i] vcpkg install --triplet x64-windows-static-md
"vcpkg\vcpkg.exe" install --triplet x64-windows-static-md
if errorlevel 1 (echo [x] vcpkg install failed & exit /b 1)
"vcpkg\vcpkg.exe" integrate install
if errorlevel 1 (echo [x] vcpkg integrate install failed & exit /b 1)

rem --- 4. NuGet ---------------------------------------------------------
rem packages.config restore: nuget.exe when available, otherwise the upstream
rem HOW_COMPILE method through MSBuild (/t:Restore /p:RestorePackagesConfig=true).
if not exist "packages\Microsoft.DXSDK.D3DX.9.29.952.8" (
    where nuget.exe >nul 2>nul
    if errorlevel 1 (
        echo [i] nuget.exe not found; restoring packages.config through MSBuild.
        "%MSBUILD%" "romans.sln" /t:Restore /p:RestorePackagesConfig=true /nologo /v:minimal
        if errorlevel 1 (echo [x] msbuild restore romans.sln failed & exit /b 1)
        "%MSBUILD%" "medieval2.sln" /t:Restore /p:RestorePackagesConfig=true /nologo /v:minimal
        if errorlevel 1 (echo [x] msbuild restore medieval2.sln failed & exit /b 1)
    ) else (
        echo [i] nuget restore ...
        nuget restore "romans.sln"
        if errorlevel 1 (echo [x] nuget restore romans.sln failed & exit /b 1)
        nuget restore "medieval2.sln"
        if errorlevel 1 (echo [x] nuget restore medieval2.sln failed & exit /b 1)
    )
) else (
    echo [i] NuGet packages already present.
)

rem --- 5. build ---------------------------------------------------------
rem The trailing backslash matters: romans.vcxproj/medieval2.vcxproj build the LuaJIT include
rem path as $(VcpkgInstalledDir)$(VcpkgTriplet)\include\luajit, so the property must end in \\
rem or you get 'cannot open include file: lua.hpp'. Unquoted, so paths must not contain spaces.
set "ARGS=/p:Configuration=%CFG% /p:Platform=x64 /p:VcpkgManifestInstall=false /p:VcpkgInstalledDir=%REPO%\vcpkg_installed\ /nologo /v:minimal /clp:ForceNoAlign"

set "SRCS="
if /i "%WHAT%"=="all" set "SRCS=romans medieval2"
if /i "%WHAT%"=="romans" set "SRCS=romans"
if /i "%WHAT%"=="medieval2" set "SRCS=medieval2"
if not defined SRCS (
    echo [x] unknown target "%WHAT%" ^(use: all ^| romans ^| medieval2^)
    exit /b 1
)

for %%S in (!SRCS!) do (
    echo(
    echo === %%S.sln: build-order prerequisites
    "%MSBUILD%" "%%S.sln" /t:NvTriStrip %ARGS%
    if errorlevel 1 goto :fail
    "%MSBUILD%" "%%S.sln" /t:BaseClasses %ARGS%
    if errorlevel 1 goto :fail
    echo === %%S.sln: full build %CFG%^|x64
    "%MSBUILD%" "%%S.sln" /m %ARGS%
    if errorlevel 1 goto :fail
)

echo(
echo === done.
if exist "bin\romans\%CFG%\REX.exe" echo     "%REPO%\bin\romans\%CFG%\REX.exe"
if exist "bin\medieval2\%CFG%\M2EX.exe" echo     "%REPO%\bin\medieval2\%CFG%\M2EX.exe"
exit /b 0

:fail
echo(
echo [x] BUILD FAILED
echo     Common fixes:
echo       "cannot open include file 'boost/...'"  ^-^> vcpkg install / integrate missing
echo       "d3dx9.h not found"                     ^-^> nuget restore, packages\ must be in repo root
echo       "cannot open input file 'strmbasd.lib'" ^-^> built by the BaseClasses step above
echo       unity_*.cpp C1083 after a pull         ^-^> stale obj dirs: rd /s /q obj, then re-run
echo       toolset v145 missing                    ^-^> Visual Studio 2026 not installed
echo     See BUILD-GUIDE.md section 9.
exit /b 1
