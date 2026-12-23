# Reads the output of `scripts\build-windows.ps1 test` (swift test) and says, in a few lines of Markdown, what
# went wrong: which test process crashed and where, which did not end and with which tests under way, and which
# tests failed. For the summary page of a workflow run (.github/workflows/windows.yml); it works on any saved
# output.
#
#   scripts\windows-test-report.ps1 <file with the output> [<a name for the heading>] [<file that is there when the tests were stopped at their time limit>]
#
# swift test starts one process for each test target, one after the other, and each says "Test run started"
# and, at its end, "Test run with N tests ...". A process that crashed says the first only.
#
# Which process did not end is not to be read off the output: swift test hands the output of a test process on
# when that process has ended, and writes it out in blocks of 4096 bytes, of which the last one waits until more
# comes. So a process that hangs has nothing in the output, and the one before it, which ended, is there without
# its last lines, as if it were the one. The file of the time limit says which it was: after its first line (the
# limit) it has one line for each process that was alive then, as the workflow writes them:
#   process <tab> id <tab> parent's id <tab> since when <tab> threads <tab> name
param([Parameter(Mandatory = $true)][string]$Log, [string]$Name = '', [string]$StoppedMark = '')

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
if (-not (Test-Path -LiteralPath $Log) -or (Get-Item -LiteralPath $Log).Length -eq 0) { 'No test output (the tests were not reached).'; exit 0 }
$escape = [string][char]27
$lines = @([IO.File]::ReadAllText($Log) -split "\r?\n" | ForEach-Object { ($_ -replace "$escape\[[0-9;]*m", '').TrimEnd() } | Where-Object { $_ })
# (The mark at the start of a line differs from system to system: any one will do, or none.)
$mark = '^(?:\S+ )?'
$limit = 60

$out = New-Object System.Collections.Generic.List[string]
$out.Add("### Tests$(if ($Name) { ", $Name" })")
$out.Add('')
# The processes that were alive at the time limit; $null: the tests were not stopped, or the file does not say.
$alive = $null
$named = $false
if ($StoppedMark -and (Test-Path -LiteralPath $StoppedMark)) {
  $marked = @(Get-Content -LiteralPath $StoppedMark)
  $out.Add("**The tests were stopped at their time limit** ($($marked | Select-Object -First 1)): a test process did not end.")
  $out.Add('')
  $listed = @($marked | ForEach-Object { , ($_ -split "`t") } | Where-Object { $_.Count -ge 6 -and $_[0] -eq 'process' })
  if ($listed.Count -gt 0) {
    $alive = @($listed | ForEach-Object { [pscustomobject]@{ Id = $_[1]; Parent = $_[2]; Since = $_[3]; Threads = $_[4]; Name = $_[5] } })
    # (A test process, as swift test names it on Windows: <target>-test-runner.exe.)
    $hung = @($alive | Where-Object { $_.Name -match '-test-runner\.exe$' })
    foreach ($process in $hung) {
      $target = $process.Name -replace '-test-runner\.exe$', ''
      $children = @($alive | Where-Object { $_.Parent -eq $process.Id -and $_.Name -ne 'conhost.exe' } | Group-Object Name | ForEach-Object { "$($_.Count) x $($_.Name)" })
      $out.Add("**The test process that did not end: $target** ($($process.Name), process $($process.Id), started $($process.Since), $($process.Threads) threads when it was stopped$(if ($children.Count) { "; programs it had started and that were still running: $($children -join ', ')" }))")
      $out.Add('')
    }
    if ($hung.Count -gt 0) {
      $named = $true
      $out.Add('Nothing of its output is below, and which of its tests were under way is not known: swift test hands the output of a test process on when the process has ended. What the output has last is the test process before it.')
    } else {
      $out.Add("No test process was alive when the tests were stopped. What was: $((@($alive | ForEach-Object { $_.Name } | Select-Object -Unique)) -join ', ').")
    }
    $out.Add('')
  }
}

