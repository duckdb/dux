# Proves, on a Windows desktop, that dux for Windows does what it is for: it starts the app (a folder as
# scripts\build-windows.ps1 app makes it, or an installed copy), works its window through UI Automation
# (drive.ps1, with the steps in steps\) and takes pictures of the window. Every step that waits for something
# fails when it does not come, so the script's exit status says whether everything worked.
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows-ui\prove.ps1 [-App <folder of DUX.exe>] [-Shots <folder>] [-Ask] [-Only <numbers>] [-Under <folder>]
#
#   -App     default: build\windows\DUX of this checkout
#   -Shots   where the pictures go. Default: build\windows\shots
#   -Ask     also asks a question (steps\5-ask.txt), and looks at where Settings says the model computes
#            (steps\53-model-where.txt). They need a model on this computer (the app's Ask mode offers the
#            download; 53 the smallest of the list) and take minutes on a computer without a graphics card
#   -Associations  also opens a database through what Windows has for it (steps\45-association.txt). It needs dux
#            installed from the installer, and -App naming the installed folder
#   -Only    only these scenes, by the numbers their files begin with: -Only 7,9
#   -Under   the folder in which the folder of data files is made (a window on a database file shows the file's
#            path, so it is in the pictures). Default: the temporary folder
#
# It has to run in a desktop session (not over ssh, not as a service): the window must be on a screen.
# It makes its own small data files in a temporary folder (or in the folder DUX_PROOF_DATA names) and removes
# them; it switches the system's setting for dark and light apps back and forth and leaves it at light.
param([string]$App = '', [string]$Shots = '', [switch]$Ask, [switch]$Associations, [string[]]$Only = @(), [string]$Under = '')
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
# (DUX_PROOF_DATA names another folder for them, -Under the folder it is made in: the pictures show its name.)
if (-not $Under) { $Under = [IO.Path]::GetTempPath() }
$data = if ($env:DUX_PROOF_DATA) { $env:DUX_PROOF_DATA } else { Join-Path $Under "dux-proof-$PID" }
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
# (Two that arrive in hundreds of small pieces, for the bar of a download: one whole, one that breaks off half way.)
$steady = @(
  @{ id = 'steady'; name = 'Steady Model 9B'; file = 'steady-model.gguf'; bytes = 3145728; sha256 = (ModelFile 'steady-model.gguf' 3145728); tier = 16; summary = 'Arrives a little at a time.' },
  @{ id = 'falters'; name = 'Faltering Model 4B'; file = 'falters-model.gguf'; bytes = 4194304; sha256 = (ModelFile 'falters-model.gguf' 4194304); tier = 8; summary = 'Arrives a little at a time, and breaks off half way.' }
)
foreach ($model in $steady) { $model.publisher = 'Proof'; $model.licence = 'Apache 2.0'; $model.source = 'this computer'; $model.memoryBytes = 2147483648 }
New-Item -ItemType Directory -Force -Path (Join-Path $data 'fresh-list'), (Join-Path $data 'fresh-ask') | Out-Null
$small = Join-Path $data 'models-steady.json'
[IO.File]::WriteAllText($small, (@{ address = "http://127.0.0.1:$port/"; memoryGB = 16; models = $steady } | ConvertTo-Json -Depth 4), $utf8)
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
# The result grid (30 to 36): nested values and geometries folded out in place, the selection and what is copied,
# sorting, the widths of columns, a value shown whole, a result of a hundred thousand rows, the Column Explorer
# beside the editor's result, the Execution side of a result (the operators of the statement as boxes in a tree,
# where the time went), the earlier results of a tab, and geometries with their maps.
$scenes += @(
  @{ steps = '30-grid-nested.txt'; arguments = @(); environment = $around },
  @{ steps = '31-grid-select-copy.txt'; arguments = @(); environment = $around },
  @{ steps = '32-grid-large.txt'; arguments = @(); environment = $around + @{ DUX_GRID_TIMING = (Join-Path $Shots 'grid-timing.txt') } },
  @{ steps = '33-column-explorer.txt'; arguments = @(); environment = $around },
  @{ steps = '34-execution.txt'; arguments = @(); environment = $around },
  @{ steps = '35-results-kept.txt'; arguments = @(); environment = $around },
  @{ steps = '36-grid-geometry.txt'; arguments = @(); environment = $around }
)
# (Typed faster than anybody types: every character is in the text. The status line. A window with nothing in it.)
$scenes += @(
  @{ steps = '37-typed-fast.txt'; arguments = @() },
  @{ steps = '38-status-line.txt'; arguments = @() },
  @{ steps = '39-first-table.txt'; arguments = @(); environment = @{ DUX_WINDOW_STATE = (Join-Path $data 'state-first') } }
)
# Files, windows and what is kept between launches (40 to 44): each with a folder of its own for what its windows
# keep, which the copies of the app that the scene starts share.
[IO.File]::WriteAllText((Join-Path $data 'query.sql'), "SELECT city, count(*) AS orders FROM orders GROUP BY ALL ORDER BY ALL;`n", $utf8)
$files = @{ DUX_WINDOW_STATE = $state; DUX_ASK_SCRIPT = $script }
$scenes += @(
  @{ steps = '40-kept-quit.txt'; arguments = @(); environment = $files },
  @{ steps = '41-kept-kill.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = $files },
  @{ steps = '42-open-outside.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = $files },
  @{ steps = '43-save-database.txt'; arguments = @(); environment = $files },
  @{ steps = '44-close-questions.txt'; arguments = @(); environment = $files }
)
# (The rows under an answer grow with what is folded out under them.)
$scenes += @{ steps = '46-ask-grid-grows.txt'; arguments = @(); environment = $played }
# (The window's icons follow the system's two settings for light and dark, and a change of them.)
$scenes += @{ steps = '47-icons.txt'; arguments = @() }
# (The bar of a download that arrives in many small pieces: in the list of Settings, and on the page of Ask.)
$scenes += @(
  @{ steps = '48-download-list.txt'; arguments = @(); environment = @{ DUX_WINDOW_STATE = $state; LOCALAPPDATA = (Join-Path $data 'fresh-list'); DUX_MODEL_CATALOGUE = $small }; server = $true },
  @{ steps = '49-download-ask.txt'; arguments = @(); environment = @{ DUX_WINDOW_STATE = $state; LOCALAPPDATA = (Join-Path $data 'fresh-ask'); DUX_MODEL_CATALOGUE = $small }; server = $true }
)
# (The load bars: the real readings first, then made-up states that the scene names in a file, for the pictures.)
$scenes += @{ steps = '50-load-bars.txt'; arguments = @(); environment = $played + @{ DUX_LOAD_SCENE = (Join-Path $data 'load-scene.txt') } }
# (A map in an answer: points with a name and a size, a GEOMETRY column, and rows with nothing to place.)
$scenes += @{ steps = '51-ask-map.txt'; arguments = @(); environment = $played }
# (The list of the window's conversations: the one in front is given a name and moved up and down.)
$scenes += @{ steps = '60-ask-conversations.txt'; arguments = @(); environment = $played }
# (The sources of an answer: each opens its passage of the documentation beside the program.)
$scenes += @{ steps = '61-ask-sources.txt'; arguments = @(); environment = $played }
# (The Column Explorer of an answer's result, opened at "Columns" under its rows.)
$scenes += @{ steps = '62-ask-columns.txt'; arguments = @(); environment = $played }
# (The question before the last window closes with tables in memory: each of its answers, and it is asked once.)
$scenes += @{ steps = '52-close-asks-once.txt'; arguments = @(); environment = $files }
# (The advice in the list of models, by what the model's helper found: nothing yet, no graphics card, a card that
# took a part of the smallest model, and one that takes the next larger model whole. The computers are the scenes'.)
$advised = @(
  @{ id = 'largest'; name = 'Largest Model 35B'; file = 'largest-model.gguf'; bytes = 22016023168; memoryBytes = 24000000000; tier = 48; summary = 'The largest model of the scene.' },
  @{ id = 'large'; name = 'Large Model 27B'; file = 'large-model.gguf'; bytes = 16740812704; memoryBytes = 20500000000; tier = 32; summary = 'A large model of the scene.' },
  @{ id = 'middle'; name = 'Middle Model 9B'; file = 'middle-model.gguf'; bytes = 5680522464; memoryBytes = 7500000000; tier = 16; summary = 'The model of the scene that a card with 12 GB takes whole.' },
  @{ id = 'small'; name = 'Small Model 4B'; file = 'small-model.gguf'; bytes = 2740937888; memoryBytes = 4800000000; tier = 8; summary = 'The smallest model of the scene.' }
)
foreach ($model in $advised) { $model.publisher = 'Proof'; $model.licence = 'Apache 2.0'; $model.source = 'this computer'; $model.sha256 = ('0' * 64) }
function Advice([string]$name, [hashtable]$computer) {
  $file = Join-Path $data "models-advice-$name.json"
  $folder = Join-Path $data "fresh-advice-$name"
  New-Item -ItemType Directory -Force -Path $folder | Out-Null
  [IO.File]::WriteAllText($file, ((@{ address = "http://127.0.0.1:$port/"; memoryGB = 64; cores = 8; models = $advised } + $computer) | ConvertTo-Json -Depth 4), $utf8)
  @{ DUX_WINDOW_STATE = $state; LOCALAPPDATA = $folder; DUX_MODEL_CATALOGUE = $file }
}
$scenes += @(
  @{ steps = '54-advice-unknown.txt'; arguments = @(); environment = (Advice 'unknown' @{ compute = 'unknown' }) },
  @{ steps = '55-advice-no-card.txt'; arguments = @(); environment = (Advice 'no-card' @{ found = @{ processor = 'AVX2'; why = 'no graphics card it can use was found' } }) },
  @{ steps = '56-advice-card-small.txt'; arguments = @(); environment = (Advice 'card-small' @{ found = @{ device = 'Proof Graphics Card'; offloaded = 25; layers = 33; processor = 'AVX2'; memory = 6146752512; model = 2740937888 } }) },
  @{ steps = '57-advice-card-middle.txt'; arguments = @(); environment = (Advice 'card-middle' @{ found = @{ device = 'Proof Graphics Card'; offloaded = 33; layers = 33; processor = 'AVX2'; memory = 12543066112; model = 2740937888 } }) }
)
# (Two commands of the menu: what is selected becomes what Find looks for; the terminal's screen is cleared.)
$scenes += @(
  @{ steps = '58-find-selection.txt'; arguments = @() },
  @{ steps = '59-terminal-clear.txt'; arguments = @() }
)
# (Go to Definition into the sidebar: a database with more tables than the sidebar has rows in sight; the table that is
# asked for stands below them.)
$wide = New-Object System.Text.StringBuilder
for ($i = 1; $i -le 60; $i++) { [void]$wide.Append(("CREATE TABLE log_{0:d2} AS SELECT range AS id, 'entry ' || range AS entry FROM range({1});`n" -f $i, ($i * 10))) }
[void]$wide.Append("CREATE TABLE ships (name VARCHAR, tonnage INTEGER, launched DATE);`nINSERT INTO ships VALUES ('Halve Maen', 80, DATE '1608-01-01'), ('Batavia', 650, DATE '1628-10-29');`nCREATE VIEW tall_ships AS SELECT * FROM ships WHERE tonnage > 500;`n")
[IO.File]::WriteAllText((Join-Path $data 'make-wide.sql'), $wide.ToString(), $utf8)
Remove-Item -Force -LiteralPath (Join-Path $data 'wide.duckdb') -ErrorAction SilentlyContinue
& $client (Join-Path $data 'wide.duckdb') -f (Join-Path $data 'make-wide.sql') | Out-Null
if ($LASTEXITCODE -ne 0) { Write-Output 'prove: the data could not be made'; exit 2 }
$scenes += @{ steps = '65-definition-sidebar.txt'; arguments = @((Join-Path $data 'wide.duckdb')); environment = @{ DUX_WINDOW_STATE = (Join-Path $data 'state-definition') } }
# (The live preview of one part of a statement, and the crumbs that say which.)
$scenes += @{ steps = '66-preview-part.txt'; arguments = @() }
# (The bar that asks before a remote file is previewed: the file is served on this computer, and the server's log
# of this scene says when it was first asked for.)
Copy-Item -LiteralPath (Join-Path $data 'cities.csv') -Destination (Join-Path $served 'towns.csv')
$scenes += @{ steps = '67-remote-consent.txt'; arguments = @(); server = $true; log = (Join-Path $data 'remote-server.log') }
# (The distribution of a column's values in a table's summary.)
# (A copy of the shop as it was made: scenes before this one change its tables.)
Copy-Item -Force -LiteralPath (Join-Path $data 'shop.duckdb') -Destination (Join-Path $data 'spread.duckdb')
$scenes += @{ steps = '68-summary-distribution.txt'; arguments = @((Join-Path $data 'spread.duckdb')); environment = @{ DUX_WINDOW_STATE = (Join-Path $data 'state-distribution') } }
# (How many files a view made for a dropped folder reads: its summary says so. The scene makes the views of Ask's
# own database, `files` in memory, with the statements Ask uses.)
New-Item -ItemType Directory -Force -Path (Join-Path $data 'sales') | Out-Null
foreach ($month in 1..4) {
  [IO.File]::WriteAllText((Join-Path $data "sales\sales_2023-0$month.csv"), "sale_id,day,city,amount`n$month-1,2023-0$month-01,Amsterdam,10`n$month-2,2023-0$month-02,Utrecht,20`n", $utf8)
}
$scenes += @{ steps = '69-summary-files.txt'; arguments = @(); environment = @{ DUX_WINDOW_STATE = (Join-Path $data 'state-summary-files') } }
if ($Associations) { $scenes += @{ steps = '45-association.txt'; arguments = @(); environment = $files } }
if ($Ask) {
  $scenes += @{ steps = '5-ask.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = @{ DUX_WINDOW_STATE = $state }; crash = $true }
  # (Where the model computes, in the list of Settings: what is expected before it is loaded, and what its helper says after.)
  $scenes += @{ steps = '53-model-where.txt'; arguments = @((Join-Path $data 'shop.duckdb')); environment = @{ DUX_WINDOW_STATE = $state } }
}
# (Started with -File, PowerShell gives "7,9" as one word.)
$Only = @($Only | ForEach-Object { $_ -split ',' } | Where-Object { $_ })
if ($Only.Count -gt 0) { $scenes = @($scenes | Where-Object { $Only -contains ($_.steps -split '-')[0] }) }
if ($scenes.Count -eq 0) { Write-Output 'prove: there is no such scene'; exit 2 }

$failed = @()
foreach ($scene in $scenes) {
  Write-Output "== $($scene.steps)"
  $steps = Join-Path $data $scene.steps
  [IO.File]::WriteAllText($steps, ([IO.File]::ReadAllText((Join-Path $here "steps\$($scene.steps)"), $utf8)).Replace('{data}', $slashed).Replace('{back}', $data).Replace('{app}', $App), $utf8)
  # (What a scene sets in the environment is the app's alone: it is taken back after the start.)
  # (No browser from a scene: a key that lands on a link of the Help menu would leave its window on the desktop.)
  $set = @{ DUX_SETTINGS = $apart; DUX_NO_BROWSER = '1' }
  if ($scene.environment) { foreach ($name in $scene.environment.Keys) { $set[$name] = $scene.environment[$name] } }
  # (What a window keeps between launches is kept in a folder of the scene's own, not in the person's: a scene
  # begins without the windows and tabs of the scene before it, unless it says which scene's it goes on with.)
  $session = if ($scene.session) { $scene.session } else { $scene.steps -replace '\.txt$', '' }
  if (-not $set.ContainsKey('DUX_SESSION')) { $set['DUX_SESSION'] = Join-Path $data "kept\$session" }
  # (The settings as they come: what the scene before left set is taken away. Foundation keeps a suite of
  # preferences as a file of its name among the account's local application data.)
  if (-not $scene.kept) { Remove-Item -Force -LiteralPath (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "$apart.plist") -ErrorAction SilentlyContinue }
  foreach ($name in $set.Keys) { [Environment]::SetEnvironmentVariable($name, $set[$name], 'Process') }
  $server = $null
  if ($scene.server) {
    # (A scene that looks at what was asked of the server has a log of its own, begun anew.)
    $log = if ($scene.log) { $scene.log } else { Join-Path $Shots 'model-server.log' }
    if ($scene.log) { Remove-Item -Force -LiteralPath $log -ErrorAction SilentlyContinue }
    $server = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + (Join-Path $here 'model-server.ps1') + '"'), '-Folder', ('"' + $served + '"'), '-Port', "$port", '-Log', ('"' + $log + '"')) -WindowStyle Hidden -PassThru
    Start-Sleep -Seconds 2
  }
  $started = if ($scene.arguments.Count -gt 0) { Start-Process -FilePath $program -ArgumentList ($scene.arguments | ForEach-Object { '"' + $_ + '"' }) -PassThru } else { Start-Process -FilePath $program -PassThru }
  foreach ($name in $set.Keys) { [Environment]::SetEnvironmentVariable($name, $null, 'Process') }
  Start-Sleep -Seconds 4
  $env:DUX_SCENE_ENVIRONMENT = ($set.Keys | ForEach-Object { "$_=$($set[$_])" }) -join '|'
  & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'drive.ps1') $steps $Shots
  $env:DUX_SCENE_ENVIRONMENT = $null
  if ($LASTEXITCODE -ne 0) {
    $failed += $scene.steps
    # (The picture of where it failed, under the scene's name: the next scene that fails would write over it.)
    $picture = Join-Path $Shots 'failed.png'
    if (Test-Path -LiteralPath $picture) { Move-Item -Force -LiteralPath $picture -Destination (Join-Path $Shots ("failed-" + ($scene.steps -replace '\.txt$', '') + ".png")) }
  }
  # (Copies of the app that the scene started itself and left: they are closed the same way, and ended if they stay.)
  foreach ($other in @(Get-Process -Name DUX -ErrorAction SilentlyContinue | Where-Object { $_.Id -ne $started.Id -and $_.Path -eq $program })) {
    $other.CloseMainWindow() | Out-Null
    if (-not $other.WaitForExit(5000)) { Stop-Process -Id $other.Id -Force -ErrorAction SilentlyContinue }
  }
  # The model's helper is the app's child and goes with it, however the app goes. The scene with the model ends
  # the app outright, as a crash would: what then ends the helper is the system (a job the helper is in).
  $helpers = @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$($started.Id) AND Name LIKE 'llama-server%'" | ForEach-Object { $_.ProcessId })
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
