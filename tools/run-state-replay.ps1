# Run state replay on the game's own engine (docs/testing.md, "Run state replay"): the dev mod
# mods\brotato-together\dev\einfluffles-RunStateReplay, as tools/run-state-replay.sh runs it in the
# container, run by BrotatoLocal.exe (the installed game's engine build, see tools\play-local.ps1)
# with --no-window on the run_*.json in -Data.
#
# Uses what tools\play-local.ps1 made (run it once first): %LOCALAPPDATA%\brotato-modtools\play\
# engine\BrotatoLocal.exe and play\game (reference/ as the local build: both DLCs owned). The game
# folder of this runner, %LOCALAPPDATA%\brotato-modtools\run-state-replay\game, holds junctions to
# play\game's folders, copies of its files and an empty mods-unpacked\ of its own. Junctions are
# only ever created, never deleted by this script. Every mod goes as a zip to
# run-state-replay\zips (the game's --mods-path, filled fresh on every run): brotato:together and
# the dev mod zipped here, each -m a mod folder (zipped here) or a mod zip (copied; a Workshop
# zip carries the .import files a mod's textures need in this engine build). The game's user
# folder is run-state-replay\appdata (APPDATA), never the real one. -Data is read in place and
# never copied.
#
# Usage: tools\run-state-replay.ps1 -Data <dir> [-Out <dir>] [-Repeat 3] [-Sequences saves,shop]
#            [-Label game-engine] [-Survey] [-m <mod folder or zip>,...]
#   -Survey  REPLAY_SURVEY=1: what JSON would change and bin_keys keeps, per path (in the report)
param(
    [Parameter(Mandatory = $true)][string]$Data,
    [string]$Out = "",
    [int]$Repeat = 3,
    [string]$Sequences = "",
    [string]$Label = "game-engine",
    [switch]$Survey,
    [Alias("m")][string[]]$Mods = @()
)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $PSScriptRoot
$Play = Join-Path $env:LOCALAPPDATA "brotato-modtools\play"
$Engine = Join-Path $Play "engine\BrotatoLocal.exe"
$GameCopy = Join-Path $Play "game"
if (-not (Test-Path $Engine) -or -not (Test-Path (Join-Path $GameCopy "project.godot"))) {
    throw "run tools\play-local.ps1 once first: it makes $Engine and $GameCopy"
}
$Data = (Resolve-Path $Data).Path
$Base = Join-Path $env:LOCALAPPDATA "brotato-modtools\run-state-replay"
$Game = Join-Path $Base "game"
if ($Out -eq "") { $Out = Join-Path $Base "out" }
New-Item -ItemType Directory -Force $Game, $Out | Out-Null
$Out = (Resolve-Path $Out).Path

