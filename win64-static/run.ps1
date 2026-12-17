# win64-static の組み立てと確かめを回す。ランナーでも手元の PC でも同じものを使う。
# Visual Studio (v145 の C++ ビルドツール) の環境を読み、MSYS2 の bash で fetch-sources.sh・build.sh・check-*.sh を呼ぶ。
#
# 例 (手元): pwsh -File win64-static\run.ps1 -Sources $env:TEMP\ffs\src -Ffmpeg <タグを取り出したソース> -Work $env:TEMP\ffs\work -Out $env:TEMP\ffs\out
#
# このフォルダの .sh は LF のままで置くこと (core.autocrlf=false で取り出す)。
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Sources,
    [Parameter(Mandatory)][string]$Ffmpeg,
    [Parameter(Mandatory)][string]$Work,
    [Parameter(Mandatory)][string]$Out,
    [string]$Msys2Root = 'C:\msys64',
    # clang-cl のあるフォルダ。省くと Visual Studio の「C++ Clang コンパイラ」
    [string]$LlvmBin,
    # 求める Clang の版 (DamukoPla を組む Visual Studio の Clang と同じにする)
    [string]$ClangVersion = '22.1.3',
    # slim の configure に足す引数 (試しの組)
    [string]$ExtraConfigure = ''
)
$ErrorActionPreference = 'Stop'

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vsPath) { throw 'MSVC (C++ ビルドツール) を持つ Visual Studio が見つかりません。' }
cmd /c "call `"$(Join-Path $vsPath 'VC\Auxiliary\Build\vcvars64.bat')`" >nul 2>&1 && set" | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { Set-Item -Path "env:$($Matches[1])" -Value $Matches[2] }
}
if (-not $LlvmBin) { $LlvmBin = Join-Path $vsPath 'VC\Tools\Llvm\x64\bin' }
$clang = (& (Join-Path $LlvmBin 'clang-cl.exe') --version)[0]
if ($clang -notmatch "version $([regex]::Escape($ClangVersion))\b") { throw "Clang の版が $ClangVersion ではありません: $clang" }

$env:LLVM_BIN = $LlvmBin
$env:MSYSTEM = 'UCRT64'
$env:CHERE_INVOKING = '1'
$env:MSYS2_PATH_TYPE = 'inherit'
$bash = Join-Path $Msys2Root 'usr\bin\bash.exe'
$root = (Split-Path -Parent $PSScriptRoot).Replace('\', '/')

function Invoke-Bash([string]$Command) {
    & $bash -lc "set -eo pipefail; $Command"
    if ($LASTEXITCODE -ne 0) { throw "失敗しました (終了コード $LASTEXITCODE): $Command" }
}

$packages = @('make', 'diffutils') + (@('meson', 'ninja', 'nasm', 'cmake', 'pkgconf') | ForEach-Object { "mingw-w64-ucrt-x86_64-$_" })
Invoke-Bash "pacman -S --noconfirm --needed $($packages -join ' ')"

$env:FF_CONFIGURE = & $bash -lc "bash '$root/.github/scripts/compose-configure.sh' '$root/slim/configure.txt' '$ExtraConfigure'"
if ($LASTEXITCODE -ne 0 -or -not $env:FF_CONFIGURE) { throw 'configure の引数を作れません。' }

$env:FF_VERSION = & git -C $Ffmpeg describe --tags --always
if ($LASTEXITCODE -ne 0 -or -not $env:FF_VERSION) { throw 'FFmpeg のソースの版を読めません。' }

$paths = @($Sources, $Ffmpeg, $Work, $Out) | ForEach-Object { [System.IO.Path]::GetFullPath($_).Replace('\', '/') }
Invoke-Bash "cd '$root' && bash linux-slim/fetch-sources.sh slim/sources.txt '$($paths[0])' zlib soxr dav1d ffnvcodec opus lame svtav1"
$log = "$($paths[2])-build.log"
Invoke-Bash "bash '$root/win64-static/build.sh' '$($paths[0])' '$($paths[1])' '$($paths[2])' '$($paths[3])' 2>&1 | tee '$log'"
# 試しの組は、決めた構成から外れるのが目的なので、結果を残すだけで止めない
if ($ExtraConfigure) {
    & $bash -lc "bash '$root/slim/check-configure.sh' '$log'"
} else {
    Invoke-Bash "bash '$root/slim/check-configure.sh' '$log'"
}
Invoke-Bash "bash '$root/win64-static/check-libs.sh' '$($paths[3])' '$($paths[2])'"

# 組んだ道具の版。リリースの .json に入れる
$msys = @{}
foreach ($line in & $bash -lc 'pacman -Q make mingw-w64-ucrt-x86_64-meson mingw-w64-ucrt-x86_64-ninja mingw-w64-ucrt-x86_64-nasm mingw-w64-ucrt-x86_64-cmake') {
    $name, $version = $line -split ' '
    $msys[($name -replace '^mingw-w64-ucrt-x86_64-', '')] = $version
}
[ordered]@{
    clang = $clang
    msvc_tools = $env:VCToolsVersion
    windows_sdk = "$env:WindowsSDKVersion".TrimEnd('\')
    meson = $msys.meson; ninja = $msys.ninja; nasm = $msys.nasm; cmake = $msys.cmake; make = $msys.make
} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $Work 'tools.json') -Encoding utf8NoBOM
Get-Content -LiteralPath (Join-Path $Work 'tools.json')
exit 0
