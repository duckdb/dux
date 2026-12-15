# Proves, on a Windows desktop, that dux for Windows does what it is for: it starts the app (a folder as
# scripts\build-windows.ps1 app makes it, or an installed copy), works its window through UI Automation
# (drive.ps1, with the steps in steps\) and takes pictures of the window. Every step that waits for something
# fails when it does not come, so the script's exit status says whether everything worked.
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows-ui\prove.ps1 [-App <folder of DUX.exe>] [-Shots <folder>] [-Ask] [-Only <numbers>]
#
#   -App     default: build\windows\DUX of this checkout
#   -Shots   where the pictures go. Default: build\windows\shots
#   -Ask     also asks a question (steps\5-ask.txt). It needs a model on this computer (the app's Ask mode offers
#            the download) and takes minutes on a computer without a graphics card
#   -Only    only these scenes, by the numbers their files begin with: -Only 7,9
#
# It has to run in a desktop session (not over ssh, not as a service): the window must be on a screen.
# It makes its own small data files in a temporary folder (or in the folder DUX_PROOF_DATA names) and removes
# them; it switches the system's setting for dark and light apps back and forth and leaves it at light.
param([string]$App = '', [string]$Shots = '', [switch]$Ask, [string[]]$Only = @())
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
$here = $PSScriptRoot
$root = Split-Path -Parent (Split-Path -Parent $here)
if (-not $App) { $App = Join-Path $root 'build\windows\DUX' }
if (-not $Shots) { $Shots = Join-Path $root 'build\windows\shots' }
$program = Join-Path $App 'DUX.exe'
$client = Join-Path $App 'duckdb.exe'
foreach ($file in @($program, $client)) { if (-not (Test-Path -LiteralPath $file)) { Write-Output "prove: $file is not there"; exit 2 } }
New-Item -ItemType Directory -Force -Path $Shots | Out-Null

