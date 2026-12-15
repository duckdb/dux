# Proves, on a Windows desktop, that an installed DUX updates itself: it installs an older build for this
# account, serves a newer build's installer and its signed feed from this computer, and works the window with
# real clicks (drive.ps1, the steps in update-steps\): the update is found, its notes are shown, it is fetched,
# checked, installed, and the app comes back as the new build. Then it shows what is refused: an installer of
# which one byte was changed, and a feed signed with another key. At the end DUX is removed again.
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows-ui\prove-update.ps1 -Old <older installer.msi> -Served <folder> [-Shots <folder>] [-Port 8765] [-Only 13]
#
#   -Old      the installer of the older build. It must have been built to ask this computer for its feed
#             (DUX_UPDATE_FEED=http://127.0.0.1:<port>/dux-update-windows.json) with a key made for the test
#             (DUX_UPDATE_KEY; `dotnet run --project Windows\UpdateFeed -- new-key <file>` makes a pair)
#   -Only     which of the three parts to run ("13": the first and the third). Default: all
#   -Served   a folder with the newer build's installer and dux-update-windows.json, written by
#             `scripts\build-windows.ps1 feed` with DUX_UPDATE_SIGNING_KEY (that test key) and
#             DUX_UPDATE_DOWNLOAD_BASE=http://127.0.0.1:<port>/
#
# It needs .NET's SDK (dotnet on the PATH, or DOTNET names it) for the feed tool, which serves the folder. It
# has to run in a desktop session. Nothing here uses the release's key, and no build that is released asks this
# computer for its feed.
param([Parameter(Mandatory = $true)][string]$Old, [Parameter(Mandatory = $true)][string]$Served, [string]$Shots = '', [int]$Port = 8765, [string]$Only = '123')
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$root = Split-Path -Parent (Split-Path -Parent $here)
if (-not $Shots) { $Shots = Join-Path $root 'build\windows\shots' }
New-Item -ItemType Directory -Force -Path $Shots | Out-Null
$dotnet = if ($env:DOTNET) { $env:DOTNET } else { 'dotnet.exe' }
$utf8 = New-Object System.Text.UTF8Encoding $false
$feedFile = Join-Path $Served 'dux-update-windows.json'
$feed = (Get-Content -Raw -Encoding UTF8 -LiteralPath $feedFile | ConvertFrom-Json).payload | ConvertFrom-Json
$new = $feed.build
$msi = Join-Path $Served $feed.installers.x64.file
$installed = Join-Path $env:LOCALAPPDATA 'Programs\DUX\DUX.exe'
$state = Join-Path $env:LOCALAPPDATA 'DuckDB\updates.json'
$work = Join-Path ([IO.Path]::GetTempPath()) "dux-update-proof-$PID"
New-Item -ItemType Directory -Force -Path $work | Out-Null

