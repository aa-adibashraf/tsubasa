# Builds Chromium's installer with Tsubasa in it: one TsubasaSetup.exe that installs the browser for
# the person who runs it (%LOCALAPPDATA%\Tsubasa\Application, no administrator), registers it with
# Windows as a browser (Settings > Apps > Default apps) and can be uninstalled from Settings.
# Running a newer one updates it. After ungoogled-build-win.ps1, which calls this at its end.
#
#   powershell -ExecutionPolicy Bypass -File chromium\installer-win.ps1 [-Src <chromium src>]
#                                                [-Bin <folder with tsubasa_win.dll>] [-Jobs 6] [-Out <file>]
#
# It isn't signed: Windows may ask about it when it comes from the internet.
param(
  [string]$Src = "H:\tsubasa-chromium-159\ungoogled-chromium-windows\build\src",
  [string]$Bin,
  [int]$Jobs = 6,
  [string]$Out
)
$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot
if (-not $Bin) { $Bin = Join-Path $repo "tsubasa\target\release" }
if (-not $Out) { $Out = Join-Path (Split-Path -Parent $Src) "TsubasaSetup.exe" }
$build = Join-Path $Src "out\Default"
function Fail($m) { Write-Host "FAILED: $m" -ForegroundColor Red; exit 1 }

# What the installer takes from the build's folder beside Chromium's own (chrome.release).
foreach ($f in "tsubasa_win.dll", "tsubasa.exe") {
  $from = Join-Path $Bin $f
  if (-not (Test-Path $from)) { Fail "$from isn't there (tsubasa\scripts\win.ps1 build -Release)" }
  if ((Resolve-Path $Bin).Path -ne (Resolve-Path $build).Path) { Copy-Item $from $build -Force }
}
foreach ($e in "webstore", "pip", "translate") {
  $to = Join-Path $build "tsubasa-extensions\$e"
  New-Item -ItemType Directory -Force $to | Out-Null
  Copy-Item (Join-Path $repo "chromium\extensions\$e\*") $to -Force
}

$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (-not $vs) { Fail "Visual Studio has no C++ tools" }
$year = [string](& $vswhere -latest -products * -property catalog_productLineVersion)
$years = @{ "18" = "2026"; "17" = "2022"; "16" = "2019" }
if ($years.ContainsKey($year)) { $year = $years[$year] }
$env:DEPOT_TOOLS_WIN_TOOLCHAIN = "0"
$env:GYP_MSVS_VERSION = $year
Set-Item "env:vs$($year)_install" $vs
$env:WINDOWSSDKDIR = "${env:ProgramFiles(x86)}\Windows Kits\10"
$py = "$env:LOCALAPPDATA\Programs\Python\Python312"
$env:Path = "$(Split-Path $vswhere);$py;$env:Path"
# (The packed files are inputs ninja only learns of once an installer was made.)
Remove-Item (Join-Path $build "mini_installer.exe") -ErrorAction SilentlyContinue
$vars = Join-Path $vs "VC\Auxiliary\Build\vcvars64.bat"
& cmd.exe /c "call `"$vars`" >nul && cd /d `"$Src`" && third_party\ninja\ninja.exe -C out\Default -j $Jobs chrome mini_installer"
if ($LASTEXITCODE -ne 0) { Fail "ninja" }
Copy-Item (Join-Path $build "mini_installer.exe") $Out -Force
Write-Host "$Out ($([int]((Get-Item $Out).Length / 1MB)) MB)"
