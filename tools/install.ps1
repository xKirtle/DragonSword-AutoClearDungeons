# Copies the AutoClear mod into the game's UE4SS Mods folder. Never touches the player's data (AutoClear.sav in the save folder, or an older clears.txt).
# The native part (dlls/main.dll) is copied when it has been built (native/build); the game must be closed for
# that, since it keeps the DLL open.
param(
  [string]$GameDir = 'C:\Program Files (x86)\Steam\steamapps\common\DragonSword  Awakening'
)
$ErrorActionPreference = 'Stop'
$mods = Join-Path $GameDir 'DS\Binaries\Win64\ue4ss\Mods'
if (-not (Test-Path $mods)) { throw "UE4SS Mods folder not found: $mods (is UE4SS installed?)" }
$src = Join-Path $PSScriptRoot '..\AutoClear'
$dst = Join-Path $mods 'AutoClear'
New-Item -ItemType Directory -Force (Join-Path $dst 'Scripts') | Out-Null
Copy-Item (Join-Path $src 'Scripts\main.lua') (Join-Path $dst 'Scripts\main.lua') -Force
Copy-Item (Join-Path $PSScriptRoot '..\README.md') (Join-Path $dst 'README.md') -Force
if (-not (Test-Path (Join-Path $dst 'enabled.txt'))) { New-Item -ItemType File (Join-Path $dst 'enabled.txt') | Out-Null }
Write-Host "Installed the Lua mod to $dst (press Ctrl+R in game to reload)"

$dll = Get-ChildItem (Join-Path $PSScriptRoot '..\native\build') -Recurse -Filter 'main.dll' -ErrorAction SilentlyContinue |
       Where-Object { $_.FullName -match 'Game__Shipping__Win64' } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($dll) {
  $target = Join-Path $dst 'dlls\main.dll'
  if ((Test-Path $target) -and ((Get-FileHash $target).Hash -eq (Get-FileHash $dll.FullName).Hash)) {
    Write-Host 'Native part already up to date'
  } elseif (Get-Process DSClient-Win64-Shipping -ErrorAction SilentlyContinue) {
    Write-Warning 'The game is running: close it, then run this again to install the native part'
  } else {
    New-Item -ItemType Directory -Force (Join-Path $dst 'dlls') | Out-Null
    Copy-Item $dll.FullName $target -Force
    Write-Host "Installed the native part to $target"
  }
}