function Installer([string]$Arguments) {
  $done = Start-Process -FilePath (Join-Path $env:SystemRoot 'System32\msiexec.exe') -ArgumentList $Arguments -Wait -PassThru
  if ($done.ExitCode -ne 0) { throw "msiexec $Arguments ended with $($done.ExitCode)" }
}
# The version of the installed copy with the number of its build, as the app itself reads it.
function Installed-Version { [Reflection.AssemblyName]::GetAssemblyName((Join-Path (Split-Path -Parent $installed) 'DUX.dll')).Version.ToString() }
function Remove-Dux {
  Get-Process -Name DUX -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $installed } | ForEach-Object { $_.CloseMainWindow() | Out-Null; if (-not $_.WaitForExit(8000)) { Stop-Process -Id $_.Id -Force } }
  # (Every DUX that is installed, by what all its installers have in common: Windows\Installer\DUX.wxs, UpgradeCode.)
  foreach ($code in @((New-Object -ComObject WindowsInstaller.Installer).RelatedProducts('{A42CD6B0-7C11-46B9-B720-607A522ADF44}'))) { Installer "/x $code /qn" }
}
function Install-Old {
  Remove-Dux
  Remove-Item -Force -LiteralPath $state -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force -LiteralPath (Join-Path $env:LOCALAPPDATA 'DuckDB\Updates') -ErrorAction SilentlyContinue
  Installer "/i `"$Old`" /qn LAUNCHAPP=0"
  Installed-Version
}
function Scene([string]$Name, [string]$OldBuild) {
  # (What is said here goes to the console, not into the function's answer.)
  Write-Host "== $Name"
  $steps = Join-Path $work $Name
  [IO.File]::WriteAllText($steps, ([IO.File]::ReadAllText((Join-Path $here "update-steps\$Name"), $utf8)).Replace('{old}', $OldBuild).Replace('{new}', "$new"), $utf8)
  Start-Process -FilePath $installed | Out-Null
  Start-Sleep -Seconds 4
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'drive.ps1') $steps $Shots | ForEach-Object { Write-Host $_ }
  $ok = $LASTEXITCODE -eq 0
  if (-not $ok -and (Test-Path -LiteralPath (Join-Path $Shots 'failed.png'))) { Move-Item -Force -LiteralPath (Join-Path $Shots 'failed.png') -Destination (Join-Path $Shots "failed-$Name.png") }
  Get-Process -Name DUX -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $installed } | ForEach-Object { $_.CloseMainWindow() | Out-Null; if (-not $_.WaitForExit(8000)) { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue } }
  Start-Sleep -Seconds 1
  $ok
}

$failed = @()
$server = Start-Process -FilePath $dotnet -ArgumentList @('run', '--project', "`"$(Join-Path $root 'Windows\UpdateFeed')`"", '-c', 'Release', '--', 'serve', "`"$Served`"", "$Port") -PassThru -WindowStyle Hidden -RedirectStandardOutput (Join-Path $work 'server.txt')
$keptInstaller = Join-Path $work 'installer.kept'
$keptFeed = Join-Path $work 'feed.kept'
Copy-Item -LiteralPath $msi -Destination $keptInstaller
Copy-Item -LiteralPath $feedFile -Destination $keptFeed
try {
  $was = Install-Old
  $oldBuild = $was.Split('.')[3]
  Write-Output "installed: DUX $was; on the server: build $new"

  # ---- 1. found, shown, fetched, installed, opened again
  if ($Only.Contains('1')) {
    if (-not (Scene '1-update.txt' $oldBuild)) { $failed += '1-update.txt' }
    $now = Installed-Version
    Write-Output "installed now: DUX $now"
    if ($now -ne $feed.version) { $failed += "after the update the installed version is $now, not $($feed.version)" }
    $kept = Get-Content -Raw -LiteralPath $state | ConvertFrom-Json
    if ($kept.Skipped -ne $feed.version) { $failed += "the skipped version was not remembered ($($kept.Skipped))" }
    $was = Install-Old
  }

  # ---- 2. an installer that was changed is not installed
  if ($Only.Contains('2')) {
    $bytes = [IO.File]::ReadAllBytes($msi)
    $at = [int]($bytes.Length / 2)
    $bytes[$at] = $bytes[$at] -bxor 1
    [IO.File]::WriteAllBytes($msi, $bytes)
    if (-not (Scene '2-tampered.txt' $oldBuild)) { $failed += '2-tampered.txt' }
    Copy-Item -Force -LiteralPath $keptInstaller -Destination $msi
    $now = Installed-Version
    if ($now -ne $was) { $failed += "the changed installer was installed: $now" }
    if (Test-Path (Join-Path $env:LOCALAPPDATA 'DuckDB\Updates\*')) { $failed += 'something of the changed installer was kept' }
    Write-Output "installed still: DUX $now"
  }

  # ---- 3. a feed signed with another key is not read
  if ($Only.Contains('3')) {
    $otherKey = Join-Path $work 'other-key.pem'
    & $dotnet run --project (Join-Path $root 'Windows\UpdateFeed') -c Release -- new-key $otherKey | Out-Null
    $env:DUX_UPDATE_SIGNING_KEY = [IO.File]::ReadAllText($otherKey)
    $notes = Join-Path $work 'notes.txt'
    [IO.File]::WriteAllText($notes, $feed.notes, $utf8)
    $base = $feed.installers.x64.url.Substring(0, $feed.installers.x64.url.LastIndexOf('/') + 1)
    $otherPublic = (& $dotnet run --project (Join-Path $root 'Windows\UpdateFeed') -c Release -- public-key | Select-Object -Last 1).Trim()
    & $dotnet run --project (Join-Path $root 'Windows\UpdateFeed') -c Release -- write --version $feed.app_version --build $feed.build --tag $feed.tag --notes $notes --url-base $base --public-key $otherPublic --installer "x64=$msi" --out $feedFile
    $written = $LASTEXITCODE
    $env:DUX_UPDATE_SIGNING_KEY = ''
    if ($written -ne 0) { throw 'the feed with the other key could not be written' }
    if (-not (Scene '3-wrong-key.txt' $oldBuild)) { $failed += '3-wrong-key.txt' }
    $now = Installed-Version
    if ($now -ne $was) { $failed += "an update from a feed with another key was installed: $now" }
  }
} finally {
  Copy-Item -Force -LiteralPath $keptInstaller -Destination $msi
  Copy-Item -Force -LiteralPath $keptFeed -Destination $feedFile
  Remove-Dux
  Remove-Item -Force -LiteralPath $state -ErrorAction SilentlyContinue
  # (dotnet run starts the tool as a program of its own: both are ended.)
  Get-CimInstance Win32_Process -Filter "ParentProcessId = $($server.Id)" -ErrorAction SilentlyContinue | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
}
if ($failed.Count -gt 0) { Write-Output "prove-update: FAILED: $($failed -join '; ')"; exit 1 }
Write-Output "prove-update: an update was found, shown, fetched, checked and installed, and what was not the release was refused; the pictures are in $Shots"
