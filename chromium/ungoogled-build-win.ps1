# Builds Tsubasa for Windows: ungoogled-chromium-windows at the Chromium the macOS build uses
# (159.0.8154.112), with Tsubasa's patches (chromium/patches/series) applied after ungoogled's and
# Windows' own, then tsubasa_win.dll (tsubasa/crates/tsubasa-win) beside chrome.exe.
#
#   powershell -ExecutionPolicy Bypass -File chromium\ungoogled-build-win.ps1 [-Root D:\tsubasa-chromium] [-Jobs 6]
#                                                                         [-Tag 159.0.8154.112-1.1] [-SkipChromium]
#
# Needs (as ungoogled-chromium-windows documents): Visual Studio 2022 with "Desktop development
# with C++" (MSVC, the Windows 11 SDK with its Debugging Tools), Python 3.11+, Git, about 120 GB
# free on -Root's drive, and many hours (a 6-core machine: most of a day; 16 GB of RAM wants
# -Jobs 6 or fewer). Built with it on 2026-11-28 (157), 2026-12-09 (158) and
# 2026-12-24 (159; about ten hours of compiling).
param(
  [string]$Root = "H:\tsubasa-chromium-159",
  [string]$Tag = "159.0.8154.112-1.1",
  [int]$Jobs = 0,
  [switch]$SkipChromium,
  # Resume a build that stopped (build.py --ci skips the steps already done).
  [switch]$Resume,
  # Clone Chromium with git instead of the source tarball (much bigger, much slower).
  [switch]$Clone,
  # Download, prune, patch and substitute, then stop before anything compiles (resume with -Resume).
  [switch]$PrepareOnly
)
$ErrorActionPreference = "Continue"
$repo = Split-Path -Parent $PSScriptRoot
function Fail($m) { Write-Host "FAILED: $m" -ForegroundColor Red; exit 1 }
function Step($m) { Write-Host "`n=== $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m ===" -ForegroundColor Cyan }

Step "checks"
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { Fail "Visual Studio 2022 isn't installed (winget install Microsoft.VisualStudio.2022.BuildTools, with the C++ workload)" }
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { Fail "Visual Studio has no C++ tools (add 'Desktop development with C++')" }
$vsYear = (& $vswhere -latest -products * -property catalog_productLineVersion)
# Visual Studio 2026 calls its product line "18"; Chromium names it by year.
$years = @{ "18" = "2026"; "17" = "2022"; "16" = "2019" }
if ($years.ContainsKey([string]$vsYear)) { $vsYear = $years[[string]$vsYear] }
# Chromium finds Visual Studio from these when it isn't in the default folder, and builds with the
# local one rather than Google's packaged toolchain.
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = "0"
# Visual Studio's and Chromium's scripts call vswhere by name.
$env:Path = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer;$env:Path"
$env:GYP_MSVS_VERSION = $vsYear
Set-Item "env:vs$($vsYear)_install" $vs
$kits = "${env:ProgramFiles(x86)}\Windows Kits\10"
if (Test-Path $kits) { $env:WINDOWSSDKDIR = $kits }
Write-Host "Visual Studio $vsYear at $vs"
# A Python of its own (3.11+), with ungoogled's two packages and the python3.exe it calls.
$py = "$env:LOCALAPPDATA\Programs\Python\Python312\python.exe"
if (-not (Test-Path $py)) { $py = (Get-Command python -ErrorAction SilentlyContinue).Source }
if (-not $py) { Fail "needs Python 3.11+ (winget install Python.Python.3.12)" }
& $py -m pip install --quiet --disable-pip-version-check httplib2==0.22.0 clang==21.1.7
if ($LASTEXITCODE -ne 0) { Fail "pip install httplib2 clang" }
$pyDir = Split-Path $py
if (-not (Test-Path "$pyDir\python3.exe")) { Copy-Item $py "$pyDir\python3.exe" }
$env:Path = "$pyDir;$pyDir\Scripts;$env:Path"
# build.py downloads with curl, once each; GitHub's connections can drop before any data, so
# give every download retries (curl reads .curlrc from CURL_HOME).
$curlHome = Join-Path $Root "curl"
New-Item -ItemType Directory -Force $curlHome | Out-Null
Set-Content -Encoding ascii (Join-Path $curlHome ".curlrc") "retry = 8`nretry-all-errors`nretry-delay = 5`nconnect-timeout = 30`n"
$env:CURL_HOME = $curlHome
Write-Host "Python: $py"
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { Fail "needs Git" }
New-Item -ItemType Directory -Force $Root | Out-Null
$free = (Get-PSDrive ((Resolve-Path $Root).Drive.Name)).Free / 1GB
if ($free -lt 110) { Write-Host "warning: only $([int]$free) GB free on $Root's drive (about 120 needed)" -ForegroundColor Yellow }