foreach ($entry in Get-ChildItem -Force $GameCopy) {
    $target = Join-Path $Game $entry.Name
    if ($entry.Name -eq "mods-unpacked") { continue }
    if ($entry.PSIsContainer) {
        if (-not (Test-Path $target)) { New-Item -ItemType Junction -Path $target -Target $entry.FullName | Out-Null }
    } else {
        Copy-Item -LiteralPath $entry.FullName -Destination $target -Force
    }
}
# A zip of one mod folder as tools/package.sh lays it out (tools\play-local.ps1's New-ModZip).
function New-ModZip([string]$Folder, [string]$Zip) {
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $id = Split-Path -Leaf $Folder
    $base = (Resolve-Path $Folder).Path.TrimEnd('\')
    $archive = [IO.Compression.ZipFile]::Open($Zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in Get-ChildItem -Recurse -File $base) {
            $relative = $file.FullName.Substring($base.Length + 1).Replace('\', '/')
            if ($relative -match '(^|/)\.' -or $relative.EndsWith(".import")) { continue }
            [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $archive, $file.FullName, "mods-unpacked/$id/$relative")
        }
    } finally {
        $archive.Dispose()
    }
}

$modsDir = Join-Path $Game "mods-unpacked"
New-Item -ItemType Directory -Force $modsDir | Out-Null
if ((Get-Item $modsDir).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$modsDir is a link" }
if (Get-ChildItem -Force $modsDir) { throw "$modsDir is not empty (mods go as zips)" }
$zips = Join-Path $Base "zips"
if (Test-Path $zips) { Remove-Item -Recurse -Force $zips }
New-Item -ItemType Directory $zips | Out-Null
$folders = @(
    (Join-Path $Root "mods\brotato-together\src\einfluffles-BrotatoTogether"),
    (Join-Path $Root "mods\brotato-together\dev\einfluffles-RunStateReplay")
)
foreach ($mod in $Mods) {
    $path = (Resolve-Path $mod).Path
    if ((Test-Path -PathType Container $path) -and (Test-Path (Join-Path $path "manifest.json"))) {
        $folders += $path
    } elseif ((Test-Path -PathType Leaf $path) -and $path.EndsWith(".zip")) {
        Copy-Item -LiteralPath $path -Destination (Join-Path $zips (Split-Path -Leaf $path))
    } else {
        throw "-m ${mod}: neither a mod folder (with a manifest.json) nor a zip"
    }
}
foreach ($folder in $folders) {
    if (-not (Test-Path (Join-Path $folder "manifest.json"))) { throw "no mod in $folder" }
    New-ModZip $folder (Join-Path $zips "$(Split-Path -Leaf $folder).zip")
}

$appdata = Join-Path $Base "appdata"
New-Item -ItemType Directory -Force $appdata | Out-Null
$realUserDir = [IO.Path]::GetFullPath((Join-Path $env:APPDATA "Brotato")).TrimEnd('\')
$userDir = [IO.Path]::GetFullPath((Join-Path $appdata "Brotato")).TrimEnd('\')
if ($userDir -ieq $realUserDir) { throw "refused: the user folder would be the game's own ($realUserDir)" }
$logs = Join-Path $userDir "logs"  # the game turns mods off after a last log with a mod error
if (Test-Path $logs) { Remove-Item -Recurse -Force $logs }

$stdout = Join-Path $Out "godot-$Label.log"
$stderr = Join-Path $Out "godot-$Label.err.log"
$environment = [ordered]@{
    APPDATA = $appdata
    REPLAY_DATA = $Data
    REPLAY_OUT = $Out
    REPLAY_REPEAT = "$Repeat"
    REPLAY_SEQUENCES = $Sequences
    REPLAY_LABEL = $Label
    REPLAY_SURVEY = $(if ($Survey) { "1" } else { "" })
}
$saved = @{}
foreach ($key in $environment.Keys) {
    $saved[$key] = [Environment]::GetEnvironmentVariable($key)
    [Environment]::SetEnvironmentVariable($key, $environment[$key])
}
try {
    $process = Start-Process -FilePath $Engine -ArgumentList @("--path", "`"$Game`"", "--no-window", "--mods-path=`"$zips`"") `
        -WorkingDirectory $Base -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key]) }
}
if (-not $process.WaitForExit(3600 * 1000)) {
    Stop-Process -Id $process.Id -Force
    throw "timed out (log: $stdout)"
}
$errors = Select-String -Path $stdout -Pattern "SCRIPT ERROR" -Context 0, 1 | ForEach-Object { $_.Context.PostContext } |
    Where-Object { $_ -notmatch "SteamPlatform\." } |
    Group-Object | Sort-Object Count -Descending | Select-Object -First 20
if ($errors) {
    Write-Output "Script errors (count, place):"
    $errors | ForEach-Object { Write-Output ("{0,6} {1}" -f $_.Count, $_.Name.Trim()) }
}
Select-String -Path $stdout -Pattern "^REPLAY: " | ForEach-Object { Write-Output $_.Line }
if (-not (Select-String -Path $stdout -Pattern "^REPLAY: DONE" -Quiet)) {
    Get-Content $stdout -Tail 30
    throw "FAILED (log: $stdout)"
}
Write-Output "report: $(Join-Path $Out "report-$Label.md") (log: $stdout)"
