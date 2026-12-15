# Reads the output of `scripts\build-windows.ps1 test` (swift test) and says, in a few lines of Markdown, what
# went wrong: which test process crashed and where, which did not end and with which tests under way, and which
# tests failed. For the summary page of a workflow run (.github/workflows/windows.yml); it works on any saved
# output.
#
#   scripts\windows-test-report.ps1 <file with the output> [<a name for the heading>] [<file that is there when the tests were stopped at their time limit>]
#
# swift test starts one process for each test target, one after the other, and each says "Test run started"
# and, at its end, "Test run with N tests ...". A process that crashed or was stopped says the first only.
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
if ($StoppedMark -and (Test-Path -LiteralPath $StoppedMark)) {
  $out.Add("**The tests were stopped at their time limit** ($((Get-Content -LiteralPath $StoppedMark | Select-Object -First 1))): a test process did not end.")
  $out.Add('')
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
  $out.Add("**Test process $number of $($starts.Count)** ($($started.Count) tests started; $what)")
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
    if ($open.Count -gt 0) {
      $out.Add("$(if ($crash) { 'When it crashed' } else { 'It did not end:' }) $($open.Count) of $($started.Count) tests had started and have no result:")
      foreach ($test in @($open | Select-Object -First $limit)) { $out.Add("  $test") }
      if ($open.Count -gt $limit) { $out.Add("  ... and $($open.Count - $limit) more (the step's log has them)") }
    } elseif (-not $crash) {
      # swift test hands the output of a test process on when that process has ended, and writes it out in blocks
      # of 4096 bytes: the last part of a block waits until more comes. A process whose every test has a result and
      # whose last line is missing has therefore ended, and its last lines wait for the output of the process after
      # it, which never came: that one did not end. (So it was in the first run on x64: the tests of the engine had
      # ended, and the next ones, of which nothing was to be seen, had not.)
      $out.Add('Every test that started has a result, and the line that says how the run went is missing: this process most likely ENDED, and it is the test process after it that did not (swift test hands output on in blocks of 4096 bytes when a process has ended; the rest of the last block waits for the next process). The processes that were alive when the tests were stopped are listed in the step''s log. Its last line:')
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
