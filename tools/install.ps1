# Copies the AutoClear mod into the game's UE4SS Mods folder. Keeps the player's clears.txt.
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
Copy-Item (Join-Path $src 'README.md') (Join-Path $dst 'README.md') -Force
if (-not (Test-Path (Join-Path $dst 'enabled.txt'))) { New-Item -ItemType File (Join-Path $dst 'enabled.txt') | Out-Null }
Write-Host "Installed to $dst (press Ctrl+R in game to reload)"
