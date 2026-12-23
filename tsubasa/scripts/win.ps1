# Tsubasa on Windows: build, run and check the Windows interface (crates/tsubasa-win).
#
#   tsubasa\scripts\win.ps1 build [-Release]     tsubasa_win.dll, tsubasa.exe, tsubasa-win-test.exe
#   tsubasa\scripts\win.ps1 run [-Release] [url...]  the test host (WebView2 pages), your profile
#   tsubasa\scripts\win.ps1 selftest [-Out dir]  drives the UI on screen, writes screenshots (its
#                                               parts run side by side, each in Out\1, Out\2...)
#   tsubasa\scripts\win.ps1 test                 the core's and the Windows crate's unit tests
#
# Toolchain: rustup (the pinned 1.99.1, host x86_64-pc-windows-gnu) and WinLibs' MinGW-w64 for the
# bundled SQLite's C. `winget install Rustlang.Rustup BrechtSanders.WinLibs.POSIX.UCRT`, then
# `rustup set default-host x86_64-pc-windows-gnu`. The MSVC toolchain works too
# (x86_64-pc-windows-msvc with Visual Studio's Build Tools); Chromium's own build uses MSVC's ABI and
# loads the DLL through its C ABI either way.
param(
  [Parameter(Position = 0)][string]$Command = "build",
  [switch]$Release,
  [string]$Out = "",
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)
# Native tools write progress to stderr; failures are checked by exit code.
$ErrorActionPreference = "Continue"
$root = Split-Path -Parent $PSScriptRoot
$env:Path = "$env:USERPROFILE\.cargo\bin;$env:Path"
$winlibs = Get-ChildItem "$env:LOCALAPPDATA\Microsoft\WinGet\Packages" -Directory -Filter "BrechtSanders.WinLibs*" -ErrorAction SilentlyContinue | Select-Object -First 1
if ($winlibs) { $env:Path = "$($winlibs.FullName)\mingw64\bin;$env:Path" }
# .cargo/config.toml points at the Mac's build SSD; on Windows, build inside the tree.
if (-not $env:CARGO_TARGET_DIR) { $env:CARGO_TARGET_DIR = "$root\target" }
$profileDir = if ($Release) { "release" } else { "debug" }
$bin = "$env:CARGO_TARGET_DIR\$profileDir"

function Build {
  $flags = @("build", "-p", "tsubasa-win", "-p", "tsubasa-cli")
  if ($Release) { $flags += "--release" }
  Push-Location $root
  try { & cargo @flags; if ($LASTEXITCODE -ne 0) { throw "cargo build failed" } } finally { Pop-Location }
  # The GNU target loads WebView2's loader as a DLL: it goes beside the test host.
  $loader = Get-ChildItem "$env:CARGO_TARGET_DIR\$profileDir\build" -Recurse -Filter WebView2Loader.dll -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\x64\\' } | Select-Object -First 1
  if ($loader) { Copy-Item $loader.FullName $bin -Force }
  Write-Host "Built: $bin\tsubasa_win.dll, $bin\tsubasa.exe, $bin\tsubasa-win-test.exe"
}

switch ($Command) {
  "build" { Build }
  "run" { Build; & "$bin\tsubasa-win-test.exe" @Rest }
  "selftest" {
    Build
    if (-not $Out) { $Out = "$env:TEMP\tsubasa-selftest-shots" }
    Remove-Item $Out -Recurse -Force -ErrorAction SilentlyContinue
    # The parts don't depend on each other. The first (real mouse and keys) starts last, in front.
    $parts = 8, 7, 6, 5, 4, 3, 2, 1
    $running = foreach ($n in $parts) {
      New-Item -ItemType Directory -Force "$Out\$n" | Out-Null
      Start-Process "$bin\tsubasa-win-test.exe" -ArgumentList "--profile", "$env:TEMP\tsubasa-selftest-profile-$n", "--selftest", "$Out\$n", "--part", $n -PassThru
      Start-Sleep -Milliseconds 800
    }
    $running | Wait-Process -Timeout 120 -ErrorAction SilentlyContinue
    $stuck = @($running | Where-Object { -not $_.HasExited })
    $stuck | Stop-Process
    foreach ($n in 1..8) { Write-Host "-- part $n"; Get-Content "$Out\$n\selftest.txt" -Encoding UTF8 -ErrorAction SilentlyContinue }
    if ($stuck) { throw "$($stuck.Count) part(s) of the self test didn't finish" }
    Write-Host "Screenshots: $Out"
  }
  "test" {
    Push-Location $root
    try { & cargo test -p tsubasa-core -p tsubasa-win -p tsubasa-cli; if ($LASTEXITCODE -ne 0) { throw "tests failed" } } finally { Pop-Location }
  }
  default { throw "unknown command: $Command (build, run, selftest, test)" }
}