# The data: six towns as CSV and as Parquet, and a database with them and five thousand orders.
# (DUX_PROOF_DATA names another folder for them: the pictures show its name in the editor.)
$data = if ($env:DUX_PROOF_DATA) { $env:DUX_PROOF_DATA } else { Join-Path ([IO.Path]::GetTempPath()) "dux-proof-$PID" }
New-Item -ItemType Directory -Force -Path $data | Out-Null
$slashed = $data.Replace('\', '/')
$utf8 = New-Object System.Text.UTF8Encoding $false
# (Letters outside ASCII are written by their numbers: Windows PowerShell reads a script without a mark as ANSI.)
[IO.File]::WriteAllText((Join-Path $data 'cities.csv'), "city,country,population,founded`nAmsterdam,Netherlands,921402,1275`nUtrecht,Netherlands,361924,1122`nK$([char]0xF6)ln,Germany,1084831,38`nM$([char]0xFC)nchen,Germany,1512491,1158`nLyon,France,522969,-43`nZ$([char]0xFC)rich,Switzerland,443037,15`n", $utf8)
[IO.File]::WriteAllText((Join-Path $data 'make.sql'), @"
COPY (FROM '$slashed/cities.csv') TO '$slashed/cities.parquet';
CREATE TABLE cities AS FROM '$slashed/cities.csv';
CREATE TABLE orders AS SELECT i AS id, ['Amsterdam', 'Utrecht', 'K$([char]0xF6)ln', 'M$([char]0xFC)nchen', 'Lyon', 'Z$([char]0xFC)rich'][1 + (i * i) % 6] AS city, round(10 + ((i * 7919) % 9000) / 100.0, 2) AS amount, DATE '2026-01-01' + (i % 300)::INT AS day FROM range(5000) t(i);
"@, $utf8)
& $client (Join-Path $data 'shop.duckdb') -f (Join-Path $data 'make.sql') | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Output 'prove: the data could not be made'; exit 2 }
# A script of 5,000 lines, for the editor: a table, and 4,999 queries on it.
$long = New-Object System.Text.StringBuilder
[void]$long.Append("CREATE TABLE numbers AS SELECT range AS n FROM range(100);`n")
for ($i = 1; $i -lt 5000; $i++) { [void]$long.Append("SELECT n, n * $i AS product, 'line $i' AS label FROM numbers WHERE n > $($i % 90); -- query $i`n") }
[IO.File]::WriteAllText((Join-Path $data 'long.sql'), $long.ToString(), $utf8)
# (The editor writes how long each keystroke took into this file: the text's length, its lines, the milliseconds
# of painting, and the milliseconds from the keystroke to the end of painting.)
$timing = Join-Path $data 'timing.txt'
$env:DUX_EDITOR_TIMING = $timing

# The settings of every scene are kept under a name of their own (DUX_SETTINGS), not among the person's, and a
# scene begins with the settings as they come, unless it says that it looks at what the scene before it left
# (`kept`). So a scene does not depend on which scenes ran before it, or on what the person has set.
$apart = "org.duckdb.dux.proof"
$scenes = @(
  @{ steps = '1-sql.txt'; arguments = @() },
  @{ steps = '2-open-parquet.txt'; arguments = @((Join-Path $data 'cities.parquet')) },
  @{ steps = '3-open-database.txt'; arguments = @((Join-Path $data 'shop.duckdb')) },
  @{ steps = '4-terminal.txt'; arguments = @() },
  @{ steps = '6-real-input.txt'; arguments = @() },
  @{ steps = '7-editor.txt'; arguments = @() },
  @{ steps = '8-layout.txt'; arguments = @() },
  @{ steps = '9-long-script.txt'; arguments = @((Join-Path $data 'long.sql')) }
)
# Ask with answers played from a file (ask-script.json) in place of a model, and the sidebar. The window's own
# state (the sidebar's width, whether it is shown) is kept in the temporary folder for these, not in the person's.
$script = Join-Path $here 'ask-script.json'
$state = Join-Path $data 'state'
$bare = Join-Path $data 'bare'
New-Item -ItemType Directory -Force -Path $bare | Out-Null
$played = @{ DUX_ASK_SCRIPT = $script; DUX_WINDOW_STATE = $state }
$scenes += @(
  @{ steps = '10-ask-start.txt'; arguments = @(); environment = $played },
  @{ steps = '11-ask-conversation.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = $played },
  @{ steps = '12-ask-queue.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = $played },
  @{ steps = '13-sidebar.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = $played },
  @{ steps = '14-sidebar-remembered.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = $played },
  # (A folder for the app's own files with nothing in it: no model has been downloaded there.)
  @{ steps = '15-ask-models.txt'; arguments = @(); environment = @{ LOCALAPPDATA = $bare; DUX_WINDOW_STATE = $state } }
)
# What stands beside the editor's text: suggestions, signatures, the live preview, the cursor's ways.
$scenes += @(
  @{ steps = '16-completion.txt'; arguments = @() },
  @{ steps = '17-signature-hover.txt'; arguments = @() },
  @{ steps = '18-live-preview.txt'; arguments = @() },
  @{ steps = '19-navigation.txt'; arguments = @() }
)
# What is around the modes: Settings, the menu and its keys, the help, About, and the list of models. The models
# are a list of the scenes' own (DUX_MODEL_CATALOGUE): small files that model-server.ps1 serves on this computer,
# one slowly, one that breaks off, one that is not what the list says.
$around = @{ DUX_WINDOW_STATE = $state; LOCALAPPDATA = $bare }
$served = Join-Path $data 'served'
$fresh = Join-Path $data 'fresh'
New-Item -ItemType Directory -Force -Path $served, $fresh | Out-Null
$port = 8123
function ModelFile([string]$name, [int]$bytes) {
  # (As a model file begins: the four letters and the version; the rest is of no meaning.)
  $content = New-Object byte[] $bytes
  (New-Object System.Random 7).NextBytes($content)
  [Array]::Copy([byte[]](0x47, 0x47, 0x55, 0x46, 3, 0, 0, 0), $content, 8)
  [IO.File]::WriteAllBytes((Join-Path $served $name), $content)
  (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $served $name)).Hash.ToLower()
}
$models = @(
  @{ id = 'slow'; name = 'Slow Model 9B'; file = 'slow-model.gguf'; bytes = 6291456; sha256 = (ModelFile 'slow-model.gguf' 6291456); tier = 16; summary = 'Arrives slowly: its download can be watched, paused and cancelled.' },
  @{ id = 'quick'; name = 'Quick Model 4B'; file = 'quick-model.gguf'; bytes = 1048576; sha256 = (ModelFile 'quick-model.gguf' 1048576); tier = 8; summary = 'Arrives at once.' },
  @{ id = 'breaks'; name = 'Breaking Model 12B'; file = 'breaks-model.gguf'; bytes = 2097152; sha256 = (ModelFile 'breaks-model.gguf' 2097152); tier = 24; summary = 'Its download breaks off half way.' },
  @{ id = 'damaged'; name = 'Damaged Model 2B'; file = 'damaged-model.gguf'; bytes = 524288; sha256 = ('0' * 64); tier = 8; summary = 'Its file is not what the list says.' }
)
[void](ModelFile 'damaged-model.gguf' 524288)
foreach ($model in $models) { $model.publisher = 'Proof'; $model.licence = 'Apache 2.0'; $model.source = 'this computer'; if (-not $model.memoryBytes) { $model.memoryBytes = 2147483648 } }
$catalogue = Join-Path $data 'models.json'
[IO.File]::WriteAllText($catalogue, (@{ address = "http://127.0.0.1:$port/"; memoryGB = 16; models = $models } | ConvertTo-Json -Depth 4), $utf8)
# (A file to import that is a model file by its beginning, and one that is not.)
Copy-Item -LiteralPath (Join-Path $served 'quick-model.gguf') -Destination (Join-Path $data 'my-own-model.gguf')
[IO.File]::WriteAllText((Join-Path $data 'not-a-model.gguf'), 'This is not a model.', $utf8)
$downloads = @{ DUX_WINDOW_STATE = $state; LOCALAPPDATA = $fresh; DUX_MODEL_CATALOGUE = $catalogue }
$scenes += @(
  @{ steps = '20-settings.txt'; arguments = @(); environment = $around },
  @{ steps = '21-settings-kept.txt'; kept = $true; arguments = @(); environment = $around },
  @{ steps = '22-menu.txt'; arguments = @(); environment = $around },
  @{ steps = '23-help.txt'; arguments = @(); environment = $around },
  @{ steps = '24-about.txt'; arguments = @(); environment = $around },
  @{ steps = '25-models.txt'; arguments = @(); environment = $downloads; server = $true },
  @{ steps = '26-models-kept.txt'; kept = $true; arguments = @(); environment = $downloads; server = $true },
  @{ steps = '27-around-layout.txt'; arguments = @(); environment = $around },
  # (A table's name dragged out of the sidebar into the editor; with a window state of its own: the sidebar is shown.)
  @{ steps = '28-sidebar-drag.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = @{ DUX_WINDOW_STATE = (Join-Path $data 'state-drag') } },
  # (A copy that was not installed does not look for updates, and says so.)
  @{ steps = '29-updates-off.txt'; arguments = @() }
)
# The result grid: nested values and geometries folded out in place, the selection and what is copied, sorting,
# the widths of columns, a value shown whole, a result of a hundred thousand rows, and the earlier results of a tab.
$scenes += @(
  @{ steps = '30-grid-nested.txt'; arguments = @(); environment = $around },
  @{ steps = '31-grid-select-copy.txt'; arguments = @(); environment = $around },
  @{ steps = '32-grid-large.txt'; arguments = @(); environment = $around + @{ DUX_GRID_TIMING = (Join-Path $Shots 'grid-timing.txt') } },
  @{ steps = '35-results-kept.txt'; arguments = @(); environment = $around },
  @{ steps = '36-grid-geometry.txt'; arguments = @(); environment = $around }
)
# The Execution side of a result: the operators of the statement as boxes in a tree, where the time went, the
# size of the tree, the copy as text, and what stands there without a trace.
$scenes += @(
  @{ steps = '34-execution.txt'; arguments = @(); environment = $around },
  # The Column Explorer beside the editor's result.
  @{ steps = '33-column-explorer.txt'; arguments = @(); environment = $around }
)
# (Typed faster than anybody types: every character is in the text. The status line. A window with nothing in it.)
$scenes += @(
  @{ steps = '37-typed-fast.txt'; arguments = @() },
  @{ steps = '38-status-line.txt'; arguments = @() },
  @{ steps = '39-first-table.txt'; arguments = @(); environment = @{ DUX_WINDOW_STATE = (Join-Path $data 'state-first') } }
)
if ($Ask) { $scenes += @{ steps = '5-ask.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = @{ DUX_WINDOW_STATE = $state }; crash = $true } }
# (Started with -File, PowerShell gives "7,9" as one word.)
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if ($Only.Count -gt 0) { $scenes = @($scenes | Where-Object { $Only -contains ($_.steps -split '-')[0] }) }
if ($scenes.Count -eq 0) { Write-Output 'prove: there is no such scene'; exit 2 }

$failed = @()
foreach ($scene in $scenes) {
  Write-Output "== $($scene.steps)"
  $steps = Join-Path $data $scene.steps
  [IO.File]::WriteAllText($steps, ([IO.File]::ReadAllText((Join-Path $here "steps\$($scene.steps)"), $utf8)).Replace('{data}', $slashed), $utf8)
  # (What a scene sets in the environment is the app's alone: it is taken back after the start.)
  $set = @{ DUX_SETTINGS = $apart }
  if ($scene.environment) { foreach ($name in $scene.environment.Keys) { $set[$name] = $scene.environment[$name] } }
  # (The settings as they come: what the scene before left set is taken away. Foundation keeps a suite of
  # preferences as a file of its name among the account's local application data.)
  if (-not $scene.kept) { Remove-Item -Force -LiteralPath (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "$apart.plist") -ErrorAction SilentlyContinue }
  foreach ($name in $set.Keys) { [Environment]::SetEnvironmentVariable($name, $set[$name], 'Process') }
  $server = $null
  if ($scene.server) {
    $server = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $here 'model-server.ps1') + '"'), '-Folder', ('"' + $served + '"'), '-Port', "$port", '-Log', ('"' + (Join-Path $Shots 'model-server.log') + '"')) -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 2
  }
  $started = if ($scene.arguments.Count -gt 0) { Start-Process -FilePath $program -ArgumentList ($scene.arguments | ForEach-Object { '"' + $_ + '"' }) -PassThru } else { Start-Process -FilePath $program -PassThru }
  foreach ($name in $set.Keys) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
  Start-Sleep -Seconds 4
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'drive.ps1') $steps $Shots
  if ($LASTEXITCODE -ne 0) {
    $failed += $scene.steps
    # (The picture of where it failed, under the scene's name: the next scene that fails would write over it.)
    $picture = Join-Path $Shots 'failed.png'
    if (Test-Path -LiteralPath $picture) { Move-Item -Force -LiteralPath $picture -Destination (Join-Path $Shots ("failed-" + ($scene.steps -replace '\.txt$', '') + ".png")) }
  }
  # The model's helper is the app's child and goes with it, however the app goes. The scene with the model ends
  # the app outright, as a crash would: what then ends the helper is the system (a job the helper is in).
  $helpers = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($started.Id) AND Name='llama-server.exe'" | ForEach-Object { $_.ProcessId })
  if ($scene.crash -and -not $started.HasExited) {
    if ($helpers.Count -eq 0) { $failed += "$($scene.steps): no helper of the model was running at its end" }
    Stop-Process -Id $started.Id -Force -ErrorAction SilentlyContinue
    [void]$started.WaitForExit(5000)
  }
  # The window is closed the way a person closes it; a copy that does not go within a while is ended.
  if (-not $started.HasExited) {
    $started.CloseMainWindow() | Out-Null
    if (-not $started.WaitForExit(3000)) {
      # (A window whose terminal still runs DuckDB asks before it closes: the question is answered with Close.)
      try {
        $asked = [System.Windows.Automation.AutomationElement]::FromHandle($started.MainWindowHandle).FindFirst([System.Windows.Automation.TreeScope]::Descendants,
          (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'PrimaryButton')))
        if ($asked) { $asked.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
      } catch { }
      if (-not $started.WaitForExit(8000)) { Stop-Process -Id $started.Id -Force -ErrorAction SilentlyContinue }
    }
  }
  if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
  $until = (Get-Date).AddSeconds(8)
  while (@($helpers | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue }).Count -gt 0 -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 200 }
  $left = @($helpers | Where-Object { Get-Process -Id $_ -ErrorAction SilentlyContinue })
  if ($left.Count -gt 0) {
    $failed += "$($scene.steps): the model's helper was left behind when the app had gone"
    foreach ($id in $left) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
  } elseif ($helpers.Count -gt 0) { Write-Output "ok: the model's helper went with the app$(if ($scene.crash) { ', which was ended outright' })" }
  Start-Sleep -Seconds 1
}
# Typing in the long script: half of the keystrokes were on screen within this many milliseconds, and the slowest.
$long = @($scenes | Where-Object { $_.steps -like '9-*' }).Count -gt 0
if ($long -and (Test-Path -LiteralPath $timing)) {
  $took = @(Get-Content -LiteralPath $timing | ForEach-Object { $f = $_ -split "`t"; if ([int]$f[1] -ge 5000) { [double]::Parse($f[3], [Globalization.CultureInfo]::InvariantCulture) } } | Sort-Object)
  if ($took.Count -gt 0) {
    $median = $took[[int]($took.Count / 2)]
    Write-Output ("prove: typing in 5,000 lines: {0} keystrokes, median {1:N1} ms, slowest {2:N1} ms" -f $took.Count, $median, $took[-1])
    if ($median -gt 50) { $failed += 'typing in a long script is slow' }
  } else { $failed += 'no keystroke in the long script was timed' }
} elseif ($long) { $failed += 'no keystroke in the long script was timed' }
Remove-Item -Recurse -Force -LiteralPath $data -ErrorAction SilentlyContinue
if ($failed.Count -gt 0) { Write-Output "prove: FAILED: $($failed -join ', ')"; exit 1 }
Write-Output "prove: everything worked; the pictures are in $Shots"
