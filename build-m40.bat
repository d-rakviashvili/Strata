@echo off
setlocal EnableExtensions DisableDelayedExpansion
rem Windows x64, native Tesla M40. Keep this build separate from the packaged engines.
set "ROOT=%~dp0."
set "BUILD=%~dp0build-maxwell-native"
if defined CUDA_PATH_V12_8 set "CUDA_PATH=%CUDA_PATH_V12_8%"
if not exist "%CUDA_PATH%\bin\nvcc.exe" (
  echo Set CUDA_PATH to a CUDA 12.x toolkit with nvcc.exe.
  exit /b 1
)
set "PATH=%CUDA_PATH%\bin;%PATH%"
nvcc --list-gpu-code | findstr /x sm_52 >nul
if errorlevel 1 (
  echo This toolkit cannot target sm_52. Use CUDA 12.8.
  exit /b 1
)

if /i not "%VSCMD_ARG_TGT_ARCH%"=="x64" (
  call "%ProgramFiles%\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat" || exit /b 1
)
for %%T in (cl cmake ninja) do (
  where %%T >nul 2>&1
  if errorlevel 1 (
    echo %%T is missing. Use an x64 VS Developer Command Prompt with CMake and Ninja on PATH.
    exit /b 1
  )
)
if not defined CMAKE_BUILD_PARALLEL_LEVEL set "CMAKE_BUILD_PARALLEL_LEVEL=8"

call :build flash_next "%BUILD%" || exit /b 1
call :build q4_lite "%~dp0build-maxwell-q4" || exit /b 1
exit /b 0

:build
set "GEOMETRY=%~1"
set "BUILD=%~2"
echo Building M40 engine for %GEOMETRY% ...
cmake -S "%ROOT%\engine" -B "%BUILD%" -G Ninja ^
  -DSTRATA_GEOMETRY=%GEOMETRY% -DSTRATA_Q4S=ON ^
  -DCMAKE_BUILD_TYPE=Release -DSTRATA_ENABLE_CUDA=ON -DSTRATA_BUILD_TESTS=OFF ^
  -DCMAKE_CUDA_ARCHITECTURES=52 -DSTRATA_EXPERIMENTAL_SM60=ON ^
  "-DCMAKE_CUDA_COMPILER=%CUDA_PATH%\bin\nvcc.exe" "-DCUDAToolkit_ROOT=%CUDA_PATH%" ^
  -DCMAKE_CUDA_FLAGS=--use-local-env -DSTRATA_ISA_FLOOR=avx || exit /b 1

rem Test the runtime and launch a native kernel before compiling the large engine.
cmake --build "%BUILD%" --target strata-device || exit /b 1
"%BUILD%\strata-device.exe" --selftest || exit /b 1
cmake --build "%BUILD%" --target strata || exit /b 1
"%BUILD%\strata.exe" --version || exit /b 1
"%BUILD%\strata.exe" --families || exit /b 1

"%BUILD%\strata.exe" --geometry | findstr /x "%GEOMETRY%" || exit /b 1

rem Source setup reads this stamp only after the checks above have passed.
powershell.exe -NoProfile -Command ^
  "$ErrorActionPreference='Stop';" ^
  "$cache=Join-Path $env:BUILD 'CMakeCache.txt';" ^
  "$v=(Select-String -LiteralPath $cache -Pattern '^CMAKE_PROJECT_VERSION:STATIC=(.+)$').Matches[0].Groups[1].Value;" ^
  "$meta=@{source='local'; geometry=$env:GEOMETRY; version=$v; toolkit=12; archs=@(52); vision='none'; isa_floor='avx'; lib_dirs=@((Join-Path $env:CUDA_PATH 'bin'))};" ^
  "[IO.File]::WriteAllText((Join-Path $env:BUILD 'BUILD.json'), ($meta | ConvertTo-Json));" ^
  "$files=foreach ($name in 'strata.exe','BUILD.json') {" ^
  "  $f=Get-Item -LiteralPath (Join-Path $env:BUILD $name);" ^
  "  $sha=[Security.Cryptography.SHA256]::Create(); $stream=$f.OpenRead();" ^
  "  try { $hash=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','') } finally { $stream.Dispose(); $sha.Dispose() };" ^
  "  @{path=$name; bytes=$f.Length; sha256=$hash}" ^
  "};" ^
  "$component=@{schema_version=2; id='strata-engine'; version=$v; platform='windows-x86_64'; backend='cuda';" ^
  "  entrypoint='strata.exe'; build_id=('local-sm52-' + $files[0].sha256.Substring(0,12)); archs=@('sm_52'); local=$true; files=$files};" ^
  "if ($env:GEOMETRY -eq 'q4_lite') {" ^
  "  $component.id='strata-q4-lite'; $component.shape='q4_lite';" ^
  "  $component.features=@('strata_on_main','strata_q4s_tier','strata_spec_long_ctx')" ^
  "};" ^
  "[IO.File]::WriteAllText((Join-Path $env:BUILD 'engine-component.json'), ($component | ConvertTo-Json -Depth 4))" || exit /b 1
echo M40 engine ready in "%BUILD%\strata.exe"
exit /b 0