# The runs: from one "Test run started" to the next.
$starts = @(for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match "${mark}Test run started") { $i } })
if ($starts.Count -eq 0) { $out.Add('No test process started (the build failed, or the output is not that of swift test).'); $out; exit 0 }
$number = 0
$bad = 0
foreach ($start in $starts) {
  $number++
  $next = @($starts | Where-Object { $_ -gt $start } | Select-Object -First 1)
  $end = if ($next.Count) { $next[0] } else { $lines.Count }
  $run = @($lines[$start..($end - 1)])
  $started = New-Object System.Collections.Generic.List[string]
  $ended = @{}
  $suites = New-Object System.Collections.Generic.List[string]
  $failed = New-Object System.Collections.Generic.List[string]
  $said = $null
  foreach ($line in $run) {
    if ($line -match "${mark}Test (\S+?\(.*?\)) started\.") { $started.Add($Matches[1]) }
    elseif ($line -match "${mark}Test (\S+?\(.*?\)) (?:with \d+ test cases? )?(?:passed|failed) after") { $ended[$Matches[1]] = $true; if ($line -match ' failed after ') { $failed.Add($line) } }
    elseif ($line -match "${mark}Test (\S+?\(.*?\)) skipped") { $ended[$Matches[1]] = $true }
    elseif ($line -match "${mark}Test (?!run with ).* recorded an issue ") { $failed.Add($line) }
    elseif ($line -match "${mark}Suite (.+?) started\.") { $suites.Add($Matches[1]) }
    elseif ($line -match "${mark}Test run with ") { $said = $line }
  }
  $open = @($started | Where-Object { -not $ended.ContainsKey($_) })

  # A crash, as Swift's runtime reports it: what happened, the thread it happened on, and, for a place that
  # has no name (a library without symbols), the library and the place in it.
  $crash = $null
  $frames = New-Object System.Collections.Generic.List[string]
  $images = @{}
  $inThread = $false
  foreach ($line in $run) {
    if ($line -match '^\*\*\* Program crashed: (.*?) \*\*\*') { $crash = $Matches[1] }
    elseif ($line -match '^Thread \d+.* crashed:') { $inThread = $true }
    elseif ($inThread -and $line -match '^\s*\d+\s.*0x[0-9a-fA-F]{8,}') { if ($frames.Count -lt 14) { $frames.Add($line.Trim()) } }
    elseif ($inThread -and $line -match '^(Thread \d+|Registers|Images)') { $inThread = $false }
    if ($line -match '^0x([0-9a-fA-F]+).0x[0-9a-fA-F]+\s.*\s(\S+\.(?:dll|exe))\s+\S') { $images[$Matches[2]] = [Convert]::ToUInt64($Matches[1], 16) }
  }

  if (-not $crash -and $said -and $failed.Count -eq 0) { continue }
  $bad++
  $what = if ($suites.Count) { "suites $((@($suites | Select-Object -First 3)) -join ', ')$(if ($suites.Count -gt 3) { ', ...' })" } else { 'no suites' }
  # A run without its last line that did not crash: its process ended, when the list of what was alive is there
  # (a process whose output has arrived is not one of those), and may have, when it is not.
  $cut = -not $said -and -not $crash
  $out.Add("**Test process $number of $($starts.Count)** ($(if ($cut -and $alive) { 'it ENDED, the end of its output is missing; ' })$($started.Count) tests started; $what)")
  $out.Add('')
  $out.Add('```')
  if ($crash) {
    $out.Add("CRASHED: $crash")
    foreach ($frame in $frames) {
      $where = ''
      if ($frame -match '0x([0-9a-fA-F]{8,}) <unknown> in (\S+)' -and $images.ContainsKey($Matches[2])) {
        $where = "   [$($Matches[2]) + 0x$('{0:x}' -f ([Convert]::ToUInt64($Matches[1], 16) - $images[$Matches[2]]))]"
      }
      $out.Add("  $frame$where")
    }
  }
  if (-not $said) {
    # swift test hands the output of a test process on when that process has ended, and writes it out in blocks
    # of 4096 bytes: the last part of a block waits until more comes. A process whose last lines are missing has
    # therefore ended, and its last lines wait for the output of the process after it, which never came: that one
    # did not end. (So it was in the first runs on x64: the tests of one target had ended, some of them without
    # their result in what arrived, and the next ones, of which nothing was to be seen, had not.)
    $why = 'swift test hands output on in blocks of 4096 bytes when a process has ended; the rest of the last block waits for the next process'
    if ($crash) {
      if ($open.Count -gt 0) { $out.Add("When it crashed $($open.Count) of $($started.Count) tests had started and have no result:") }
    } elseif ($alive) {
      $out.Add("This process ended: its output arrived$(if ($named) { ', and it is named above which one did not' }). The last lines of its output are missing ($why).$(if ($open.Count -gt 0) { " $($open.Count) of $($started.Count) tests have their result in the part that is missing:" } else { ' Every test that started has a result. Its last line:' })")
    } elseif ($open.Count -gt 0) {
      $out.Add("The line that says how the run went is missing, and $($open.Count) of $($started.Count) tests have no result. Under swift test this process most likely ENDED, and it is the test process after it that did not ($why). Run by itself, with its output read as it came, it did not end, and these tests were under way:")
    } else {
      $out.Add("Every test that started has a result, and the line that says how the run went is missing: this process most likely ENDED, and it is the test process after it that did not ($why). Its last line:")
    }
    if ($open.Count -gt 0) {
      foreach ($test in @($open | Select-Object -First $limit)) { $out.Add("  $test") }
      if ($open.Count -gt $limit) { $out.Add("  ... and $($open.Count - $limit) more (the step's log has them)") }
    } elseif (-not $crash) {
      $out.Add("  $($run[-1])")
    }
  }
  if ($failed.Count -gt 0) {
    $out.Add('Failed:')
    foreach ($line in $failed) { $out.Add("  $line") }
  }
  $out.Add('```')
  $out.Add('')
}
if ($bad -eq 0) { $out.Add("Every one of the $($starts.Count) test processes ended and no test failed; what failed is in the step's log.") }
$out