$ug = Join-Path $Root "ungoogled-chromium-windows"
if (-not $SkipChromium) {
  Step "ungoogled-chromium-windows $Tag"
  if (-not (Test-Path $ug)) {
    git clone --recurse-submodules --shallow-submodules --branch $Tag --depth 1 https://github.com/ungoogled-software/ungoogled-chromium-windows.git $ug
    if ($LASTEXITCODE -ne 0) { Fail "clone (is $Tag a tag of ungoogled-chromium-windows?)" }
  }
  $version = (Get-Content (Join-Path $ug "ungoogled-chromium\chromium_version.txt")).Trim()
  # Tsubasa's patches are made against the macOS build's Chromium 159; later ones usually take
  # them with offsets, and build.py stops on any that doesn't apply.
  if ($version -notlike "159.*") { Write-Host "note: Chromium $version here; Tsubasa's patches are made against 159" -ForegroundColor Yellow }

  Step "Tsubasa's patches, for after the domain substitution"
  # On macOS Tsubasa's patches go on after ungoogled's patches *and* its domain substitution, so
  # their context has the substituted domains. build.py substitutes after every patch in its
  # series, so Tsubasa's aren't in it: the wrapper applies them right after the substitution.
  $tp = Join-Path $ug "tsubasa-patches"
  $dest = Join-Path $tp "tsubasa"
  New-Item -ItemType Directory -Force $dest | Out-Null
  Copy-Item (Join-Path (Join-Path $repo "chromium\patches") "tsubasa\*.patch") $dest -Force
  Copy-Item (Join-Path $repo "chromium\patches\series") (Join-Path $tp "series") -Force
  # Patches rebased for a later Chromium than the macOS build's (patches\chromium-<major>\tsubasa)
  # take the place of the same-named ones.
  $major = $version.Split(".")[0]
  $rebased = Join-Path $repo "chromium\patches\chromium-$major\tsubasa"
  if (Test-Path $rebased) {
    Copy-Item (Join-Path $rebased "*.patch") $dest -Force
    Write-Host "Rebased for Chromium $($major): $((Get-ChildItem $rebased -Filter *.patch).Name -join ', ')"
  }
  # branding.patch is made on ungoogled-chromium-macos, whose patches set the bundle id first;
  # Windows has Chromium's own in that line.
  $brand = Join-Path $dest "branding.patch"
  $text = [IO.File]::ReadAllText($brand)
  [IO.File]::WriteAllText($brand, $text.Replace("-MAC_BUNDLE_ID=io.ungoogled-software.ungoogled-chromium", "-MAC_BUNDLE_ID=org.chromium.Chromium"))
  # An earlier version of this script put them in Windows' series: out again.
  $series = Join-Path $ug "patches\series"
  (Get-Content $series) | Where-Object { $_ -notmatch '^tsubasa/' } | Set-Content -Encoding ascii $series
  $env:TSUBASA_PATCHES = $tp

  Step "build (download, prune, patch, domain substitution, gn, ninja)"
  Push-Location $ug
  # build.py through a wrapper that lets 7-Zip skip the archive's symbolic links (see the .py).
  $buildArgs = @((Join-Path $PSScriptRoot "ungoogled-build-win.py"), $ug)
  if ($Jobs -gt 0) { $buildArgs += @("-j", "$Jobs") }
  if ($Resume) { $buildArgs += "--ci" }
  $env:TSUBASA_PREPARE_ONLY = if ($PrepareOnly) { "1" } else { "0" }
  # The source tarball, as on macOS (with ungoogled's own pruning and domain lists).
  if (-not $Clone) { $buildArgs += "--tarball" }
  & $py @buildArgs
  $code = $LASTEXITCODE
  Pop-Location
  if ($code -ne 0) { Fail "build.py (a patch that doesn't apply names its file in the log above)" }
  if ($PrepareOnly) {
    Step "PREPARED: source patched, nothing compiled. Build with -Resume."
    exit 0
  }

}

Step "tsubasa_win.dll (release)"
& powershell -ExecutionPolicy Bypass -File (Join-Path $repo "tsubasa\scripts\win.ps1") build -Release
if ($LASTEXITCODE -ne 0) { Fail "tsubasa_win.dll" }
$out = Get-ChildItem (Join-Path $ug "build\src\out") -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path (Join-Path $_.FullName "chrome.exe") } | Select-Object -First 1
if ($out) {
  Copy-Item (Join-Path $repo "tsubasa\target\release\tsubasa_win.dll") $out.FullName -Force
  Copy-Item (Join-Path $repo "tsubasa\target\release\tsubasa.exe") $out.FullName -Force
  Write-Host "Tsubasa: $($out.FullName)\chrome.exe (finds tsubasa_win.dll beside it; --tsubasa-plain for plain Chromium)"
  if (-not $SkipChromium) {
    Step "the installer"
    & powershell -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "installer-win.ps1") -Src (Join-Path $ug "build\src") -Jobs $(if ($Jobs -gt 0) { $Jobs } else { 6 })
    if ($LASTEXITCODE -ne 0) { Fail "the installer" }
  }
} else {
  Write-Host "chrome.exe not found under $ug\build\src\out: copy tsubasa\target\release\tsubasa_win.dll beside it, or pass --tsubasa-ui=<path>"
}
