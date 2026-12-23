# A small server of files on this computer, for the scenes that show a model being downloaded (prove.ps1 starts
# it and ends it): it answers GET on 127.0.0.1 with a file of the folder, whole or from a byte on (Range), as
# the place the app's models come from does. What a file is called says how it is served:
#
#   slow-*     in small pieces with a pause between them, so that a download can be watched, paused and cancelled
#   breaks-*   the first half and then nothing more (the connection is closed), when the file is asked for whole;
#              asked for from a byte on, the rest is served
#   steady-*   in several hundred very small pieces, a few milliseconds apart: a bar that follows it moves a little
#              at a time, many times a second
#   falters-*  as steady-*, and as breaks-*: the first half and then nothing more, the rest when asked for from a byte on
#   others     at once
#
#   powershell -ExecutionPolicy Bypass -File model-server.ps1 -Folder <folder> [-Port 8123] [-Log <file>]
#
# HEAD is answered with the head alone, and a range with an end (bytes=a-b) with those bytes: DuckDB reads a file
# from the web that way.
#
# Every request is written to the log: how it was asked (GET, HEAD), the file, and the byte it was asked from.
param([Parameter(Mandatory = $true)][string]$Folder, [int]$Port = 8123, [string]$Log = '')
$ErrorActionPreference = 'Stop'
$listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback), $Port
$listener.Start()
function Note([string]$line) { if ($Log) { Add-Content -LiteralPath $Log -Value $line -Encoding UTF8 } }
function Head($stream, [string]$status, [string[]]$lines) {
  $bytes = [Text.Encoding]::ASCII.GetBytes("HTTP/1.1 $status`r`n" + (($lines + 'Connection: close') -join "`r`n") + "`r`n`r`n")
  $stream.Write($bytes, 0, $bytes.Length)
}
while ($true) {
  $client = $listener.AcceptTcpClient()
  try {
    $stream = $client.GetStream()
    # (The request, a line at a time, read byte by byte: nothing of it is long.)
    $lines = @(); $line = New-Object System.Text.StringBuilder
    while ($true) {
      $b = $stream.ReadByte()
      if ($b -lt 0) { break }
      if ($b -eq 10) { $text = $line.ToString().TrimEnd("`r"); if ($text -eq '') { break }; $lines += $text; [void]$line.Clear() } else { [void]$line.Append([char]$b) }
    }
    if ($lines.Count -eq 0) { continue }
    $name = [IO.Path]::GetFileName([Uri]::UnescapeDataString((($lines[0] -split ' ')[1] -split '\?')[0]))
    $from = [long]0; $ranged = $false
    $to = [long]-1
    foreach ($header in $lines) { if ($header -match '^Range:\s*bytes=(\d+)-(\d*)') { $from = [long]$Matches[1]; $ranged = $true; if ($Matches[2]) { $to = [long]$Matches[2] } } }
    $verb = ($lines[0] -split ' ')[0]
    Note "$verb $name from $from"
    $file = Join-Path $Folder $name
    if (-not $name -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { Head $stream '404 Not Found' @('Content-Length: 0'); continue }
    $bytes = [IO.File]::ReadAllBytes($file)
    $total = $bytes.Length
    if ($from -ge $total) { Head $stream '416 Range Not Satisfiable' @("Content-Range: bytes */$total", 'Content-Length: 0'); continue }
    $common = @('Content-Type: application/octet-stream', 'Accept-Ranges: bytes', 'ETag: "proof-1"')
    # (A range with an end, as a program that reads a part of a file asks for: up to that byte and no further.)
    $last = if ($ranged -and $to -ge $from -and $to -lt $total) { $to } else { $total - 1 }
    if ($ranged) { Head $stream '206 Partial Content' ($common + @("Content-Range: bytes $from-$last/$total", "Content-Length: $($last - $from + 1)")) }
    else { Head $stream '200 OK' ($common + "Content-Length: $total") }
    # (HEAD: what the file is, and nothing of it.)
    if ($verb -eq 'HEAD') { continue }
    $end = if (($name -like 'breaks-*' -or $name -like 'falters-*') -and -not $ranged) { [long]($total / 2) } else { $last + 1 }
    $small = $name -like 'steady-*' -or $name -like 'falters-*'
    $piece = if ($name -like 'slow-*') { 32768 } elseif ($small) { 4096 } else { 1048576 }
    for ($at = $from; $at -lt $end; $at += $piece) {
      $count = [int][Math]::Min($piece, $end - $at)
      $stream.Write($bytes, [int]$at, $count); $stream.Flush()
      if ($name -like 'slow-*') { Start-Sleep -Milliseconds 150 } elseif ($small) { Start-Sleep -Milliseconds 15 }
    }
    if ($end -lt $total) { Note "broke $name off at $end" }
  } catch {
    # (The app let go of the connection: a pause, or a cancel.)
    Note "let go: $($_.Exception.Message -replace '\s+', ' ')"
  } finally { $client.Close() }
}
