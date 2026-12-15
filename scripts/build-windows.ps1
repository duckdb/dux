# Builds dux for Windows (the app and its installer) and `duckdb-ask`, the command-line
# version of the Ask agent (Sources/DuckDBAsk), on Windows 10 or 11, for x64 or ARM64. The
# counterpart of scripts/build-app.sh and scripts/build-linux.sh: what it needs is fetched or
# built here, pinned and checked, and kept under build\ of this checkout.
#
# Every step runs on an x64 machine with Windows PowerShell 5.1, for x64 and (ARCH=arm64)
# for ARM64. What has NOT run: the steps on an ARM64 machine, and LLAMA_GPU=cuda; the helpers for
# graphics cards (LLAMA_GPU=vulkan, opencl) are built and looked at, and have not computed on a card.
# Those parts are marked "NOT RUN" below. docs\WINDOWS.md describes the app, and
# docs\DEVELOPING.md, "The shared code on Windows", what the shared code does there.
#
#   powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1 [check|toolchain|engine|llama|docs|demo|map|build|test|test-helper|test-updates|app|sign-app|installer|feed|sign-installer|verify-signed|all]...
#                                                                      (default: all)
#
#   check       says what is on the machine and what is missing; changes nothing
#   toolchain   the Swift toolchain: swift.org's installer for Windows, the version pinned
#               below, for this machine's architecture; its Authenticode signature must be
#               valid. It installs for the account (%LocalAppData%\Programs\Swift), without
#               administrator rights. Visual Studio's C++ tools and the Windows SDK, which
#               Swift needs, are NOT installed by this script (they need an administrator):
#               when they are missing the script says which command installs them
#   engine      the DuckDB engine: DuckDB's official shared library for Windows
#               (duckdb-shared-libs-windows-<amd64|arm64>.tar.gz from install.duckdb.org:
#               duckdb.dll, duckdb.lib and the C headers), of the version the Mac and Linux
#               builds link statically. Into build\duckdb\<version>\engine; build\engine is a
#               junction to it (what Package.swift reads). The DLL has core_functions,
#               autocomplete, icu, json and parquet in it. httpfs and fts, which the Mac and
#               Linux builds link in, are not: DuckDB's own builds of them for this version
#               are downloaded from extensions.duckdb.org into
#               build\duckdb\<version>\extensions, and `build` puts them beside the program,
#               which loads them from there (DuckDB checks their signatures when it does).
#               A run of the program installs nothing
#   llama       llama.cpp's llama-server.exe at the tag pinned in scripts/build-llama.sh, with
#               the same switches off (no web UI, no HTTPS, no download of its own), for the
#               processor only unless LLAMA_GPU says otherwise (vulkan, opencl: a second helper).
#               Into build\llama\out\windows-<arm64|x86_64>
#   build       `swift build -c release --product duckdb-ask`, then puts the program together
#               in build\windows\duckdb-ask: duckdb-ask.exe, duckdb.dll, llama-server.exe,
#               extensions\ and Assistant\ (the documentation pack and the cheat-sheet), which
#               is where the program looks first, and the libraries of Swift's runtime and of
#               the C++ runtime that these import (read off them; runtime-source.json lists
#               them). The folder then runs on a machine that has no toolchain
#   docs        the documentation pack the assistant looks things up in, build\knowledge\docs.duckdb:
#               the documentation's sources at the commit pinned in scripts/build-docs-pack.sh, cut
#               into passages and indexed by DuckDB's own client, as the Mac build does it. `app`
#               runs it; `build` uses the pack when it is there
#   demo        the sample data of Ask's start page ("Try it with the Palmer penguins"), build\demo\penguins: the
#               two CSV files of the palmerpenguins package at the commit and with the SHA-256 that
#               scripts/build-demo-data.sh pins (the one place), written as Parquet by DuckDB's own client,
#               statement for statement as the Mac build writes them. `app` runs it and puts the folder into the app
#   map         the world map the geometry panel draws on, build\map\world.duxmap (8 MB): the seven archives of
#               Natural Earth's 1:10m data that scripts/build-map-data.sh names and pins (the one place), each checked
#               against its SHA-256 before anything reads it, unpacked by tar.exe, and made into the file by this
#               repository's own `dux-map-build` (Sources/MapBuild), which is built for this machine. The file is
#               the one the Mac build makes, byte for byte, and must have the sum pinned there (MAP_SUM). `app`
#               runs it and puts the file into the app (Map\world.duxmap)
#   test        the tests of the targets the program is made of (swift test; set TEST_FILTER
#               to run fewer)
#   test-helper   the real llama-server with a very small model (fetched, pinned in scripts\build-inputs.lock): it
#               uses the processor's instructions it is built for, becomes ready, answers, has no window; prints
#               how fast it is. `test` runs it first
#   test-updates  the tests of the part of the window that looks for updates (Windows\DUX.Tests: what is taken
#               for an update and what is refused). Needs .NET's SDK and nothing else
#   app         dux for Windows, the app: the core (`swift build -c release --product DuxCore`),
#               the window (Windows\DUX, WinUI 3: `dotnet publish`, which needs .NET's SDK 8.0),
#               DuckDB's own client for Terminal mode (the official duckdb.exe, checked), and all
#               that `build` puts beside duckdb-ask, in build\windows\DUX. The folder runs as it
#               is: DUX.exe
#   installer   the installer of that folder, for one person and without an administrator:
#               build\windows\dist\dux-<version>-windows-<x64|arm64>.msi (Windows\Installer\DUX.wxs,
#               built with WiX, which is fetched as a tool of .NET). Not signed
#   feed        the update feed of the installers in build\windows\dist (dux-update-windows.json), which
#               `installer` and `sign-installer` write too: signed with DUX_UPDATE_SIGNING_KEY when that is
#               given. See Step-Feed
#   sign-list, sign-app, sign-installer, verify-signed
#               signing, which another program does (DUX_SIGNER) or a step of a workflow: see "signing" below.
#               A release is made as: app, sign-app, installer, sign-installer, verify-signed. `installer` takes
#               the folder as it is and does not build it anew, so what was signed in it is what is installed
#   all         toolchain, engine, llama, build
#
# Environment (all optional):
#   DUCKDB_VERSION      the DuckDB version of the engine. Default: the one pinned below, which
#                       is the version the Mac app's engine is at; bump them together.
#   SWIFT_VERSION       the Swift version. Default: the one pinned below (the Linux build's).
#   ARCH                arm64 or amd64. Default: what the installed Swift toolchain builds
#                       for; without one, the machine's own.
#   JOBS                parallel compile jobs. Default 4.
#   LLAMA_GPU           off (default) | vulkan | opencl | cuda.
#                       vulkan (x64): a second helper beside the plain one, llama-server-vulkan.exe,
#                       which the app starts where Windows has Vulkan (any current graphics driver
#                       brings it) and which puts on the graphics card as many of the model's
#                       layers as its memory holds. It is built with the Vulkan SDK: the one in
#                       %VULKAN_SDK%, else the pinned one, which is downloaded and unpacked into
#                       build\windows (no administrator, nothing installed; 1.7 GB). Nothing of the
#                       SDK is in the app.
#                       opencl (ARM64): a second helper beside the plain one, llama-server-opencl.exe,
#                       for the Adreno graphics of Qualcomm's Snapdragon X processors, which the app
#                       starts where Windows has OpenCL (OpenCL.dll, which Qualcomm's graphics driver
#                       brings). It is built with Khronos' OpenCL headers and loader at the pinned
#                       tag, which are downloaded; the loader is built for its import library only,
#                       and OpenCL.dll is never in the app. Needs Python 3 (the Swift toolchain's
#                       installer brings one) for llama.cpp's build of the kernels.
#                       cuda: the one helper is built for CUDA, with the CUDA toolkit 12.x (nvcc).
#   LLAMA_NATIVE        1 (x64 only): llama-server for this machine's own processor, with every
#                       instruction it has. Such a helper stops at once on a processor that has
#                       fewer: never for a build that is given to anybody else. Default: the
#                       level every supported processor has (see Step-Llama), on every machine
#                       that builds. (LLAMA_PORTABLE=1, which used to ask for that, is the default now.)
#   DOTNET              dotnet.exe of .NET's SDK, for `app` and `installer`. Default: the one on the PATH.
#   DUX_SIGNER          a program that signs: it is run with one argument, a text file of full paths, one a line,
#                       and signs each of them (see docs\WINDOWS.md, "Signing"). Default: none, nothing is signed.
#   DUX_BUILD           the number of this build of the app's version (the fourth number of the program's and of
#                       the installer's version, and what an update is compared by). Default 1. `app` and
#                       `installer` must be given the same.
#   DUX_UPDATE_FEED     where the app looks for updates. Default: WINDOWS_UPDATE_FEED_URL in release\release.env.
#   DUX_UPDATE_KEY      the public key an update's feed must be signed with (base64; more than one with commas).
#                       Default: WINDOWS_UPDATE_PUBLIC_KEY in release\release.env. Without a key the app is built
#                       all the same and does not update itself (its menu says so).
#   DUX_UPDATE_SIGNING_KEY  the private key of that public key, as the text of a PEM file: `feed` signs the feed
#                       with it. A secret: it is given to the step that writes the feed and to no other, and is
#                       never in this repository. Without it the feed is written unsigned, and no app takes it.
#   DUX_UPDATE_DOWNLOAD_BASE  where the installers will be fetched from, ending in "/". Default: the release of the
#                       version's tag, as PUBLIC_DOWNLOAD_URL_TEMPLATE in release\release.env has it.
#   DUX_NOTES           a text file with what is new, for the feed. Default: release\notes\<version>.md.
#   TEST_FILTER         passed to `swift test --filter`.
#   TEST_TEMP           the temporary folder of the tests; one outside the home folder lets the
#                       tests that compare paths as text pass (see Step-Test).
#   TEST_WIDTH          how many tests run at once. Default: half the processors (see Step-Test).
#   EXTENSIONS_UNPINNED 1: take httpfs and fts as extensions.duckdb.org serves them, also when
#                       they are not the files pinned below (DuckDB publishes an extension
#                       anew now and then; what was taken is written into source.json).
#
# What must be on the machine (as https://www.swift.org/install/windows/ has it):
#   - Windows 10 or later, with Developer Mode switched on (Settings, System, For developers;
#     the Swift Package Manager makes symbolic links, which an account may only do then).
#   - Visual Studio 2022 or 2026 (Community or the Build Tools) with the C++ tools for the
#     machine's architecture and a Windows 11 SDK. swift.org's command, which needs an administrator:
#       winget install --id Microsoft.VisualStudio.2022.Community --exact --force --custom "--add Microsoft.VisualStudio.Component.Windows11SDK.22621 --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.Tools.ARM64" --source winget
#     Where there is no winget (Windows Server), the Build Tools' own installer does the same
#     (https://aka.ms/vs/17/release/vs_buildtools.exe, signed by Microsoft Corporation); cmake
#     included:
#       vs_buildtools.exe --quiet --wait --norestart --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.Windows11SDK.22621 --add Microsoft.VisualStudio.Component.VC.CMake.Project
#   - cmake, for llama.cpp: Visual Studio's own (the component "C++ CMake tools for Windows",
#     Microsoft.VisualStudio.Component.VC.CMake.Project) or `winget install Kitware.CMake`.
#   - curl.exe and tar.exe, which are part of Windows (System32). tar.exe is also what the
#     program unpacks archives with, and what unpacks the zip archives of the world map here.
#   - git, for the one package the app depends on (the terminal emulation) and for the
#     documentation's sources: https://git-scm.com/download/win, or `winget install Git.Git`.
#   No Python and no shell are needed.
#

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

# ---- pinned
$SwiftVersionPinned = '6.4.3'
$DuckDBVersionPinned = '2.0.1'
# SHA-256 of what install.duckdb.org and extensions.duckdb.org served for the pinned version
# on 8 December 2026 (checked on a Mac). Another version is fetched unpinned, and what it was
# is written into source.json.
$Pinned = @{
  'duckdb-shared-libs-windows-amd64.tar.gz' = 'd51f23831423b82418ee1d5bae324484f9fbe4a2c2424fa5b6be3392453c62ce'
  'duckdb-shared-libs-windows-arm64.tar.gz' = '8b5a2b23f78f96bcf8b22204629f02f6b49e08383717338c6b5f951874d1f09e'
  'windows_amd64/httpfs.duckdb_extension.gz' = 'ee67d3d23ed386900440d43588b3aa0be374782d688faf6c1ec1b8339714b6a2'
  'windows_amd64/fts.duckdb_extension.gz'    = 'b25483393c06b6b3f32f9749c1006ee162d7f37d58ab8ee82a772df7b614ede5'
  'windows_arm64/httpfs.duckdb_extension.gz' = 'c5c11236d830b1e985f32c1e91dd47f16b8288239d28998176f297584c34c6e1'
  'windows_arm64/fts.duckdb_extension.gz'    = '1eb7c689b9eccc8ecdbaca8a250bb738629d304852e0a1946e77da760d316373'
  # DuckDB's client (duckdb.exe), for the app's Terminal mode: as served on 14 December 2026.
  'duckdb-cli-windows-amd64.tar.gz' = '8e40d1e9c53dfd70dd671c1f886506211bd054272e7eed35e8aa979ad7bcc9b7'
  'duckdb-cli-windows-arm64.tar.gz' = '7187649c2f9c17a3a555c177a65b98bfda5298bb75bd5302501899146346ea67'
}
# Who signs duckdb.dll and Swift's installer (the organisation in the subject of the
# Authenticode certificate, as Windows read it on 8 December 2026).
$DuckDBSigner = 'Stichting DuckDB Foundation'
$SwiftSigner = 'Apple Inc.'
$EngineMembers = @('duckdb.dll', 'duckdb.lib', 'duckdb.h', 'duckdb_v2.h', 'duckdb_static_extension.h')
$Extensions = @('httpfs', 'fts')

$Root = Split-Path -Parent $PSScriptRoot
$W = Join-Path $Root 'build\windows'
$Downloads = Join-Path $W 'dl'
$Jobs = if ($env:JOBS) { [int]$env:JOBS } else { 4 }
$Ver = if ($env:DUCKDB_VERSION) { $env:DUCKDB_VERSION -replace '^v', '' } else { $DuckDBVersionPinned }
$SwiftVersion = if ($env:SWIFT_VERSION) { $env:SWIFT_VERSION } else { $SwiftVersionPinned }
# Windows' own curl and tar, by their full names: a tar from elsewhere on the PATH (Git's)
# reads "C:\..." as the name of another machine.
$Curl = Join-Path $env:SystemRoot 'System32\curl.exe'
$Tar = Join-Path $env:SystemRoot 'System32\tar.exe'

function Fail([string]$Message) { [Console]::Error.WriteLine("build-windows: $Message"); exit 1 }
function Say([string]$Message) { [Console]::Error.WriteLine($Message) }
function Sha256([string]$File) { (Get-FileHash -Algorithm SHA256 -LiteralPath $File).Hash.ToLower() }
# Run <what> <program> <arguments...>: a program, whose output goes to the console; its status must be 0.
# (Not redirected: Windows PowerShell 5.1 turns the redirected error output of a program into errors of its own.)
function Run([string]$What, [string]$Program, [string[]]$Arguments) {
  & $Program @Arguments
  if ($LASTEXITCODE -ne 0) { Fail "$What failed (status $LASTEXITCODE)" }
}
# Fetch <url> <file>: downloads once.
function Fetch([string]$Url, [string]$File) {
  if ((Test-Path -LiteralPath $File) -and ((Get-Item -LiteralPath $File).Length -gt 0)) { return }
  Say "build-windows: $Url"
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $File) | Out-Null
  & $Curl --fail --silent --show-error --location --retry 3 --max-time 7200 -A curl/8 -o "$File.part" $Url
  if ($LASTEXITCODE -ne 0) { Fail "download failed: $Url" }
  Move-Item -Force -LiteralPath "$File.part" -Destination $File
}
# Check <file> <sha256> <what>
function Check([string]$File, [string]$Wanted, [string]$What) {
  $have = Sha256 $File
  if ($have -ne $Wanted) { Fail "$What does not have the pinned SHA-256 (have $have, want $Wanted)" }
}
# The value of NAME=... in one of the Mac scripts, so that a pin lives in one place.
function PinnedIn([string]$Script, [string]$Name) {
  $found = Select-String -LiteralPath (Join-Path $Root "scripts\$Script") -Pattern "^$Name=(\S+)" | Select-Object -First 1
  if (-not $found) { Fail "scripts/$Script does not pin $Name" }
  $found.Matches[0].Groups[1].Value
}
function WriteText([string]$File, [string]$Text) {
  # (UTF-8 without a byte order mark, which Set-Content of Windows PowerShell 5.1 would write.)
  [System.IO.File]::WriteAllText($File, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Have([string]$Program) { [bool](Get-Command $Program -ErrorAction SilentlyContinue) }

# ---- the architecture
# NOT RUN on an ARM64 machine (ARCH=arm64 on an x64 machine builds for ARM64). What the Swift toolchain builds for decides (an x64 toolchain runs on an ARM64
# machine too, and what it builds needs the x64 duckdb.dll); without a toolchain, the machine.
function Get-Arch {
  if ($env:ARCH) {
    if ($env:ARCH -notin @('arm64', 'amd64')) { Fail "ARCH is arm64 or amd64" }
    return $env:ARCH
  }
  if (Have 'swift') {
    try {
      $triple = ((& swift.exe -print-target-info) -join "`n" | ConvertFrom-Json).target.triple
      if ($triple -match '^(aarch64|arm64)') { return 'arm64' }
      if ($triple -match '^x86_64') { return 'amd64' }
    } catch { }
  }
  $machine = $null
  try { $machine = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() } catch { }
  if (-not $machine) { $machine = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE } }
  switch -Regex ($machine) {
    '^arm64$' { return 'arm64' }
    '^(x64|amd64)$' { return 'amd64' }
    default { Fail "this machine's architecture ($machine) is neither ARM64 nor x64" }
  }
}
# The names the others use for the two architectures.
function LlamaArch([string]$Arch) { if ($Arch -eq 'arm64') { 'arm64' } else { 'x86_64' } }
function CMakeArch([string]$Arch) { if ($Arch -eq 'arm64') { 'ARM64' } else { 'x64' } }

# The architecture Swift builds for by itself here (the machine's), and whether this run builds for the other one:
# ARCH=arm64 on an x64 machine builds everything for ARM64 beside what is there for x64 (the engine in
# build\engine-arm64, Swift's products for aarch64-unknown-windows-msvc, the programs in build\windows\*-arm64).
# What is built that way cannot be run or tested on the machine that built it.
function Get-HostArch {
  $machine = $null
  try { $machine = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString() } catch { }
  if (-not $machine) { $machine = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE } }
  if ($machine -match '^arm64$') { 'arm64' } else { 'amd64' }
}
$Cross = (Get-Arch) -ne (Get-HostArch)
$Suffix = if ($Cross) { "-$(Get-Arch)" } else { '' }
$Triple = if ((Get-Arch) -eq 'arm64') { 'aarch64-unknown-windows-msvc' } else { 'x86_64-unknown-windows-msvc' }
$EngineLink = Join-Path $Root "build\engine$Suffix"
# (For the other machine Swift is told its name, and to build as it did before version 6.4: the build system that is
# the default since then built for this machine whatever it was told, when this was tried.)
$SwiftTarget = if ($Cross) { @('--build-system', 'native', '--triple', $Triple) } else { @() }

# ---- what the machine has
# Visual Studio (any edition, the Build Tools too) with the C++ tools for the architecture.
function Find-VisualStudio([string]$Arch) {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  if (-not (Test-Path -LiteralPath $vswhere)) { return $null }
  $component = if ($Arch -eq 'arm64') { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
  $path = & $vswhere -latest -products '*' -requires $component -property installationPath | Select-Object -First 1
  if ($path) { $path.Trim() } else { $null }
}
# The name cmake has for that Visual Studio ("Visual Studio 17 2022"), by its version. Ran with 2022; NOT RUN:
# 2026. $null for a version that has no name here: cmake then takes the newest Visual Studio it knows.
function CMakeGenerator([string]$Arch) {
  $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
  $component = if ($Arch -eq 'arm64') { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
  $version = & $vswhere -latest -products '*' -requires $component -property installationVersion | Select-Object -First 1
  switch -Regex ("$version".Trim()) {
    '^17\.' { return 'Visual Studio 17 2022' }
    '^18\.' { return 'Visual Studio 18 2026' }
    default { return $null }
  }
}
function Find-CMake([string]$VisualStudio) {
  if (Have 'cmake') { return (Get-Command cmake).Source }
  if ($VisualStudio) {
    $own = Join-Path $VisualStudio 'Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe'
    if (Test-Path -LiteralPath $own) { return $own }
  }
  $null
}
function DeveloperModeIsOn {
  try {
    (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock' -Name AllowDevelopmentWithoutDevLicense -ErrorAction Stop).AllowDevelopmentWithoutDevLicense -eq 1
  } catch { $false }
}
function SwiftVersionInstalled {
  if (-not (Have 'swift')) { return $null }
  $text = (& swift.exe --version) -join ' '
  if ($text -match 'Swift version (\d+\.\d+(\.\d+)?)') { $Matches[1] } else { $null }
}
$VisualStudioCommand = 'winget install --id Microsoft.VisualStudio.2022.Community --exact --force --custom "--add Microsoft.VisualStudio.Component.Windows11SDK.22621 --add Microsoft.VisualStudio.Component.VC.Tools.x86.x64 --add Microsoft.VisualStudio.Component.VC.Tools.ARM64" --source winget'

function Step-Check {
  $arch = Get-Arch
  $vs = Find-VisualStudio $arch
  $swift = SwiftVersionInstalled
  Say "architecture:     $arch"
  Say "Swift:            $(if ($swift) { $swift } else { 'not found' }) (wanted: $SwiftVersion)"
  Say "Visual Studio:    $(if ($vs) { $vs } else { 'no C++ tools for this architecture found' })"
  Say "cmake:            $(if (Find-CMake $vs) { Find-CMake $vs } else { 'not found' })"
  Say "Developer Mode:   $(if (DeveloperModeIsOn) { 'on' } else { 'off (the Swift Package Manager needs it)' })"
  Say "curl.exe, tar.exe: $(if ((Test-Path -LiteralPath $Curl) -and (Test-Path -LiteralPath $Tar)) { 'there' } else { 'missing from System32 (Windows 10 1803 and later have them)' })"
  Say "engine:           $(if (Test-Path -LiteralPath (Join-Path $EngineLink 'lib\duckdb.dll')) { 'build\engine' } else { 'not fetched' })"
  Say "helper:           $(if (Test-Path -LiteralPath (Join-Path (LlamaOut $arch) 'llama-server.exe')) { LlamaOut $arch } else { 'not built' })"
  Say "world map:        $(if (MapIsThere (MapPins)) { 'build\map, made from the pinned archives' } else { 'not built (scripts\build-windows.ps1 map)' })"
}

# ---- the Swift toolchain
# Ran on x64 (the installer took under two minutes, with /passive also in a session without
# a desktop); NOT RUN: the ARM64 installer. The installer's address is swift.org's. swift.org
# publishes no checksum and no detached signature for it: the installer is signed
# (Authenticode), Windows checks that signature, and the signer must be the one pinned above.
function Step-Toolchain {
  $arch = Get-Arch
  if (-not (Find-VisualStudio $arch)) {
    Fail "Visual Studio's C++ tools for $arch were not found. As an administrator:`n  $VisualStudioCommand"
  }
  if (-not (DeveloperModeIsOn)) { Say "note: Developer Mode is off; the Swift Package Manager needs it (Settings, System, For developers)" }
  if ((SwiftVersionInstalled) -eq $SwiftVersion) {
    Say "build-windows: Swift $SwiftVersion is installed"
    return
  }
  $platform = if ($arch -eq 'arm64') { 'windows10-arm64' } else { 'windows10' }
  $name = "swift-$SwiftVersion-RELEASE-$platform.exe"
  $url = "https://download.swift.org/swift-$SwiftVersion-release/$platform/swift-$SwiftVersion-RELEASE/$name"
  $installer = Join-Path $Downloads $name
  Fetch $url $installer
  $signature = Get-AuthenticodeSignature -LiteralPath $installer
  if ($signature.Status -ne 'Valid') { Fail "$name has no valid Authenticode signature ($($signature.Status))" }
  $signer = $signature.SignerCertificate.Subject
  if ($signer -notmatch ('(^|, )O=' + [regex]::Escape($SwiftSigner) + '(,|$)')) { Fail "$name is not signed by $SwiftSigner ($signer)" }
  Say "build-windows: installing Swift $SwiftVersion for this account (signed by: $signer)"
  # (/passive: no questions, a progress window; /norestart. The installer is a WiX bundle, which takes these.)
  $run = Start-Process -FilePath $installer -ArgumentList '/passive', '/norestart' -Wait -PassThru
  if ($run.ExitCode -ne 0) { Fail "the Swift installer ended with status $($run.ExitCode)" }
  # What the installer added to the account's environment is not in this session yet.
  $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
  foreach ($variable in @('SDKROOT', 'DEVELOPER_DIR')) {
    $value = [Environment]::GetEnvironmentVariable($variable, 'User')
    if (-not $value) { $value = [Environment]::GetEnvironmentVariable($variable, 'Machine') }
    if ($value) { Set-Item -Path "Env:$variable" -Value $value }
  }
  if ((SwiftVersionInstalled) -ne $SwiftVersion) { Fail "after the installer, 'swift --version' does not report $SwiftVersion (open a new terminal and run this script again)" }
  New-Item -ItemType Directory -Force -Path $W | Out-Null
  WriteText (Join-Path $W 'toolchain-source.json') (([ordered]@{
    name = 'Swift'; version = $SwiftVersion; platform = $platform; installer = $url
    installerSHA256 = (Sha256 $installer); signedBy = $signer
  } | ConvertTo-Json) + "`n")
}

# ---- the engine
$Dest = Join-Path $Root "build\duckdb\$Ver$Suffix"
$Engine = Join-Path $Dest 'engine'
$ExtensionsDir = Join-Path $Dest 'extensions'

# The version the library reports, asked in a PowerShell of its own (a loaded DLL cannot be
# moved). $null: it could not be loaded here (a PowerShell of another architecture).
function Get-EngineVersion([string]$Dll) {
  $probe = @"
`$ErrorActionPreference = 'Stop'
`$ProgressPreference = 'SilentlyContinue'
`$type = Add-Type -Namespace DuckDBAsk -Name Probe -PassThru -MemberDefinition '[DllImport(@"$Dll", CallingConvention = CallingConvention.Cdecl)] public static extern System.IntPtr duckdb_library_version();'
[System.Runtime.InteropServices.Marshal]::PtrToStringAnsi(`$type::duckdb_library_version())
"@
  # (Handed over encoded: the quotation marks in it would not survive a command line.)
  $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($probe))
  $said = $null
  try { $said = & powershell.exe -NoProfile -NonInteractive -EncodedCommand $encoded | Select-Object -Last 1 } catch { }
  if ($LASTEXITCODE -ne 0) { return $null }
  if ($said) { "$said".Trim() } else { $null }
}

function Step-Engine {
  $arch = Get-Arch
  if ($Ver -notmatch '^\d+\.\d+\.\d+$') { Fail "'$Ver' is not a release version (X.Y.Z)" }
  $platform = "windows_$arch"
  $have = (Test-Path -LiteralPath (Join-Path $Engine 'source.json')) -and (Test-Path -LiteralPath (Join-Path $Engine 'lib\duckdb.dll'))
  if ($have) {
    $source = Get-Content -Raw -LiteralPath (Join-Path $Engine 'source.json') | ConvertFrom-Json
    $have = ($source.platform -eq "windows-$arch") -and ($source.duckdbVersion -eq $Ver)
    foreach ($extension in $Extensions) {
      $have = $have -and (Test-Path -LiteralPath (Join-Path $ExtensionsDir "v$Ver\$platform\$extension.duckdb_extension"))
    }
  }
  if ($have) {
    Say "build-windows: the engine of DuckDB $Ver ($arch) is already in $Engine"
  } else {
    # 1. DuckDB's shared library and headers. (Ran for amd64. For arm64, looked at on a Mac only: the archive,
    #    its checksum, its members, that the DLL is for that architecture and signed by DuckDB's foundation.)
    $name = "duckdb-shared-libs-windows-$arch.tar.gz"
    $url = "https://install.duckdb.org/v$Ver/$name"
    $archive = Join-Path $Downloads "duckdb-$Ver-$name"
    Fetch $url $archive
    if ($Ver -eq $DuckDBVersionPinned) { Check $archive ($Pinned[$name]) $name }
    $stage = Join-Path $W 'engine'
    $unpacked = Join-Path $W 'shared'
    foreach ($folder in @($stage, $unpacked)) {
      if (Test-Path -LiteralPath $folder) { Remove-Item -Recurse -Force -LiteralPath $folder }
    }
    foreach ($folder in @((Join-Path $stage 'lib'), (Join-Path $stage 'include'), $unpacked)) { New-Item -ItemType Directory -Force -Path $folder | Out-Null }
    # Only the members wanted, and only when the archive has each of them exactly once; whatever else it may hold stays in it.
    $listed = @(& $Tar -tzf $archive)
    if ($LASTEXITCODE -ne 0) { Fail "$name could not be listed" }
    foreach ($member in $EngineMembers) {
      $found = @($listed | Where-Object { $_ -eq $member -or $_ -eq "./$member" })
      if ($found.Count -ne 1) { Fail "$name does not contain exactly one $member" }
      Run "unpacking $member" $Tar @('-xzf', $archive, '-C', $unpacked, $found[0])
      $file = Join-Path $unpacked $member
      if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { Fail "${name}: $member is not a plain file" }
      $to = if ($member -like '*.h') { 'include' } else { 'lib' }
      Move-Item -LiteralPath $file -Destination (Join-Path $stage "$to\$member")
    }
    $dll = Join-Path $stage 'lib\duckdb.dll'
    $signature = Get-AuthenticodeSignature -LiteralPath $dll
    if ($signature.Status -ne 'Valid') { Fail "duckdb.dll has no valid Authenticode signature ($($signature.Status))" }
    if ($signature.SignerCertificate.Subject -notmatch [regex]::Escape($DuckDBSigner)) { Fail "duckdb.dll is not signed by $DuckDBSigner ($($signature.SignerCertificate.Subject))" }
    $reported = Get-EngineVersion $dll
    if (-not $reported) { Say "note: the version duckdb.dll reports was not asked (it could not be loaded by this PowerShell)" }
    elseif ($reported -ne "v$Ver") { Fail "the engine reports version '$reported', expected v$Ver" }

    # 2. httpfs and fts: DuckDB's own builds for this version and platform, as INSTALL would fetch them,
    #    where a database with extension_directory set to this folder finds them. (Ran for amd64: the program
    #    reads a file over https and searches the documentation with them, and does neither without them.)
    $extensionsStage = Join-Path $W 'extensions'
    if (Test-Path -LiteralPath $extensionsStage) { Remove-Item -Recurse -Force -LiteralPath $extensionsStage }
    $folder = Join-Path $extensionsStage "v$Ver\$platform"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $taken = @()
    foreach ($extension in $Extensions) {
      $key = "$platform/$extension.duckdb_extension.gz"
      $extensionUrl = "https://extensions.duckdb.org/v$Ver/$key"
      $packed = Join-Path $Downloads "duckdb-$Ver-$platform-$extension.duckdb_extension.gz"
      Fetch $extensionUrl $packed
      if (($Ver -eq $DuckDBVersionPinned) -and ($env:EXTENSIONS_UNPINNED -ne '1')) {
        if ((Sha256 $packed) -ne $Pinned[$key]) {
          Fail "$key is not the file pinned in this script (have $(Sha256 $packed)). DuckDB may have published the extension anew: remove $packed and look again, then set EXTENSIONS_UNPINNED=1 or bring the pin up to date"
        }
      }
      $in = [System.IO.File]::OpenRead($packed)
      try {
        $gzip = New-Object System.IO.Compression.GZipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
        $out = [System.IO.File]::Create((Join-Path $folder "$extension.duckdb_extension"))
        try { $gzip.CopyTo($out) } finally { $out.Dispose(); $gzip.Dispose() }
      } finally { $in.Dispose() }
      $taken += [ordered]@{ what = "DuckDB's $extension extension for $platform"; url = $extensionUrl; sha256 = (Sha256 $packed) }
    }

    WriteText (Join-Path $stage 'source.json') (([ordered]@{
      duckdbVersion = $Ver
      platform = "windows-$arch"
      libraryVersion = $reported
      library = 'shared: duckdb.dll with its import library duckdb.lib'
      signedBy = $signature.SignerCertificate.Subject
      downloads = @([ordered]@{ what = "DuckDB's shared library and C headers"; url = $url; sha256 = (Sha256 $archive) }) + $taken
      httpfs = 'not in the library: loaded at run time from the folder extensions beside the program'
      fts = 'not in the library: loaded at run time from the folder extensions beside the program'
      builtAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    } | ConvertTo-Json -Depth 5) + "`n")
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    foreach ($old in @($Engine, $ExtensionsDir)) {
      if (Test-Path -LiteralPath $old) { Remove-Item -Recurse -Force -LiteralPath $old }
    }
    Move-Item -LiteralPath $stage -Destination $Engine
    Move-Item -LiteralPath $extensionsStage -Destination $ExtensionsDir
    Remove-Item -Recurse -Force -LiteralPath $unpacked
    Say "build-windows: the engine of DuckDB $Ver ($arch; httpfs and fts beside it) -> $Engine"
  }
  # As scripts/fetch-duckdb.sh: the header whose name is the instruction, and build\engine.
  WriteText (Join-Path $Engine 'include\run-scripts-fetch-duckdb-first.h') "// Written by scripts/build-windows.ps1: the DuckDB engine is here.`n#define DUCKDB_APP_ENGINE_VERSION `"$Ver`"`n"
  # A junction, which an account may make without Developer Mode (a symbolic link it may not).
  # (Removed as a directory that is not looked into: what it points to stays.)
  $link = $EngineLink
  if (Test-Path -LiteralPath $link) { [System.IO.Directory]::Delete($link, $false) }
  New-Item -ItemType Junction -Path $link -Target $Engine | Out-Null
}

# ---- the helper that runs the model
function LlamaOut([string]$Arch) { Join-Path $Root "build\llama\out\windows-$(LlamaArch $Arch)" }

# The instructions of the processor llama-server is built for: one level for everybody who gets the build,
# whatever machine built it.
#   x64    AVX2 with FMA, F16C and BMI2 (and SSE 4.2, AVX below them); never AVX-512. This is what llama.cpp builds
#          for with GGML_NATIVE=OFF. Every processor Windows 11 runs on has them. (LLAMA_NATIVE=1: this machine's own.)
#   ARM64  NEON with the dot product instructions (armv8.2-a+dotprod), which every processor Windows 11 runs on has;
#          not the 8-bit matrix multiplication (i8mm) of newer ones, nor SVE. llama.cpp at this tag chooses its
#          kernels for ARM when it is compiled, not when it runs (run-time variants exist for Linux, Android and
#          Apple only), so what is switched on here is what every machine must have.
# A helper that is built for more than a processor has is ended by Windows at its first such instruction; the app
# asks the processor first and says so in words (LlamaHelper.missingInstructions).
#
# ARM64 is built with clang, the one of the Swift toolchain, and Ninja: Visual Studio's own compiler defines neither
# __ARM_NEON nor __aarch64__, which is what llama.cpp's kernels for ARM are written under, and a helper built with
# it computes everything one number at a time (it was shipped that way once: several times slower).
# The result is looked at before it is kept: on a machine that can run it, what the helper itself says it uses
# (its system_info line); on an x64 machine that builds for ARM64, what the compiler defines with these switches.
$LlamaArm = 'armv8.2-a+dotprod'
function LlamaWants([string]$Arch) { if ($Arch -eq 'arm64') { @('NEON', 'DOTPROD') } else { @('AVX2', 'FMA', 'F16C') } }
function LlamaMustNot([string]$Arch) { if ($Arch -eq 'arm64') { @('MATMUL_INT8', 'SVE') } elseif ($env:LLAMA_NATIVE -eq '1') { @() } else { @('AVX512') } }
# What a helper says about itself when it starts: its line "system_info: n_threads = 8 ... | AVX2 = 1 | ...".
# (Started with a model that is not there: it says the line and ends.)
function LlamaSystemInfo([string]$Helper) {
  $missing = Join-Path ([IO.Path]::GetTempPath()) 'no-such-model.gguf'
  $before = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
  $said = @(& cmd.exe /c "`"$Helper`" -m `"$missing`" -lv 4 --no-webui --offline --host 127.0.0.1 --port 0 2>&1")
  $ErrorActionPreference = $before
  $line = $said | Where-Object { "$_" -match 'system_info:' } | Select-Object -First 1
  if (-not $line) { Fail "$Helper did not say what it uses of the processor (status $LASTEXITCODE): $(($said | Select-Object -Last 3) -join ' / ')" }
  ("$line" -replace '^.*system_info:', 'system_info:').Trim()
}
function Assert-LlamaLevel([string]$Arch, [string]$Info) {
  foreach ($name in (LlamaWants $Arch)) { if ($Info -notmatch "\b$name = 1\b") { Fail "llama-server for $Arch is built without ${name}: $Info" } }
  foreach ($name in (LlamaMustNot $Arch)) { if ($Info -match "\b$name = 1\b") { Fail "llama-server for $Arch is built with ${name}, which not every processor has: $Info" } }
}
# The environment of Visual Studio's command prompt for building for <Arch> on this machine, taken into this process
# (clang and Ninja find the linker's libraries and the Windows SDK through it).
function Enter-VisualStudio([string]$VisualStudio, [string]$Arch) {
  $bat = Join-Path $VisualStudio 'VC\Auxiliary\Build\vcvarsall.bat'
  if (-not (Test-Path -LiteralPath $bat)) { Fail "no $bat" }
  $which = if ((Get-HostArch) -eq 'arm64') { if ($Arch -eq 'arm64') { 'arm64' } else { 'arm64_amd64' } } else { if ($Arch -eq 'arm64') { 'amd64_arm64' } else { 'amd64' } }
  foreach ($line in (& cmd.exe /c "`"$bat`" $which >nul 2>&1 && set")) {
    if ("$line" -match '^([^=]+)=(.*)$') { [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process') }
  }
}

# The Vulkan SDK the helper for graphics cards is built with: its headers, the loader's import library
# (vulkan-1.lib) and the shader compiler (glslc.exe), as llama.cpp's docs/build.md asks for. The version is the
# one llama.cpp's own builds at this tag use. LunarG's installer, checked against the sum in
# scripts\build-inputs.lock, unpacks into a folder without an administrator and without touching the system
# (copy_only). For the build alone: the helper needs only vulkan-1.dll, which is Windows' and the driver's.
$VulkanSdkVersion = '1.4.357.0'
$VulkanSdkSha = '81f474711e9042f4cd22b31b2f7a8870db2e428b21586fb43dd80150be97310d'
function VulkanSdkUrl { "https://sdk.lunarg.com/sdk/download/$VulkanSdkVersion/windows/vulkansdk-windows-X64-$VulkanSdkVersion.exe" }
function SdkIsWhole([string]$Folder) {
  -not (@('Bin\glslc.exe', 'Lib\vulkan-1.lib', 'Include\vulkan\vulkan.hpp') | Where-Object { -not (Test-Path -LiteralPath (Join-Path $Folder $_)) })
}
function Get-VulkanSdk {
  if ($env:VULKAN_SDK) {
    if (-not (SdkIsWhole $env:VULKAN_SDK)) { Fail "VULKAN_SDK is $($env:VULKAN_SDK), which has no Bin\glslc.exe, Lib\vulkan-1.lib and Include\vulkan\vulkan.hpp" }
    return @{ folder = $env:VULKAN_SDK; what = "the Vulkan SDK in VULKAN_SDK ($($env:VULKAN_SDK))" }
  }
  $folder = Join-Path $W "vulkan-sdk\$VulkanSdkVersion"
  if (-not (SdkIsWhole $folder)) {
    $installer = Join-Path $Downloads "vulkansdk-windows-X64-$VulkanSdkVersion.exe"
    Fetch (VulkanSdkUrl) $installer
    Check $installer $VulkanSdkSha 'the Vulkan SDK'
    if (Test-Path -LiteralPath $folder) { Remove-Item -Recurse -Force -LiteralPath $folder }
    Say "build-windows: unpacking the Vulkan SDK $VulkanSdkVersion into $folder"
    $unpack = Start-Process -FilePath $installer -ArgumentList @('--root', "`"$folder`"", '--accept-licenses', '--default-answer', '--confirm-command', 'install', 'copy_only=1') -Wait -PassThru -WindowStyle Hidden
    if ($unpack.ExitCode -ne 0 -or -not (SdkIsWhole $folder)) { Fail "the Vulkan SDK's installer did not unpack it into $folder (status $($unpack.ExitCode))" }
  }
  @{ folder = $folder; what = "the Vulkan SDK $VulkanSdkVersion ($(VulkanSdkUrl), SHA-256 $VulkanSdkSha)" }
}
$LlamaGraphics = 'llama-server-vulkan.exe'

# OpenCL, for the helper for Qualcomm's Adreno graphics on ARM64 (llama.cpp's docs/backend/OPENCL.md, "Windows 11
# Arm64"): Khronos' headers, and Khronos' loader, which is built first and of which only the import library
# (OpenCL.lib) is used. The helper then needs OpenCL.dll, which is the graphics driver's and is never put into the
# app. Both sources at one tag of Khronos' releases, checked against the sums in scripts\build-inputs.lock.
# The kernels are llama.cpp's own, compiled by the driver on the machine that runs them. Qualcomm's library of
# ready-made kernels, which llama.cpp's build would download by itself, is left out
# (GGML_OPENCL_USE_ADRENO_BIN_KERNELS=OFF): it is for the X2 processors, has a licence of its own, and would be one
# more download that is not pinned here.
$OpenCLTag = 'v2026.05.29'
$OpenCLHeadersSha = 'd9e6c48357de5002da11ce45de600e0c3ffe6ab4f628a3b9fe2b38603161658a'
$OpenCLLoaderSha = '48fd0c5181db7cd046f4f731d5955694892e10998d49d09ee0d997e7e04fd939'
function OpenCLUrl([string]$Part) { "https://github.com/KhronosGroup/OpenCL-$Part/archive/refs/tags/$OpenCLTag.tar.gz" }
$LlamaOpenCL = 'llama-server-opencl.exe'
# The helpers for graphics cards a build may have, each with the library of Windows it cannot start without.
$LlamaGraphicsHelpers = @(@{ program = $LlamaGraphics; needs = 'vulkan-1.dll' }, @{ program = $LlamaOpenCL; needs = 'OpenCL.dll' })
# Python 3, which llama.cpp's build puts the OpenCL kernels into the program with: one that runs (the name alone
# may be Windows' pointer to its shop), else the one the Swift toolchain's installer brings.
function Find-Python {
  $candidates = @()
  foreach ($name in @('python.exe', 'python3.exe')) { $candidates += @(Get-Command $name -All -ErrorAction SilentlyContinue | ForEach-Object { $_.Source }) }
  if (Have 'swift') {
    # ...\Swift\Toolchains\<version>\usr\bin\swift.exe -> ...\Swift\Python-<version>\usr\bin\python.exe
    $swift = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Get-Command swift.exe).Source))))
    $candidates += @(Get-ChildItem -Path (Join-Path $swift 'Python-*\usr\bin\python.exe') -ErrorAction SilentlyContinue | Sort-Object FullName -Descending | ForEach-Object { $_.FullName })
  }
  foreach ($candidate in $candidates) {
    $before = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $said = @(& cmd.exe /d /c "`"$candidate`" --version 2>&1")
    $ErrorActionPreference = $before
    if ($LASTEXITCODE -eq 0 -and ($said | Where-Object { "$_" -match '^Python 3\.' })) { return $candidate }
  }
  $null
}

# Ran on x64 (a little over three minutes with JOBS=8; the archive unpacks as it is), for ARM64 on an x64 machine,
# and with LLAMA_GPU=vulkan on x64 (on a machine without a graphics card: the helper was built, started and
# computed on the processor; that it computes on a card is for a machine that has one to show), and with
# LLAMA_GPU=opencl for ARM64 on an x64 machine (built and its imports looked at; it has not run anywhere).
# NOT RUN: LLAMA_GPU=cuda. Its switches are the Linux build's (scripts/build-linux.sh), which builds the same tag.
function Step-Llama {
  $arch = Get-Arch
  $out = LlamaOut $arch
  $gpu = if ($env:LLAMA_GPU) { $env:LLAMA_GPU.ToLower() } else { 'off' }
  $tag = PinnedIn 'build-llama.sh' 'TAG'
  $sha = PinnedIn 'build-llama.sh' 'TARBALL_SHA256'
  $vs = Find-VisualStudio $arch
  if (-not $vs) { Fail "Visual Studio's C++ tools for $arch were not found. As an administrator:`n  $VisualStudioCommand" }
  $cmake = Find-CMake $vs
  if (-not $cmake) { Fail "cmake was not found (Visual Studio's component 'C++ CMake tools for Windows', or: winget install Kitware.CMake)" }
  # The Mac's switches (scripts/build-llama.sh) without Metal.
  $flags = @('-DBUILD_SHARED_LIBS=OFF', '-DGGML_OPENMP=OFF',
    '-DLLAMA_BUILD_COMMON=ON', '-DLLAMA_BUILD_TOOLS=ON', '-DLLAMA_BUILD_SERVER=ON',
    '-DLLAMA_BUILD_TESTS=OFF', '-DLLAMA_BUILD_EXAMPLES=OFF', '-DLLAMA_BUILD_APP=OFF',
    '-DLLAMA_BUILD_UI=OFF', '-DLLAMA_USE_PREBUILT_UI=OFF', '-DLLAMA_CONNECT=OFF', '-DLLAMA_OPENSSL=OFF',
    '-DLLAMA_BUILD_IS_DEV=OFF')
  $clang = $null
  $graphics = $null
  if ($arch -eq 'arm64') {
    # The clang beside swift.exe, not another one that happens to be on the PATH first.
    $beside = if (Have 'swift') { Split-Path -Parent (Get-Command swift.exe).Source } else { $null }
    if ($beside -and (Test-Path -LiteralPath (Join-Path $beside 'clang.exe'))) { $clang = $beside.Replace('\', '/') }
    elseif (Have 'clang') { $clang = (Split-Path -Parent (Get-Command clang.exe).Source).Replace('\', '/') }
    else { Fail "no clang was found: llama-server for ARM64 is built with the one of the Swift toolchain (scripts\build-windows.ps1 toolchain)" }
    $flags += @('-DGGML_NATIVE=OFF', "-DGGML_CPU_ARM_ARCH=$LlamaArm", "-DCMAKE_C_FLAGS=-march=$LlamaArm", "-DCMAKE_CXX_FLAGS=-march=$LlamaArm")
  } elseif ($env:LLAMA_NATIVE -eq '1') {
    $flags += '-DGGML_NATIVE=ON'
  } else {
    $flags += '-DGGML_NATIVE=OFF'
  }
  switch ($gpu) {
    'off' { $flags += @('-DGGML_VULKAN=OFF', '-DGGML_CUDA=OFF') }
    'vulkan' {
      # (The plain helper as ever; the one for graphics cards is built after it, beside it.)
      if ($arch -ne 'amd64') { Fail "LLAMA_GPU=vulkan is for x64: the helper for graphics cards on ARM64 is LLAMA_GPU=opencl" }
      $flags += @('-DGGML_VULKAN=OFF', '-DGGML_CUDA=OFF')
    }
    'opencl' {
      # (Likewise: the plain helper, and the one for Adreno graphics after it, beside it.)
      if ($arch -ne 'arm64') { Fail "LLAMA_GPU=opencl is for ARM64 (Qualcomm's Adreno graphics): the helper for graphics cards on x64 is LLAMA_GPU=vulkan" }
      $flags += @('-DGGML_VULKAN=OFF', '-DGGML_CUDA=OFF')
    }
    'cuda' {
      if (-not ((Have 'nvcc') -or $env:CUDA_PATH)) { Fail "LLAMA_GPU=cuda, and no nvcc (the CUDA toolkit) was found" }
      $flags += @('-DGGML_CUDA=ON', '-DGGML_VULKAN=OFF')
      # CUDA's kernels for this machine's GPU only, when it says what it is ("8.6" is architecture 86):
      # for every GPU generation they take hours to compile.
      if (Have 'nvidia-smi') {
        $capability = (& nvidia-smi.exe --query-gpu=compute_cap --format=csv,noheader | Select-Object -First 1)
        if ($capability) { $capability = "$capability" -replace '[. ]', '' }
        if ($capability -match '^\d{2,3}$') { $flags += "-DCMAKE_CUDA_ARCHITECTURES=$capability" }
      }
    }
    default { Fail "LLAMA_GPU is off, vulkan, opencl or cuda" }
  }
  $stamp = "$tag $sha $arch $($flags -join ' ')$(if ($gpu -eq 'vulkan') { " and $LlamaGraphics with $(if ($env:VULKAN_SDK) { $env:VULKAN_SDK } else { "the Vulkan SDK $VulkanSdkVersion" })" })$(if ($gpu -eq 'opencl') { " and $LlamaOpenCL with OpenCL $OpenCLTag" })"
  $stampFile = Join-Path $out '.stamp'
  if ((Test-Path -LiteralPath (Join-Path $out 'llama-server.exe')) -and (Test-Path -LiteralPath $stampFile) -and ((Get-Content -Raw -LiteralPath $stampFile).Trim() -eq $stamp)) {
    Say "build-windows: llama-server $tag ($arch, GPU: $gpu) is already in $out"
    return
  }
  $archive = Join-Path $Downloads "llama-$tag.tar.gz"
  $url = "https://github.com/ggml-org/llama.cpp/archive/refs/tags/$tag.tar.gz"
  Fetch $url $archive
  Check $archive $sha 'the llama.cpp archive'
  $python = $null
  if ($gpu -eq 'opencl') {
    # (Everything the second helper needs is looked for before the first is built.)
    $python = Find-Python
    if (-not $python) { Fail "LLAMA_GPU=opencl, and no Python 3 was found: llama.cpp's build puts the OpenCL kernels into the helper with it (the Swift toolchain's installer brings one; or: winget install Python.Python.3.12)" }
    foreach ($part in @(@{ name = 'Headers'; sha = $OpenCLHeadersSha }, @{ name = 'ICD-Loader'; sha = $OpenCLLoaderSha })) {
      $file = Join-Path $Downloads "OpenCL-$($part.name)-$OpenCLTag.tar.gz"
      Fetch (OpenCLUrl $part.name) $file
      Check $file $part.sha "Khronos' OpenCL-$($part.name) archive"
    }
  }
  $L = Join-Path $W 'llama'
  if (Test-Path -LiteralPath $L) { Remove-Item -Recurse -Force -LiteralPath $L }
  New-Item -ItemType Directory -Force -Path (Join-Path $L 'src') | Out-Null
  Run 'unpacking llama.cpp' $Tar @('-xzf', $archive, '-C', (Join-Path $L 'src'), '--strip-components', '1')
  Say "build-windows: llama-server $tag ($arch, GPU: $gpu)"
  if ($clang) {
    # clang, for ARM64 and Windows' libraries, with Ninja (Visual Studio's own project files take its own compiler).
    $ninja = if (Have 'ninja') { (Get-Command ninja.exe).Source } else { Join-Path $vs 'Common7\IDE\CommonExtensions\Microsoft\CMake\Ninja\ninja.exe' }
    if (-not (Test-Path -LiteralPath $ninja)) { Fail "ninja was not found (Visual Studio's component 'C++ CMake tools for Windows' has it)" }
    # (Visual Studio's environment is for this build alone: what the steps after it see is as it was.)
    $environment = @{}
    foreach ($item in (Get-ChildItem Env:)) { $environment[$item.Name] = $item.Value }
    Enter-VisualStudio $vs $arch
    # Which clang: Visual Studio's C++ library says which compilers it takes (a newer library refuses an older clang,
    # "STL1000: Unexpected compiler version"). So each is tried on three lines of C++ before anything is built: the
    # Swift toolchain's, whose version this script pins; then the one that comes with this Visual Studio (its
    # component "C++ Clang tools"), which is made for its library; then the Swift toolchain's once more with the
    # library's own switch for a compiler it does not know (_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH).
    $probe = Join-Path $L 'probe.cpp'
    WriteText $probe "#include <string>`n#include <vector>`nint main() { std::vector<std::string> v; return (int)v.size(); }`n"
    $llvm = Join-Path $vs 'VC\Tools\Llvm'
    $own = @(@(if ((Get-HostArch) -eq 'arm64') { 'ARM64\bin' }; 'x64\bin') | ForEach-Object { (Join-Path $llvm $_).Replace('\', '/') } | Where-Object { Test-Path -LiteralPath "$_/clang++.exe" })
    $tries = @(@{ where = $clang; name = 'clang of the Swift toolchain'; more = '' })
    foreach ($folder in $own) { $tries += @{ where = $folder; name = "clang of Visual Studio ($folder)"; more = '' } }
    $tries += @{ where = $clang; name = "clang of the Swift toolchain, which this Visual Studio's C++ library does not know (_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH)"; more = '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH' }
    $chosen = $null; $refused = @()
    foreach ($try in $tries) {
      $arguments = @('--target=arm64-pc-windows-msvc', "-march=$LlamaArm", '-std=c++17', '-fsyntax-only') + @($try.more | Where-Object { $_ }) + @("`"$probe`"")
      $said = @(& cmd.exe /d /c "`"$($try.where)/clang++.exe`" $($arguments -join ' ') 2>&1")
      if ($LASTEXITCODE -eq 0) { $chosen = $try; break }
      $refused += "$($try.name): $(@($said | Where-Object { "$_" -match 'error' } | Select-Object -First 1) -join '')"
    }
    foreach ($line in $refused) { Say "build-windows: not taken: $line" }
    if (-not $chosen) { Fail "no clang compiles C++ with this Visual Studio's library for ARM64 (tried: the Swift toolchain's, Visual Studio's own under $llvm, the Swift toolchain's with _ALLOW_COMPILER_AND_STL_VERSION_MISMATCH). Install Visual Studio's component 'C++ Clang tools for Windows'" }
    $clang = $chosen.where
    $version = "$(@(& "$clang/clang.exe" '--version') | Select-Object -First 1)"
    $generator = "Ninja, $($chosen.name): $version"
    Say "build-windows: llama-server for ARM64 is compiled by $($chosen.name): $version"
    if ($chosen.more) { $flags = @($flags | ForEach-Object { if ("$_" -like '-DCMAKE_CXX_FLAGS=*') { "$_ $($chosen.more)" } else { $_ } }) }
    # (What the compiler defines with these switches: looked at before an hour is spent, and the proof where the result cannot run.)
    $defined = @(& "$clang/clang.exe" '--target=arm64-pc-windows-msvc' "-march=$LlamaArm" '-dM' '-E' '-x' 'c' 'NUL')
    foreach ($name in @('__ARM_NEON', '__aarch64__', '__ARM_FEATURE_DOTPROD')) {
      if (-not ($defined | Where-Object { "$_" -match "^#define $name 1\b" })) { Fail "clang does not define $name for ARM64 with -march=${LlamaArm}: llama-server would be built without its kernels for ARM" }
    }
    # (The resource compiler and the linker that are beside the compiler; without them Visual Studio's, which its environment has.)
    $tools = @()
    if (Test-Path -LiteralPath "$clang/llvm-rc.exe") { $tools += "-DCMAKE_RC_COMPILER=$clang/llvm-rc.exe" }
    if (Test-Path -LiteralPath "$clang/lld-link.exe") { $tools += '-DCMAKE_EXE_LINKER_FLAGS=-fuse-ld=lld' }
    $cross = @('-G', 'Ninja', "-DCMAKE_MAKE_PROGRAM=$($ninja.Replace('\', '/'))", '-DCMAKE_BUILD_TYPE=Release',
      '-DCMAKE_SYSTEM_NAME=Windows', '-DCMAKE_SYSTEM_PROCESSOR=arm64', "-DCMAKE_C_COMPILER=$clang/clang.exe", "-DCMAKE_CXX_COMPILER=$clang/clang++.exe",
      '-DCMAKE_C_COMPILER_TARGET=arm64-pc-windows-msvc', '-DCMAKE_CXX_COMPILER_TARGET=arm64-pc-windows-msvc') + $tools
    Run 'configuring llama.cpp' $cmake (@('-S', (Join-Path $L 'src'), '-B', (Join-Path $L 'build')) + $cross + $flags)
    Run 'building llama-server' $cmake @('--build', (Join-Path $L 'build'), '--target', 'llama-server', '-j', "$Jobs")
    $built = Join-Path $L 'build\bin\llama-server.exe'
    if ($gpu -eq 'opencl') {
      # The helper for Adreno graphics, with the same compiler and switches (Visual Studio's environment is still
      # this build's). First Khronos' loader, for OpenCL.lib; then llama.cpp once more, with OpenCL on, in a build
      # folder of its own.
      $cl = Join-Path $L 'opencl'
      foreach ($part in @('Headers', 'ICD-Loader')) {
        New-Item -ItemType Directory -Force -Path (Join-Path $cl $part) | Out-Null
        Run "unpacking Khronos' OpenCL-$part" $Tar @('-xzf', (Join-Path $Downloads "OpenCL-$part-$OpenCLTag.tar.gz"), '-C', (Join-Path $cl $part), '--strip-components', '1')
      }
      $headers = (Join-Path $cl 'Headers').Replace('\', '/')
      if (-not (Test-Path -LiteralPath "$headers/CL/cl.h")) { Fail "Khronos' OpenCL-Headers archive has no CL/cl.h" }
      $shared = if (Test-Path -LiteralPath "$clang/lld-link.exe") { @('-DCMAKE_SHARED_LINKER_FLAGS=-fuse-ld=lld') } else { @() }
      Say "build-windows: Khronos' OpenCL loader $OpenCLTag (arm64), for its import library"
      Run "configuring Khronos' OpenCL loader" $cmake (@('-S', (Join-Path $cl 'ICD-Loader'), '-B', (Join-Path $cl 'loader-build')) + $cross + $shared + @(
        "-DOPENCL_ICD_LOADER_HEADERS_DIR=$headers", '-DOPENCL_ICD_LOADER_BUILD_SHARED_LIBS=ON', '-DENABLE_OPENCL_LAYERINFO=OFF', '-DOPENCL_ICD_LOADER_BUILD_TESTING=OFF', '-DBUILD_TESTING=OFF'))
      Run "building Khronos' OpenCL loader" $cmake @('--build', (Join-Path $cl 'loader-build'), '--target', 'OpenCL', '-j', "$Jobs")
      $library = (Join-Path $cl 'loader-build\OpenCL.lib').Replace('\', '/')
      if (-not (Test-Path -LiteralPath $library)) { Fail "the build of Khronos' OpenCL loader produced no $library" }
      $graphicsName = $LlamaOpenCL
      $graphicsWith = "Khronos' OpenCL-Headers and OpenCL-ICD-Loader $OpenCLTag ($(OpenCLUrl 'Headers'), SHA-256 $OpenCLHeadersSha; $(OpenCLUrl 'ICD-Loader'), SHA-256 $OpenCLLoaderSha)"
      Say "build-windows: $LlamaOpenCL $tag ($arch), with $graphicsWith"
      $graphicsFlags = $flags + @('-DGGML_OPENCL=ON', '-DGGML_OPENCL_USE_ADRENO_KERNELS=ON', '-DGGML_OPENCL_EMBED_KERNELS=ON', '-DGGML_OPENCL_USE_ADRENO_BIN_KERNELS=OFF', '-DGGML_OPENCL_ADRENO_BIN_KERNELS_FETCH=OFF')
      Run 'configuring llama.cpp with OpenCL' $cmake (@('-S', (Join-Path $L 'src'), '-B', (Join-Path $L 'build-opencl')) + $cross + $graphicsFlags + @(
        "-DOpenCL_INCLUDE_DIR=$headers", "-DOpenCL_LIBRARY=$library", "-DPython3_EXECUTABLE=$($python.Replace('\', '/'))"))
      Run "building $LlamaOpenCL" $cmake @('--build', (Join-Path $L 'build-opencl'), '--target', 'llama-server', '-j', "$Jobs")
      $graphics = Join-Path $L 'build-opencl\bin\llama-server.exe'
    }
    foreach ($item in (Get-ChildItem Env:)) { if (-not $environment.ContainsKey($item.Name)) { [Environment]::SetEnvironmentVariable($item.Name, $null, 'Process') } }
    foreach ($name in $environment.Keys) { [Environment]::SetEnvironmentVariable($name, $environment[$name], 'Process') }
  } else {
    $generator = CMakeGenerator $arch
    if (-not $generator) { Say "note: this Visual Studio's version has no generator named in this script: cmake chooses" }
    $with = if ($generator) { @('-G', $generator) } else { @() }
    Run 'configuring llama.cpp' $cmake (@('-S', (Join-Path $L 'src'), '-B', (Join-Path $L 'build')) + $with + @('-A', (CMakeArch $arch)) + $flags)
    Run 'building llama-server' $cmake @('--build', (Join-Path $L 'build'), '--config', 'Release', '--target', 'llama-server', '-j', "$Jobs")
    $built = Join-Path $L 'build\bin\Release\llama-server.exe'
  }
  if (-not (Test-Path -LiteralPath $built)) { Fail "the build produced no $built" }
  # What it is built for, by its own word, where it can be asked.
  $level = "not asked: built on $(Get-HostArch) for $arch (the compiler defines __ARM_NEON and __ARM_FEATURE_DOTPROD)"
  if (-not $Cross) {
    $level = LlamaSystemInfo $built
    Assert-LlamaLevel $arch $level
  }
  Say "build-windows: llama-server uses: $level"
  if ($gpu -eq 'opencl') {
    if (-not (Test-Path -LiteralPath $graphics)) { Fail "the build produced no $graphics" }
    # It needs Windows' OpenCL.dll to start at all, and nothing else that the plain helper does not need: not
    # Qualcomm's library of ready-made kernels, and no library that the build would have to put beside it.
    $imports = @(Get-Imports $graphics)
    if (-not ($imports -contains 'opencl.dll')) { Fail "$LlamaOpenCL does not use OpenCL.dll: it was built without OpenCL ($($imports -join ', '))" }
    $more = @($imports | Where-Object { (@(Get-Imports $built) -notcontains $_) -and $_ -ne 'opencl.dll' })
    if ($more.Count -gt 0) { Fail "$LlamaOpenCL needs libraries the plain helper does not: $($more -join ', ')" }
    $beside = @(Get-ChildItem -LiteralPath (Split-Path -Parent $graphics) -Filter '*.dll' -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    if ($beside.Count -gt 0) { Fail "the build of $LlamaOpenCL put libraries beside it, which are not for the app: $($beside -join ', ')" }
    # Asked like the plain one where it can start: an ARM64 machine that has OpenCL.
    $graphicsLevel = "not asked: built on $(Get-HostArch) for $arch with the plain helper's switches; it uses OpenCL.dll"
    if ((-not $Cross) -and (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\OpenCL.dll'))) {
      $graphicsLevel = LlamaSystemInfo $graphics
      Assert-LlamaLevel $arch $graphicsLevel
    }
    Say "build-windows: $LlamaOpenCL uses: $graphicsLevel"
  }
  # The helper for graphics cards: the same sources and switches with Vulkan on (docs/build.md of the tag:
  # cmake -DGGML_VULKAN=ON, with the SDK's glslc, vulkan-1.lib and headers), in a build folder of its own.
  if ($gpu -eq 'vulkan') {
    $sdk = Get-VulkanSdk
    $graphicsName = $LlamaGraphics
    $graphicsWith = $sdk.what
    Say "build-windows: $LlamaGraphics $tag ($arch), with $($sdk.what)"
    $before = @{ sdk = $env:VULKAN_SDK; path = $env:PATH }
    $env:VULKAN_SDK = $sdk.folder
    $env:PATH = "$(Join-Path $sdk.folder 'Bin');$env:PATH"
    $graphicsFlags = @($flags | Where-Object { $_ -ne '-DGGML_VULKAN=OFF' }) + '-DGGML_VULKAN=ON'
    Run 'configuring llama.cpp with Vulkan' $cmake (@('-S', (Join-Path $L 'src'), '-B', (Join-Path $L 'build-vulkan')) + $with + @('-A', (CMakeArch $arch)) + $graphicsFlags)
    Run "building $LlamaGraphics" $cmake @('--build', (Join-Path $L 'build-vulkan'), '--config', 'Release', '--target', 'llama-server', '-j', "$Jobs")
    $env:VULKAN_SDK = $before.sdk; $env:PATH = $before.path
    $graphics = Join-Path $L 'build-vulkan\bin\Release\llama-server.exe'
    if (-not (Test-Path -LiteralPath $graphics)) { Fail "the build produced no $graphics" }
    # It needs Windows' vulkan-1.dll to start at all, and nothing else that the plain helper does not need.
    $needs = @(Get-Imports $graphics | Where-Object { $_ -match '^vulkan' })
    if (-not ($needs -contains 'vulkan-1.dll')) { Fail "$LlamaGraphics does not use vulkan-1.dll: it was built without Vulkan ($($needs -join ', '))" }
    # Asked like the plain one where it can start (a machine that has Vulkan): the same instructions of the processor.
    $graphicsLevel = 'not asked: this machine has no vulkan-1.dll, without which it does not start'
    if (Test-Path -LiteralPath (Join-Path $env:SystemRoot 'System32\vulkan-1.dll')) {
      $graphicsLevel = LlamaSystemInfo $graphics
      Assert-LlamaLevel $arch $graphicsLevel
    }
    Say "build-windows: $LlamaGraphics uses: $graphicsLevel"
  }
  if (Test-Path -LiteralPath $out) { Remove-Item -Recurse -Force -LiteralPath $out }
  New-Item -ItemType Directory -Force -Path $out | Out-Null
  Copy-Item -LiteralPath $built -Destination (Join-Path $out 'llama-server.exe')
  if ($graphics) { Copy-Item -LiteralPath $graphics -Destination (Join-Path $out $graphicsName) }
  # (Libraries the build put beside the program, should there be any: it cannot start without them.)
  Get-ChildItem -LiteralPath (Split-Path -Parent $built) -Filter '*.dll' -ErrorAction SilentlyContinue | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $out }
  Copy-Item -LiteralPath (Join-Path $L 'src\LICENSE') -Destination (Join-Path $out 'LICENSE')
  WriteText (Join-Path $out 'source.json') (([ordered]@{
    name = 'llama.cpp'; tag = $tag; archive = $url; archiveSHA256 = $sha
    architectures = (LlamaArch $arch); platform = 'windows'; gpu = $gpu
    generator = $(if ($generator) { $generator } else { 'the newest Visual Studio cmake found' }); flags = ($flags -join ' '); uses = $level
    graphics = $(if ($graphics) { [ordered]@{ program = $graphicsName; flags = ($graphicsFlags -join ' '); builtWith = $graphicsWith; uses = $graphicsLevel } } else { $null })
  } | ConvertTo-Json) + "`n")
  WriteText $stampFile "$stamp`n"
  # The build tree is not kept: the helper is the result.
  Remove-Item -Recurse -Force -LiteralPath $L
  Say "  -> $(Join-Path $out 'llama-server.exe')"
}

# ---- the program
$ProgramDir = Join-Path $W "duckdb-ask$Suffix"

# `swift` with the engine's folder on the PATH: what is built finds duckdb.dll there
# when it is run from the build folder (the tests are). (swift.exe by its full name: PowerShell
# does not tell the case of letters in a command's name apart.)
function Invoke-Swift([string[]]$Arguments) {
  if (-not (Have 'swift')) { Fail "no Swift toolchain on the PATH (scripts\build-windows.ps1 toolchain)" }
  if (-not (Test-Path -LiteralPath (Join-Path $EngineLink 'lib\duckdb.lib'))) { Fail "no engine in build\engine (scripts\build-windows.ps1 engine)" }
  $before = $env:Path
  $env:Path = (Join-Path $EngineLink 'lib') + ';' + $env:Path
  # (Package.swift reads where the engine is, and Swift is told which machine to build for, when it is the other one.)
  if ($Cross) { $env:DUCKDB_ENGINE_DIR = $EngineLink.Replace('\', '/'); $Arguments = @($Arguments[0]) + $SwiftTarget + @($Arguments | Select-Object -Skip 1) }
  Push-Location $Root
  try {
    & swift.exe @Arguments
    if ($LASTEXITCODE -ne 0) { Fail "swift $($Arguments -join ' ') failed (status $LASTEXITCODE)" }
  } finally {
    Pop-Location
    $env:Path = $before
  }
}

# The libraries a program or a library names in its import table and its delay-load table, in small letters.
# (llvm-readobj is the toolchain's, beside swift.exe.)
function Get-Imports([string]$File) {
  $readobj = Join-Path (Split-Path -Parent (Get-Command swift.exe).Source) 'llvm-readobj.exe'
  if (-not (Test-Path -LiteralPath $readobj)) { Fail "no llvm-readobj.exe beside swift.exe: the libraries the program needs cannot be read off it" }
  $lines = & $readobj --coff-imports $File
  if ($LASTEXITCODE -ne 0) { Fail "the imports of $File could not be read" }
  @($lines | ForEach-Object { if ($_ -match '^\s*Name:\s*(\S+)\s*$') { $Matches[1].ToLower() } } | Select-Object -Unique)
}
# Swift's runtime for the other architecture. The toolchain has it, as the piece its makers give out for installers
# (Redistributables\<version>\rtl.shared.<arm64|amd64>.msm, a Windows Installer merge module): its files are taken
# out of it into build\windows\swift-runtime-<arch>, with Windows' own means (the installer's database, expand.exe).
function Get-OtherRuntime([string]$OwnRuntime, [string]$Arch) {
  $out = Join-Path $W "swift-runtime-$Arch"
  if (Test-Path -LiteralPath (Join-Path $out 'swiftCore.dll')) { return $out }
  # ...\Swift\Runtimes\<version>\usr\bin -> ...\Swift\Redistributables\<version>
  $version = Split-Path -Leaf (Split-Path -Parent (Split-Path -Parent $OwnRuntime))
  $module = Join-Path (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $OwnRuntime)))) "Redistributables\$version\rtl.shared.$Arch.msm"
  if (-not (Test-Path -LiteralPath $module)) { Fail "Swift's runtime for $Arch was not found ($module): the toolchain's installer has it as 'Redistributables'" }
  # (The module carries no signature of its own; it came with the toolchain's installer, whose signature `toolchain` checks.)
  $work = Join-Path $W "swift-runtime-$Arch.work"
  foreach ($folder in @($out, $work)) { if (Test-Path -LiteralPath $folder) { Remove-Item -Recurse -Force -LiteralPath $folder }; New-Item -ItemType Directory -Force -Path $folder | Out-Null }
  $installer = New-Object -ComObject WindowsInstaller.Installer
  $database = $installer.GetType().InvokeMember('OpenDatabase', 'InvokeMethod', $null, $installer, @([string]$module, [int]0))
  function Rows([string]$Query) {
    $view = $database.GetType().InvokeMember('OpenView', 'InvokeMethod', $null, $database, @([string]$Query))
    [void]$view.GetType().InvokeMember('Execute', 'InvokeMethod', $null, $view, $null)
    while ($true) {
      $record = $view.GetType().InvokeMember('Fetch', 'InvokeMethod', $null, $view, $null)
      if (-not $record) { break }
      , $record
    }
    [void]$view.GetType().InvokeMember('Close', 'InvokeMethod', $null, $view, $null)
  }
  # The files are in one cabinet, a stream of the module, under the keys of its table of files.
  $cabinet = Join-Path $work 'module.cab'
  foreach ($record in (Rows 'SELECT `Name`, `Data` FROM `_Streams`')) {
    if ($record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1)) -ne 'MergeModule.CABinet') { continue }
    $size = $record.GetType().InvokeMember('DataSize', 'GetProperty', $null, $record, @(2))
    # (1: a byte a character; Latin-1 gives the bytes back as they were.)
    $text = $record.GetType().InvokeMember('ReadStream', 'InvokeMethod', $null, $record, @(2, $size, 1))
    [IO.File]::WriteAllBytes($cabinet, [Text.Encoding]::GetEncoding(28591).GetBytes($text))
  }
  if (-not (Test-Path -LiteralPath $cabinet)) { Fail "$module has no cabinet of files" }
  & (Join-Path $env:SystemRoot 'System32\expand.exe') $cabinet '-F:*' $work | Out-Null
  if ($LASTEXITCODE -ne 0) { Fail "Swift's runtime for $Arch could not be unpacked" }
  foreach ($record in (Rows 'SELECT `File`, `FileName` FROM `File`')) {
    $key = $record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(1))
    $name = ($record.GetType().InvokeMember('StringData', 'GetProperty', $null, $record, @(2)) -split '\|')[-1]
    $file = Join-Path $work $key
    if ((Test-Path -LiteralPath $file) -and ($name -like '*.dll')) { Move-Item -LiteralPath $file -Destination (Join-Path $out $name) }
  }
  [void][Runtime.InteropServices.Marshal]::ReleaseComObject($database)
  [GC]::Collect()
  Remove-Item -Recurse -Force -LiteralPath $work -ErrorAction SilentlyContinue
  if (-not (Test-Path -LiteralPath (Join-Path $out 'swiftCore.dll'))) { Fail "$module has no swiftCore.dll" }
  Say "build-windows: Swift's runtime for $Arch, out of $module -> $out"
  $out
}
# Puts beside the programs in <folder> every library they need that is not Windows' own, so that the folder runs
# on a machine without the Swift toolchain and without Visual Studio: what each program and library in the folder
# imports is read off it, and so on for what was copied, until nothing new is named. A library comes from
#   - Visual Studio's folder of the C and C++ runtime that may be handed on (VC\Redist\...\Microsoft.VC143.CRT;
#     VC145 with Visual Studio 2026, which is NOT RUN),
#     the one of the tools that built llama-server.exe; Swift's runtime has an older one, which a program built
#     with newer tools must not be given;
#   - else Swift's runtime (the folder on the PATH that has swiftCore.dll).
# What is in neither and is not Windows' (System32, or one of its api-ms-win-... names) stops the build.
function Copy-Runtime([string]$Folder, [string]$Arch) {
  $swiftRuntime = $null
  foreach ($directory in ($env:Path -split ';')) {
    if ($directory -and (Test-Path -LiteralPath (Join-Path $directory 'swiftCore.dll'))) { $swiftRuntime = $directory; break }
  }
  if (-not $swiftRuntime) { Fail "Swift's runtime (swiftCore.dll) is not on the PATH" }
  if ($Cross) { $swiftRuntime = Get-OtherRuntime $swiftRuntime $Arch }
  $sources = @()
  $vs = Find-VisualStudio $Arch
  if ($vs) {
    $crt = Get-ChildItem -Path (Join-Path $vs 'VC\Redist\MSVC') -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^\d+(\.\d+)+$' } | Sort-Object { [version]$_.Name } -Descending |
      ForEach-Object { Get-ChildItem -Path (Join-Path $_.FullName "$(if ($Arch -eq 'arm64') { 'arm64' } else { 'x64' })") -Directory -Filter 'Microsoft.VC*.CRT' -ErrorAction SilentlyContinue } |
      Select-Object -First 1 | ForEach-Object { $_.FullName }
    if ($crt) { $sources += $crt }
    else { Say "note: Visual Studio's folder of the C++ runtime (VC\Redist\MSVC\...\Microsoft.VC*.CRT) was not found: Swift's older one is taken" }
  }
  $sources += $swiftRuntime
  $system = Join-Path $env:SystemRoot 'System32'
  $queue = New-Object System.Collections.Queue
  Get-ChildItem -LiteralPath $Folder -File | Where-Object { $_.Extension -in @('.exe', '.dll') } | ForEach-Object { $queue.Enqueue($_.FullName) }
  $seen = @{}
  $copied = @()
  $unknown = @()
  while ($queue.Count -gt 0) {
    $file = $queue.Dequeue()
    foreach ($name in (Get-Imports $file)) {
      if ($seen.ContainsKey($name)) { continue }
      $seen[$name] = $true
      if (Test-Path -LiteralPath (Join-Path $Folder $name)) { continue }
      # (Asked of the folder, so that the file keeps its name as it is written there.)
      $from = $sources | ForEach-Object { Get-ChildItem -LiteralPath $_ -File -Filter $name } | Where-Object { $_.Name -eq $name } | Select-Object -First 1
      if ($from) {
        Copy-Item -LiteralPath $from.FullName -Destination $Folder
        $copied += [ordered]@{ name = $from.Name; from = $from.DirectoryName; version = $from.VersionInfo.FileVersion; neededBy = (Split-Path -Leaf $file) }
        $queue.Enqueue((Join-Path $Folder $from.Name))
      } elseif (($name -like 'api-ms-win-*') -or ($name -like 'ext-ms-*') -or (Test-Path -LiteralPath (Join-Path $system $name))) {
        # Windows' own.
      } elseif ($name -ieq 'vulkan-1.dll') {
        # The graphics driver's: there on a computer with a graphics card that knows Vulkan, and not handed on by
        # us. A build machine without such a driver has none; the helper that needs it is started only where it is.
      } else {
        $unknown += "$name (needed by $(Split-Path -Leaf $file))"
      }
    }
  }
  if ($unknown.Count -gt 0) { Fail "libraries the program needs were not found: $($unknown -join ', ')" }
  WriteText (Join-Path $Folder 'runtime-source.json') ((ConvertTo-Json -Depth 4 @($copied)) + "`n")
  Say "build-windows: $($copied.Count) libraries of Swift's and of the C++ runtime beside the program"
}

function Step-Build {
  $arch = Get-Arch
  Say "build-windows: swift build -c release --product duckdb-ask"
  Invoke-Swift @('build', '-c', 'release', '--product', 'duckdb-ask', '-j', "$Jobs")
  Push-Location $Root
  try { $bin = (& swift.exe build @SwiftTarget -c release --show-bin-path | Select-Object -Last 1).Trim() } finally { Pop-Location }
  $built = Join-Path $bin 'duckdb-ask.exe'
  if (-not (Test-Path -LiteralPath $built)) { Fail "swift build produced no duckdb-ask.exe" }
  if (Test-Path -LiteralPath $ProgramDir) { Remove-Item -Recurse -Force -LiteralPath $ProgramDir }
  New-Item -ItemType Directory -Force -Path (Join-Path $ProgramDir 'Assistant') | Out-Null
  Copy-Item -LiteralPath $built -Destination (Join-Path $ProgramDir 'duckdb-ask.exe')
  # The engine is a library of its own on Windows: beside the program, where Windows looks first.
  Copy-Item -LiteralPath (Join-Path $EngineLink 'lib\duckdb.dll') -Destination $ProgramDir
  Copy-Item -LiteralPath (Join-Path $EngineLink 'source.json') -Destination (Join-Path $ProgramDir 'engine-source.json')
  # httpfs and fts, where the program looks for them (LlamaRuntime.installedExtensions).
  if (Test-Path -LiteralPath $ExtensionsDir) {
    Copy-Item -Recurse -LiteralPath $ExtensionsDir -Destination (Join-Path $ProgramDir 'extensions')
  } else {
    Say "note: no extensions in $ExtensionsDir (scripts\build-windows.ps1 engine): no remote files, and the documentation is searched without its index"
  }
  Copy-Item -LiteralPath (Join-Path $Root 'Resources\Assistant\duckdb-cheatsheet.md') -Destination (Join-Path $ProgramDir 'Assistant')
  $pack = Join-Path $Root 'build\knowledge\docs.duckdb'
  if ((Test-Path -LiteralPath $pack) -and ((Get-Item -LiteralPath $pack).Length -gt 0)) {
    Copy-Item -LiteralPath $pack -Destination (Join-Path $ProgramDir 'Assistant')
  } else {
    Say "note: no documentation pack (build\knowledge\docs.duckdb; scripts\build-windows.ps1 docs makes it): answers are made without looking things up"
  }
  $helper = LlamaOut $arch
  if (Test-Path -LiteralPath (Join-Path $helper 'llama-server.exe')) {
    Get-ChildItem -LiteralPath $helper -File | Where-Object { $_.Extension -in @('.exe', '.dll') } | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $ProgramDir }
    Copy-Item -LiteralPath (Join-Path $helper 'source.json') -Destination (Join-Path $ProgramDir 'llama-source.json')
  } else {
    Say "note: no llama-server.exe in $helper (scripts\build-windows.ps1 llama): pass --llama-server"
  }
  # Swift's own libraries and the C++ runtime: beside the program, for a machine that has neither.
  Copy-Runtime $ProgramDir $arch
  Say "  -> $(Join-Path $ProgramDir 'duckdb-ask.exe')"
}

# The real helper, started the way the app starts it (no window, its output into a pipe, the app's arguments), with
# a very small model that is fetched for this and is never in the app (scripts\build-inputs.lock pins it): it must
# say that it uses the instructions it is built for (LlamaWants), become ready, answer, and have no window. How long
# the model took to load and how fast it read and wrote is printed, and on a runner written into the job's summary.
function Step-TestHelper {
  if ($Cross) { Fail "what is built for $(Get-Arch) cannot run on this machine: its tests run on a machine of that kind" }
  $arch = Get-Arch
  $helper = Join-Path (LlamaOut $arch) 'llama-server.exe'
  if (-not (Test-Path -LiteralPath $helper)) { Fail "no llama-server in $(LlamaOut $arch) (scripts\build-windows.ps1 llama)" }
  $pin = Select-String -LiteralPath (Join-Path $Root 'scripts\build-inputs.lock') -Pattern '^([0-9a-f]{64})\s+(https://\S+/stories15M-q4_0\.gguf)$' | Select-Object -First 1
  if (-not $pin) { Fail "scripts/build-inputs.lock does not pin the small model of the helper's test" }
  $model = Join-Path $Downloads 'stories15M-q4_0.gguf'
  Fetch $pin.Matches[0].Groups[2].Value $model
  Check $model $pin.Matches[0].Groups[1].Value "the small model of the helper's test"
  if (-not ('DuxBuild.Helper' -as [type])) {
    Add-Type -Namespace DuxBuild -Name Helper -MemberDefinition @'
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)] struct STARTUPINFO { public int cb; public string r, desktop, title; public int x, y, xs, ys, xc, yc, fill, flags; public short show, r2; public IntPtr r3, hIn, hOut, hErr; }
  [StructLayout(LayoutKind.Sequential)] struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int pid, tid; }
  [StructLayout(LayoutKind.Sequential)] struct SECURITY_ATTRIBUTES { public int n; public IntPtr d; public int inherit; }
  [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool CreateProcessW(string app, System.Text.StringBuilder line, IntPtr pa, IntPtr ta, bool inherit, uint flags, IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CreatePipe(out IntPtr r, out IntPtr w, ref SECURITY_ATTRIBUTES sa, int size);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool SetHandleInformation(IntPtr h, int mask, int flags);
  [DllImport("kernel32.dll", SetLastError = true)] static extern bool CloseHandle(IntPtr h);
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  public static System.Text.StringBuilder Said = new System.Text.StringBuilder();
  // As the app does (Sources/Assistant/WindowlessProcess.swift): CREATE_NO_WINDOW, what it writes into a pipe.
  public static int Start(string exe, string arguments, string dir) {
    var sa = new SECURITY_ATTRIBUTES(); sa.n = Marshal.SizeOf(sa); sa.inherit = 1;
    IntPtr r, w; if (!CreatePipe(out r, out w, ref sa, 1 << 16)) throw new Exception("no pipe");
    SetHandleInformation(r, 1, 0);
    var si = new STARTUPINFO(); si.cb = Marshal.SizeOf(si); si.flags = 0x100; si.hOut = w; si.hErr = w;
    PROCESS_INFORMATION pi;
    if (!CreateProcessW(exe, new System.Text.StringBuilder("\"" + exe + "\" " + arguments), IntPtr.Zero, IntPtr.Zero, true, 0x08000000u | 0x400u, IntPtr.Zero, dir, ref si, out pi)) throw new Exception("CreateProcess failed: " + Marshal.GetLastWin32Error());
    CloseHandle(w); CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    var reader = new System.Threading.Thread(() => { using (var s = new System.IO.FileStream(new Microsoft.Win32.SafeHandles.SafeFileHandle(r, true), System.IO.FileAccess.Read)) { var b = new byte[8192]; int n; while ((n = s.Read(b, 0, b.Length)) > 0) lock (Said) Said.Append(System.Text.Encoding.UTF8.GetString(b, 0, n)); } });
    reader.IsBackground = true; reader.Start();
    return pi.pid;
  }
  public static int Windows(int pid) {
    int count = 0;
    EnumWindows((h, l) => { uint owner; GetWindowThreadProcessId(h, out owner); if (owner == (uint)pid && IsWindowVisible(h)) count++; return true; }, IntPtr.Zero);
    return count;
  }
'@
  }
  # The plain helper, and the one for graphics cards when the build has it and this machine has the library it
  # needs (Vulkan's, or OpenCL's on ARM64: without it the helper cannot start, and the app does not start it). That
  # one is left to choose how many layers go to the card, as the app leaves it; on a machine without a card it can
  # use it must compute on the processor like the other.
  $helpers = @($helper)
  $others = @()
  foreach ($kind in $LlamaGraphicsHelpers) {
    $other = Join-Path (LlamaOut $arch) $kind.program
    if (-not (Test-Path -LiteralPath $other)) { continue }
    if (Test-Path -LiteralPath (Join-Path $env:SystemRoot "System32\$($kind.needs)")) { $helpers += $other; $others += $other }
    else { Say "build-windows: $($kind.program) is not tested: this machine has no $($kind.needs), without which it does not start" }
  }
  foreach ($helper in $helpers) {
    $graphics = $others -contains $helper
    $layers = if ($graphics) { 'auto' } else { '99' }
    [void][DuxBuild.Helper]::Said.Clear()
    $info = LlamaSystemInfo $helper
    Assert-LlamaLevel $arch $info
    $listener = New-Object System.Net.Sockets.TcpListener ([System.Net.IPAddress]::Loopback), 0
    $listener.Start(); $port = $listener.LocalEndpoint.Port; $listener.Stop()
    $key = [Guid]::NewGuid().ToString('N')
    $env:LLAMA_API_KEY = $key
    $began = Get-Date
    $id = [DuxBuild.Helper]::Start($helper, "-m `"$model`" --host 127.0.0.1 --port $port -c 2048 -np 1 -ngl $layers --jinja --no-webui --cache-ram 0 --offline -lv 4", (Split-Path -Parent $helper))
    $env:LLAMA_API_KEY = $null
    try {
      $head = @{ Authorization = "Bearer $key" }
      $ready = $false
      while (((Get-Date) - $began).TotalSeconds -lt 120) {
        if (-not (Get-Process -Id $id -ErrorAction SilentlyContinue)) { break }
        try { if ((Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:$port/health" -Headers $head -TimeoutSec 2).StatusCode -eq 200) { $ready = $true; break } } catch { }
        Start-Sleep -Milliseconds 50
      }
      $load = ((Get-Date) - $began).TotalSeconds
      $last = { ((([DuxBuild.Helper]::Said.ToString() -split "`n") | Where-Object { $_.Trim() } | Select-Object -Last 5) -join ' / ') }
      if (-not $ready) { Fail "the helper did not become ready within $([int]$load) s: $(& $last)" }
      # (A window of its own, or of the program that holds its console: that one is there also for a console nobody sees.)
      $windows = [DuxBuild.Helper]::Windows($id)
      foreach ($console in @(Get-CimInstance Win32_Process -Filter "ParentProcessId=$id AND Name='conhost.exe'")) { $windows += [DuxBuild.Helper]::Windows([int]$console.ProcessId) }
      if ($windows -gt 0) { Fail "the helper has a window on the desktop ($windows): it is started without one" }
      $body = @{ prompt = 'Once upon a time, there was a little duck who'; n_predict = 200; temperature = 0; cache_prompt = $false } | ConvertTo-Json
      $answer = Invoke-RestMethod -Uri "http://127.0.0.1:$port/completion" -Method Post -Body $body -ContentType 'application/json' -Headers $head -TimeoutSec 300
      if (-not $answer.content -or [int]$answer.timings.predicted_n -lt 20) { Fail "the helper answered with $($answer.timings.predicted_n) tokens: $(& $last)" }
      $threads = if ($info -match 'n_threads = (\d+)') { $Matches[1] } else { '?' }
      $lines = @(
        "$(Split-Path -Leaf $helper) for $arch, on $((Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim()) ($([Environment]::ProcessorCount) processors):",
        "  $info",
        ("  threads {0}; the small model (15 M parameters, Q4_0) loaded in {1:N2} s; read {2} tokens at {3:N0} a second; wrote {4} tokens at {5:N0} a second; no window" -f $threads, $load, $answer.timings.prompt_n, $answer.timings.prompt_per_second, $answer.timings.predicted_n, $answer.timings.predicted_per_second))
      # (Where it computed, as it says itself: the graphics card and how many layers went there, or nothing of the kind.)
      $where = @(([DuxBuild.Helper]::Said.ToString() -split "`n") | Where-Object { $_ -match 'using device | layers to GPU|ggml_vulkan: No devices|no usable GPU|ggml_opencl: (selected platform|default device|OpenCL driver|platform IDs|could find any|unsupported GPU|drop unsupported|OpenCL 2\.0|device does not)' } | ForEach-Object { '  ' + ($_.Trim() -replace '^[\d.]+ \w \w+ +', '') })
      if ($graphics) { $lines += $(if ($where.Count -gt 0) { $where } else { '  it named no graphics card: it computed on the processor' }) }
      foreach ($line in $lines) { Say "build-windows: $line" }
      if ($env:GITHUB_STEP_SUMMARY) { [IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, "### The model's helper`n`n``````text`n" + ($lines -join "`n") + "`n```````n`n") }
    } finally {
      Stop-Process -Id $id -Force -ErrorAction SilentlyContinue
    }
  }
}

function Step-Test {
  if ($Cross) { Fail "what is built for $(Get-Arch) cannot run on this machine: its tests run on a machine of that kind" }
  # (First, and it takes seconds: what it measures is said also when a test after it fails.)
  Step-TestHelper
  # Where the tests of the engine find httpfs and fts (Tests\DuckDBEngineTests\EngineTests.swift links them into each
  # test's own folder), and a temporary folder by its long name: a session over ssh has it by the short one
  # (C:\Users\LONGNA~1\...), and the tests hold their paths against DuckDB's, which answers with the long one.
  if (Test-Path -LiteralPath $ExtensionsDir) { $env:DUCKDB_APP_EXTENSIONS_DIR = $ExtensionsDir }
  # TEST_TEMP: the tests' temporary folder. They hold paths against texts in which a path under the home folder is
  # written with ~, and the account's own temporary folder is under the home folder on Windows: with a folder
  # outside of it (another drive, D:\tmp) those tests say what they say on a Mac.
  if ($env:TEST_TEMP) {
    New-Item -ItemType Directory -Force -Path $env:TEST_TEMP | Out-Null
    $env:TEMP = $env:TEST_TEMP
    $env:TMP = $env:TEST_TEMP
  }
  $paths = Add-Type -Namespace DuckDBAsk -Name Paths -PassThru -MemberDefinition '[DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern uint GetLongPathName(string shortPath, System.Text.StringBuilder longPath, uint size);'
  foreach ($variable in @('TEMP', 'TMP')) {
    $value = [Environment]::GetEnvironmentVariable($variable)
    $long = New-Object System.Text.StringBuilder 1024
    if ($value -and $value.Contains('~') -and ($paths::GetLongPathName($value, $long, 1024) -gt 0)) { Set-Item -Path "Env:$variable" -Value $long.ToString() }
  }
  # TEST_WIDTH: how many tests run at once. Swift Testing runs as many as there are processors; on Windows that many
  # at once (each with databases, files and threads of its own) ran so slowly that queries of tests met their limits of
  # time, and a file made a moment before could not be written. With half of them every test passed, in less time.
  # (The setting is one Swift Testing calls experimental; without it the tests run as they do anywhere.)
  if (-not $env:SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH) {
    $width = if ($env:TEST_WIDTH) { [int]$env:TEST_WIDTH } else { [Math]::Max(2, [int]([Environment]::ProcessorCount / 2)) }
    $env:SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH = "$width"
  }
  if ($env:TEST_FILTER) { Invoke-Swift @('test', '-j', "$Jobs", '--filter', $env:TEST_FILTER) } else { Invoke-Swift @('test', '-j', "$Jobs") }
}

# ---- dux for Windows: the app's folder, and its installer
$AppDir = Join-Path $W "DUX$Suffix"
$Dist = Join-Path $W 'dist'
$WixVersion = '5.0.2'

# .NET's SDK (8.0), for the window (Windows\DUX, WinUI 3): `dotnet` on the PATH, or DOTNET names dotnet.exe.
function Find-Dotnet {
  if ($env:DOTNET) { if (Test-Path -LiteralPath $env:DOTNET) { return $env:DOTNET } else { Fail "DOTNET names $($env:DOTNET), which is not there" } }
  $found = Get-Command dotnet.exe -ErrorAction SilentlyContinue
  if (-not $found) { Fail "no .NET SDK: the window is built with it (version 8.0; https://dot.net/v1/dotnet-install.ps1 installs one into a folder of the account, without an administrator; DOTNET may name its dotnet.exe)" }
  $found.Source
}
function AppVersion {
  $project = Get-Content -Raw -LiteralPath (Join-Path $Root 'Windows\DUX\DUX.csproj')
  if ($project -notmatch '<Version>(\d+\.\d+\.\d+)</Version>') { Fail "Windows\DUX\DUX.csproj names no version (a.b.c)" }
  $Matches[1]
}
function InstallerArch([string]$Arch) { if ($Arch -eq 'arm64') { 'arm64' } else { 'x64' } }
function BuildNumber { if ($env:DUX_BUILD) { [int]$env:DUX_BUILD } else { 1 } }

# ---- updates (docs\WINDOWS.md, "Updates"; the feed is described in Windows\DUX\Updates\UpdateFeed.cs)
# A setting of release\release.env (the file the Mac's release reads too), or '' when it has none.
function ReleaseSetting([string]$Name) {
  $found = Select-String -LiteralPath (Join-Path $Root 'release\release.env') -Pattern "^$Name=(.*)$" | Select-Object -First 1
  if ($found) { $found.Matches[0].Groups[1].Value.Trim() } else { '' }
}
function UpdateFeedUrl { if ($env:DUX_UPDATE_FEED) { $env:DUX_UPDATE_FEED } else { ReleaseSetting 'WINDOWS_UPDATE_FEED_URL' } }
function UpdatePublicKey { if ($env:DUX_UPDATE_KEY) { $env:DUX_UPDATE_KEY } else { ReleaseSetting 'WINDOWS_UPDATE_PUBLIC_KEY' } }
# Where the installers of a version are fetched from: the release of its tag.
function UpdateDownloadBase([string]$Version) {
  if ($env:DUX_UPDATE_DOWNLOAD_BASE) { return $env:DUX_UPDATE_DOWNLOAD_BASE }
  $tag = (ReleaseSetting 'RELEASE_TAG_TEMPLATE').Replace('{version}', $Version)
  $template = ReleaseSetting 'PUBLIC_DOWNLOAD_URL_TEMPLATE'
  if (-not $tag -or -not $template.EndsWith('{file}')) { Fail "release\release.env does not say where a release's files are (PUBLIC_DOWNLOAD_URL_TEMPLATE, RELEASE_TAG_TEMPLATE)" }
  $template.Replace('{tag}', $tag).Replace('{version}', $Version).Replace('{file}', '')
}
# The tool that writes, signs and checks the feed (Windows\UpdateFeed), run from its source.
function Invoke-FeedTool([string]$What, [string[]]$Arguments) {
  Run $What (Find-Dotnet) (@('run', '--project', (Join-Path $Root 'Windows\UpdateFeed'), '-c', 'Release', '--') + $Arguments)
}
function Step-TestUpdates {
  Run "the tests of looking for updates" (Find-Dotnet) @('run', '--project', (Join-Path $Root 'Windows\DUX.Tests'), '-c', 'Release')
}

# The app's folder, build\windows\DUX: the window (DUX.exe, with .NET and the Windows App SDK beside it: nothing
# is installed first), the core (DuxCore.dll), the engine, DuckDB's own client for Terminal mode, the model's
# helper, the extensions and what the assistant reads, and Swift's and the C++ runtime. The folder runs as it is.
# DuckDB's own client: the official program of the engine's version for an architecture, signed by DuckDB's
# foundation. Fetched once, checked, unpacked into build\windows\client-<arch>; the path of duckdb.exe.
function Get-Client([string]$Arch) {
  $name = "duckdb-cli-windows-$Arch.tar.gz"
  $archive = Join-Path $Downloads "duckdb-$Ver-$name"
  Fetch "https://install.duckdb.org/v$Ver/$name" $archive
  if ($Ver -eq $DuckDBVersionPinned) { Check $archive ($Pinned[$name]) $name }
  $unpacked = Join-Path $W "client-$Arch"
  if (Test-Path -LiteralPath $unpacked) { Remove-Item -Recurse -Force -LiteralPath $unpacked }
  New-Item -ItemType Directory -Force -Path $unpacked | Out-Null
  $listed = @(& $Tar -tzf $archive)
  $found = @($listed | Where-Object { $_ -eq 'duckdb.exe' -or $_ -eq './duckdb.exe' })
  if ($found.Count -ne 1) { Fail "$name does not contain exactly one duckdb.exe" }
  Run "unpacking duckdb.exe" $Tar @('-xzf', $archive, '-C', $unpacked, $found[0]) | Out-Host
  $client = Join-Path $unpacked 'duckdb.exe'
  $signature = Get-AuthenticodeSignature -LiteralPath $client
  if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch [regex]::Escape("O=$DuckDBSigner")) { Fail "duckdb.exe is not signed by $DuckDBSigner (it says: $($signature.Status), $($signature.SignerCertificate.Subject))" }
  $client
}

# ---- the documentation pack
# build\knowledge\docs.duckdb, what the assistant looks things up in: made here the way the Mac build makes it
# (scripts/build-docs-pack.sh and scripts/build-knowledge-pack.sh, which need a shell and Python; the same steps
# are written out below, and the pack that comes out has the same passages). The documentation's sources are
# github.com/duckdb/duckdb-web at the commit that scripts/build-docs-pack.sh pins (PINNED=, the one place), of
# them only the folder that is read; every page is cut into passages by its headings; DuckDB's own client of the
# engine's version, for this machine, writes the file and its full-text index (with the fts extension that
# `engine` fetched for this machine, else one the client installs into build\knowledge). The file is the same
# for both architectures. Needs git (the Swift Package Manager needs it as well).
$DocsParts = @('sql', 'data', 'guides', 'core_extensions', 'operations_manual', 'connect')
$DocsLicence = 'DuckDB documentation, copyright Stichting DuckDB Foundation, MIT License'
function SqlText([string]$Text) { "'" + $Text.Replace("'", "''") + "'" }
function Ask-Client([string]$Client, [string[]]$Arguments) {
  # (Its error output is not redirected: Windows PowerShell 5.1 would make errors of its own of it.)
  $said = & $Client @Arguments
  if ($LASTEXITCODE -ne 0) { return '' }
  (@($said) -join "`n").Trim()
}
# The index in UTF-16 units of the n-th character (Python, which the Mac's step is written in, counts characters).
function UnitIndex([string]$Text, [int]$Characters) {
  if ($Text -notmatch '[\uD800-\uDBFF]') { return [Math]::Min($Characters, $Text.Length) }
  $index = 0
  for ($n = 0; $n -lt $Characters -and $index -lt $Text.Length; $n++) {
    if ([char]::IsHighSurrogate($Text[$index]) -and $index + 1 -lt $Text.Length) { $index += 2 } else { $index += 1 }
  }
  $index
}
function CharacterCount([string]$Text) { $Text.Length - [regex]::Matches($Text, '[\uD800-\uDBFF][\uDC00-\uDFFF]').Count }
function JsonText([string]$Text) {
  $out = New-Object System.Text.StringBuilder ($Text.Length + 16)
  [void]$out.Append('"')
  foreach ($c in $Text.ToCharArray()) {
    switch ($c) {
      '"' { [void]$out.Append('\"') }
      '\' { [void]$out.Append('\\') }
      "`n" { [void]$out.Append('\n') }
      "`r" { [void]$out.Append('\r') }
      "`t" { [void]$out.Append('\t') }
      default { if ([int]$c -lt 0x20) { [void]$out.Append(('\u{0:x4}' -f [int]$c)) } else { [void]$out.Append($c) } }
    }
  }
  [void]$out.Append('"')
  $out.ToString()
}
function CleanPassage([string]$Text) {
  $t = [regex]::Replace($Text, '\{% link docs/2\.0/([^%]*?)\.md %\}', '/docs/2.0/$1')
  $t = [regex]::Replace($t, '\{%.*?%\}', '')
  $t = [regex]::Replace($t, '\{:[^}]*\}', '')
  [regex]::Replace($t, '<[^>\n]{1,80}>', '')
}
# Every page of the parts that are read, cut into passages by its headings (at most 1,500 characters each), as
# JSON lines: scripts/build-docs-pack.sh, line for line.
function Write-Passages([string]$Base, [string]$Out) {
  $max = 1500
  $ordinal = [System.StringComparer]::Ordinal
  $sink = New-Object System.IO.StreamWriter($Out, $false, (New-Object System.Text.UTF8Encoding($false)))
  $sink.NewLine = "`n"
  $count = 0; $pages = 0
  try {
    foreach ($part in $DocsParts) {
      $top = Join-Path $Base $part
      if (-not (Test-Path -LiteralPath $top)) { continue }
      $folders = @($top) + @(Get-ChildItem -LiteralPath $top -Recurse -Directory | ForEach-Object { $_.FullName })
      $relative = @($folders | ForEach-Object { $_.Substring($Base.Length).TrimStart('\').Replace('\', '/') })
      [Array]::Sort($relative, $ordinal)
      foreach ($folder in $relative) {
        $names = @(Get-ChildItem -LiteralPath (Join-Path $Base $folder) -File | Where-Object { $_.Name.EndsWith('.md') } | ForEach-Object { $_.Name })
        [Array]::Sort($names, $ordinal)
        foreach ($name in $names) {
          $text = [System.IO.File]::ReadAllText((Join-Path (Join-Path $Base $folder) $name), [System.Text.Encoding]::UTF8).Replace("`r`n", "`n").Replace("`r", "`n")
          if ($text.Length -gt 0 -and $text[0] -eq [char]0xFEFF) { $text = $text.Substring(1) }
          $title = $name.Substring(0, $name.Length - 3)
          $front = [regex]::Match($text, '\A---\n(.*?)\n---\n', 'Singleline')
          if ($front.Success) {
            $named = [regex]::Match($front.Groups[1].Value, '^title:\s*(.*)$', 'Multiline')
            if ($named.Success) { $title = $named.Groups[1].Value.Trim().Trim([char[]]@("'", '"')) }
            $text = $text.Substring($front.Length)
          }
          $page = "$folder/" + $name.Substring(0, $name.Length - 3)
          $pages++
          $section = ''; $n = 0
          $lines = New-Object System.Collections.Generic.List[string]
          $inCode = $false
          # (The last round is the flush after the last line.)
          $all = $text.Split("`n")
          for ($i = 0; $i -le $all.Length; $i++) {
            $heading = $null
            if ($i -lt $all.Length) {
              $line = $all[$i]
              if ($line.StartsWith('```')) { $inCode = -not $inCode }
              if (-not $inCode) { $match = [regex]::Match($line, '\A#{2,5}\s+(.*)'); if ($match.Success) { $heading = $match.Groups[1].Value } }
              if ($null -eq $heading) { $lines.Add($line); continue }
            }
            $body = (CleanPassage ($lines -join "`n")).Trim()
            while ($body.Length -gt 0) {
              $piece = $body
              if ((CharacterCount $body) -gt $max) {
                $piece = $body.Substring(0, (UnitIndex $body $max))
                $break = $piece.LastIndexOf("`n`n", [System.StringComparison]::Ordinal)
                if ($break -ge (UnitIndex $piece ([int]($max / 2)))) { $piece = $piece.Substring(0, $break) }
              }
              $n++
              $sink.WriteLine('{"id": ' + (JsonText "$page#$n") + ', "title": ' + (JsonText $title) + ', "section": ' + (JsonText $section) + ', "topic": ' + (JsonText $part) +
                              ', "url": ' + (JsonText "https://duckdb.org/docs/2.0/$page") + ', "body": ' + (JsonText $piece.Trim()) + '}')
              $count++
              $body = $body.Substring($piece.Length).Trim()
            }
            $lines.Clear()
            if ($null -ne $heading) { $section = (CleanPassage $heading).Trim().Trim([char[]]@('`')) }
          }
        }
      }
    }
  } finally { $sink.Close() }
  Say "build-windows: $count passages of $pages pages"
}
function Step-Docs {
  $commit = PinnedIn 'build-docs-pack.sh' 'PINNED'
  if ($commit -notmatch '^[0-9a-f]{40}$') { Fail "scripts/build-docs-pack.sh pins no commit" }
  $knowledge = Join-Path $Root 'build\knowledge'
  $pack = Join-Path $knowledge 'docs.duckdb'
  New-Item -ItemType Directory -Force -Path $knowledge | Out-Null
  $client = Get-Client (Get-HostArch)
  # (The client reads no startup file of the account's.)
  $noInit = Join-Path $knowledge 'no-init.sql'
  WriteText $noInit ''
  if ((Test-Path -LiteralPath $pack) -and ((Get-Item -LiteralPath $pack).Length -gt 0)) {
    $version = Ask-Client $client @('-readonly', '-noheader', '-list', '-init', $noInit, $pack, '-c', "SELECT value FROM pack_info WHERE key = 'duckdb_version'")
    $source = Ask-Client $client @('-readonly', '-noheader', '-list', '-init', $noInit, $pack, '-c', "SELECT value FROM pack_info WHERE key = 'source'")
    if ($version -eq $Ver -and $source.Contains($commit)) { Say "build-windows: the documentation pack of $($commit.Substring(0, 12)), written by DuckDB $Ver, is there"; return }
  }
  if (-not (Have 'git.exe')) { Fail "git not found: the documentation's sources are fetched with it (https://git-scm.com/download/win, or winget install Git.Git)" }
  $sources = Join-Path $knowledge 'duckdb-web'
  $at = ''
  if (Test-Path -LiteralPath (Join-Path $sources '.git')) { $at = (@(& git.exe -c core.hooksPath=NUL -C $sources rev-parse HEAD) -join '').Trim() }
  if ($at -ne $commit) {
    if (Test-Path -LiteralPath $sources) { Remove-Item -Recurse -Force -LiteralPath $sources }
    New-Item -ItemType Directory -Force -Path $sources | Out-Null
    # One commit, and of it only the folder that is read (the repository is large; this is a few megabytes). The
    # files as they are in the repository: no line ends are changed.
    Say "build-windows: https://github.com/duckdb/duckdb-web at $commit (docs/2.0)"
    Run "git init" 'git.exe' @('-c', 'core.hooksPath=NUL', '-C', $sources, 'init', '-q')
    Run "git remote add" 'git.exe' @('-C', $sources, 'remote', 'add', 'origin', 'https://github.com/duckdb/duckdb-web.git')
    Run "git config" 'git.exe' @('-C', $sources, 'config', 'core.autocrlf', 'false')
    Run "git sparse-checkout" 'git.exe' @('-C', $sources, 'sparse-checkout', 'set', '--cone', 'docs/2.0')
    Run "fetching the documentation's sources at $commit" 'git.exe' @('-c', 'core.hooksPath=NUL', '-C', $sources, 'fetch', '-q', '--depth', '1', '--filter=blob:none', 'origin', $commit)
    Run "git checkout" 'git.exe' @('-c', 'core.hooksPath=NUL', '-c', 'advice.detachedHead=false', '-C', $sources, 'checkout', '-q', 'FETCH_HEAD')
  }
  $base = Join-Path $sources 'docs\2.0'
  if (-not (Test-Path -LiteralPath $base)) { Fail "$sources has no docs\2.0" }
  $passages = Join-Path $knowledge 'passages'
  if (Test-Path -LiteralPath $passages) { Remove-Item -Recurse -Force -LiteralPath $passages }
  New-Item -ItemType Directory -Force -Path $passages | Out-Null
  Write-Passages $base (Join-Path $passages 'docs.jsonl')

  # The DuckDB file with its full-text index: scripts/build-knowledge-pack.sh, statement for statement.
  $version = Ask-Client $client @('-noheader', '-list', '-init', $noInit, '-c', "SELECT ltrim(version(), 'v')")
  if ($version -ne $Ver) { Fail "DuckDB's client says it is '$version', the engine is $Ver" }
  $hostExtensions = Join-Path $Root "build\duckdb\$Ver\extensions"
  $fts = if (Test-Path -LiteralPath $hostExtensions) { "SET extension_directory = $(SqlText $hostExtensions.Replace('\', '/'));" }
         else { "SET extension_directory = $(SqlText (Join-Path $knowledge 'extensions').Replace('\', '/'));`nINSTALL fts;" }
  foreach ($stale in @($pack, "$pack.wal")) { if (Test-Path -LiteralPath $stale) { Remove-Item -Force -LiteralPath $stale } }
  $sql = @"
CREATE TABLE pack_info (key VARCHAR, value VARCHAR);
CREATE TABLE passages (ord INTEGER, id VARCHAR, title VARCHAR, section VARCHAR, topic VARCHAR, url VARCHAR, body VARCHAR);
INSERT INTO pack_info VALUES ('format', '1'), ('duckdb_version', $(SqlText $version)), ('built_at', $(SqlText ([DateTime]::UtcNow.ToString('yyyy-MM-dd')))),
    ('source', $(SqlText "github.com/duckdb/duckdb-web docs/2.0 at $commit")), ('licence', $(SqlText $DocsLicence));
INSERT INTO passages
    SELECT (row_number() OVER ())::INTEGER - 1, id, title, coalesce(section, ''), coalesce(topic, ''), coalesce(url, ''), body
    FROM read_json($(SqlText ($passages.Replace('\', '/') + '/*.jsonl')), format = 'newline_delimited',
                   columns = {'id': 'VARCHAR', 'title': 'VARCHAR', 'section': 'VARCHAR', 'topic': 'VARCHAR', 'url': 'VARCHAR', 'body': 'VARCHAR'});
$fts
LOAD fts;
PRAGMA create_fts_index('passages', 'id', 'title', 'section', 'body', stemmer = 'english', overwrite = 1);
CHECKPOINT;
"@
  $script = Join-Path $knowledge 'pack.sql'
  WriteText $script $sql
  Run "writing the documentation pack" $client @($pack, '-init', $noInit, '-bail', '-c', ".read $($script.Replace('\', '/'))")
  $duplicates = Ask-Client $client @('-readonly', '-noheader', '-list', '-init', $noInit, $pack, '-c', 'SELECT count(*) - count(DISTINCT id) FROM passages')
  if ($duplicates -ne '0') { Remove-Item -Force -LiteralPath $pack; Fail "the documentation pack: '$duplicates' passages share an id with another" }
  Say "  -> $pack ($([int]((Get-Item -LiteralPath $pack).Length / 1MB)) MB, DuckDB $version)"
}

# ---- the sample data of the start page
# build\demo\penguins: penguins.parquet, penguins_raw.parquet, NOTICE.md and source.json (the URLs, the sums of what
# they served and of what was made, the DuckDB version), as scripts/build-demo-data.sh makes them on a Mac. What is
# fetched and what it must be is read from that script (COMMIT=, SUM_PENGUINS=, SUM_RAW=); scripts/build-inputs.lock
# lists the same two files. The folder is the same for both architectures.
function Step-Demo {
  $commit = (PinnedIn 'build-demo-data.sh' 'COMMIT').Trim('"')
  $sums = [ordered]@{ 'penguins.csv' = (PinnedIn 'build-demo-data.sh' 'SUM_PENGUINS').Trim('"'); 'penguins_raw.csv' = (PinnedIn 'build-demo-data.sh' 'SUM_RAW').Trim('"') }
  if ($commit -notmatch '^[0-9a-f]{40}$') { Fail "scripts/build-demo-data.sh pins no commit" }
  $base = "https://raw.githubusercontent.com/allisonhorst/palmerpenguins/$commit/inst/extdata"
  $out = Join-Path $Root 'build\demo\penguins'
  $record = Join-Path $out 'source.json'
  if (Test-Path -LiteralPath $record) {
    $made = Get-Content -Raw -LiteralPath $record | ConvertFrom-Json
    $whole = @($made.files | Where-Object { (Test-Path -LiteralPath (Join-Path $out $_.name)) -and (Sha256 (Join-Path $out $_.name)) -eq $_.sha256 }).Count -eq 2
    if ($made.commit -eq $commit -and $made.duckdb -eq "v$Ver" -and $whole) { Say "build-windows: the sample data of $($commit.Substring(0, 12)), written by DuckDB $Ver, is there"; return }
  }
  $work = Join-Path $W 'demo'
  if (Test-Path -LiteralPath $work) { Remove-Item -Recurse -Force -LiteralPath $work }
  New-Item -ItemType Directory -Force -Path (Join-Path $work 'out') | Out-Null
  foreach ($name in $sums.Keys) {
    $file = Join-Path $Downloads "palmerpenguins-$($commit.Substring(0, 12))-$name"
    Fetch "$base/$name" $file
    Check $file $sums[$name] $name
    Copy-Item -LiteralPath $file -Destination (Join-Path $work $name)
  }
  $client = Get-Client (Get-HostArch)
  # (The client reads no startup file of the account's.)
  $noInit = Join-Path $work 'no-init.sql'
  WriteText $noInit ''
  $in = $work.Replace('\', '/')
  $sql = @"
COPY (
  SELECT * FROM read_csv($(SqlText "$in/penguins.csv"), header = true, nullstr = 'NA',
    columns = {'species': 'VARCHAR', 'island': 'VARCHAR', 'bill_length_mm': 'DOUBLE', 'bill_depth_mm': 'DOUBLE',
               'flipper_length_mm': 'INTEGER', 'body_mass_g': 'INTEGER', 'sex': 'VARCHAR', 'year': 'INTEGER'})
) TO $(SqlText "$in/out/penguins.parquet") (FORMAT parquet, COMPRESSION zstd);
COPY (
  SELECT * FROM read_csv($(SqlText "$in/penguins_raw.csv"), header = true, nullstr = 'NA',
    columns = {'study_name': 'VARCHAR', 'sample_number': 'INTEGER', 'species': 'VARCHAR', 'region': 'VARCHAR', 'island': 'VARCHAR',
               'stage': 'VARCHAR', 'individual_id': 'VARCHAR', 'clutch_completion': 'VARCHAR', 'date_egg': 'DATE',
               'culmen_length_mm': 'DOUBLE', 'culmen_depth_mm': 'DOUBLE', 'flipper_length_mm': 'INTEGER', 'body_mass_g': 'INTEGER',
               'sex': 'VARCHAR', 'delta_15_n': 'DOUBLE', 'delta_13_c': 'DOUBLE', 'comments': 'VARCHAR'})
) TO $(SqlText "$in/out/penguins_raw.parquet") (FORMAT parquet, COMPRESSION zstd);
"@
  $script = Join-Path $work 'demo.sql'
  WriteText $script $sql
  Run "writing the sample data" $client @(':memory:', '-init', $noInit, '-bail', '-c', ".read $($script.Replace('\', '/'))")
  $files = @()
  foreach ($name in @('penguins.parquet', 'penguins_raw.parquet')) {
    $made = Join-Path $work "out\$name"
    $rows = Ask-Client $client @('-noheader', '-list', '-init', $noInit, ':memory:', '-c', "SELECT count(*) FROM $(SqlText $made.Replace('\', '/'))")
    if ($rows -ne '344') { Fail "$name does not have 344 rows (it has '$rows')" }
    $files += [ordered]@{ name = $name; rows = 344; bytes = (Get-Item -LiteralPath $made).Length; sha256 = (Sha256 $made) }
  }
  Copy-Item -LiteralPath (Join-Path $Root 'ThirdParty\palmerpenguins\NOTICE.md') -Destination (Join-Path $work 'out')
  $version = Ask-Client $client @('-noheader', '-list', '-init', $noInit, ':memory:', '-c', 'SELECT version()')
  $source = [ordered]@{
    name = 'palmerpenguins'; version = '0.1.0'; commit = $commit; licence = 'CC0-1.0'; duckdb = $version
    sources = @($sums.Keys | ForEach-Object { [ordered]@{ url = "$base/$_"; sha256 = $sums[$_] } })
    files = $files
  }
  WriteText (Join-Path $work 'out\source.json') (($source | ConvertTo-Json -Depth 5) + "`n")
  if (Test-Path -LiteralPath $out) { Remove-Item -Recurse -Force -LiteralPath $out }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $out) | Out-Null
  Move-Item -LiteralPath (Join-Path $work 'out') -Destination $out
  Say "  -> $out"
}

# ---- the world map of the geometry panel
# build\map: world.duxmap, NOTICE.md and source.json (the URLs, the sums of what they served and of what was made),
# as scripts/build-map-data.sh makes them on a Mac, to the byte. What is fetched and what it must be is read from that
# script: BASE_URL=, the lines "<theme> <archive> <SHA-256>", INFO= (the line the file carries about itself) and
# MAP_SUM=, the sum of the file that comes out; scripts/build-inputs.lock lists the same seven archives. The file is
# the same for both architectures, and so is the program that makes it: dux-map-build is built for this machine
# also when the app is built for the other one.
function MapPins {
  $script = Join-Path $Root 'scripts\build-map-data.sh'
  $archives = @(Select-String -LiteralPath $script -CaseSensitive -Pattern '^(cultural|physical) (\S+) ([0-9a-f]{64})$' | ForEach-Object {
    [ordered]@{ theme = $_.Matches[0].Groups[1].Value; name = $_.Matches[0].Groups[2].Value; sha256 = $_.Matches[0].Groups[3].Value } })
  $info = Select-String -LiteralPath $script -Pattern '^INFO="([^"]+)"$' | Select-Object -First 1
  $pins = @{ base = (PinnedIn 'build-map-data.sh' 'BASE_URL').Trim('"'); sum = (PinnedIn 'build-map-data.sh' 'MAP_SUM').Trim('"'); archives = $archives; info = if ($info) { $info.Matches[0].Groups[1].Value } else { '' } }
  if ($archives.Count -eq 0 -or $pins.base -notmatch '^https://' -or $pins.sum -notmatch '^[0-9a-f]{64}$' -or -not $pins.info) { Fail "scripts/build-map-data.sh does not pin the world map's archives, its sum and its line" }
  $pins
}
# Whether the map in build\map is the one of the pinned archives: its record names their sums, and the file has the pinned sum.
function MapIsThere($Pins) {
  $file = Join-Path $Root 'build\map\world.duxmap'
  $record = Join-Path $Root 'build\map\source.json'
  if (-not ((Test-Path -LiteralPath $file) -and (Test-Path -LiteralPath $record))) { return $false }
  try { $recorded = (@((Get-Content -Raw -LiteralPath $record | ConvertFrom-Json).sources | ForEach-Object { $_.sha256 } | Sort-Object)) -join ' ' } catch { return $false }
  $pinned = (@($Pins.archives | ForEach-Object { $_.sha256 } | Sort-Object)) -join ' '
  ($recorded -eq $pinned) -and ((Sha256 $file) -eq $Pins.sum)
}
function Step-Map {
  $pins = MapPins
  $out = Join-Path $Root 'build\map'
  if (MapIsThere $pins) { Say "build-windows: the world map of the pinned archives is there ($($pins.sum.Substring(0, 12)))"; return }
  if (-not (Have 'swift')) { Fail "no Swift toolchain on the PATH (scripts\build-windows.ps1 toolchain)" }
  $work = Join-Path $W 'map'
  if (Test-Path -LiteralPath $work) { Remove-Item -Recurse -Force -LiteralPath $work }
  New-Item -ItemType Directory -Force -Path (Join-Path $work 'unpacked'), (Join-Path $work 'out') | Out-Null
  $sources = @()
  foreach ($archive in $pins.archives) {
    $name = $archive.name
    $url = "$($pins.base)/$($archive.theme)/$name.zip"
    $file = Join-Path $Downloads "natural-earth-$($archive.sha256.Substring(0, 12))-$name.zip"
    Fetch $url $file
    Check $file $archive.sha256 "$name.zip"
    # Each archive into a folder of its own, and of it only what is read: the shapes, their table and the version.
    $folder = Join-Path $work "unpacked\$name"
    New-Item -ItemType Directory -Force -Path $folder | Out-Null
    $listed = @(& $Tar -tf $file)
    foreach ($member in @("$name.shp", "$name.dbf")) { if ($listed -notcontains $member) { Fail "$name.zip does not contain $member" } }
    $members = @(@("$name.shp", "$name.dbf", "$name.VERSION.txt") | Where-Object { $listed -contains $_ })
    Run "unpacking $name.zip" $Tar (@('-xf', $file, '-C', $folder) + $members)
    $versionFile = Join-Path $folder "$name.VERSION.txt"
    $version = if (Test-Path -LiteralPath $versionFile) { (Get-Content -Raw -LiteralPath $versionFile) -replace '\s', '' } else { '' }
    $sources += "{`"url`": `"$url`", `"sha256`": `"$($archive.sha256)`", `"version`": `"$version`"}"
  }
  # The builder, for this machine whatever the app is built for (it needs no engine).
  Say "build-windows: swift build -c release --product dux-map-build"
  $engineDir = $env:DUCKDB_ENGINE_DIR
  $env:DUCKDB_ENGINE_DIR = $null
  Push-Location $Root
  try {
    & swift.exe build -c release --product dux-map-build -j "$Jobs"
    if ($LASTEXITCODE -ne 0) { Fail "swift build --product dux-map-build failed (status $LASTEXITCODE)" }
    $bin = (& swift.exe build -c release --show-bin-path | Select-Object -Last 1).Trim()
  } finally {
    Pop-Location
    $env:DUCKDB_ENGINE_DIR = $engineDir
  }
  $tool = Join-Path $bin 'dux-map-build.exe'
  if (-not (Test-Path -LiteralPath $tool)) { Fail "swift build produced no dux-map-build.exe" }
  $made = Join-Path $work 'out\world.duxmap'
  Run "building the world map" $tool @((Join-Path $work 'unpacked'), $made, '--info', $pins.info)
  $sum = Sha256 $made
  if ($sum -ne $pins.sum) { Fail "world.duxmap is not the file that was pinned (SHA-256 $sum, expected $($pins.sum)): the builder or its input changed" }
  Copy-Item -LiteralPath (Join-Path $Root 'ThirdParty\natural-earth\NOTICE.md') -Destination (Join-Path $work 'out')
  # (The record as the Mac build writes it, letter for letter.)
  $record = "{`n  `"name`": `"natural-earth`",`n  `"scale`": `"1:10m`",`n  `"licence`": `"public domain`",`n  `"sources`": [`n    " + ($sources -join ",`n    ") + "`n  ],`n  `"files`": [`n" +
            "    {`"name`": `"world.duxmap`", `"bytes`": $((Get-Item -LiteralPath $made).Length), `"sha256`": `"$sum`"}`n  ]`n}`n"
  WriteText (Join-Path $work 'out\source.json') $record
  if (Test-Path -LiteralPath $out) { Remove-Item -Recurse -Force -LiteralPath $out }
  Move-Item -LiteralPath (Join-Path $work 'out') -Destination $out
  Remove-Item -Recurse -Force -LiteralPath $work
  Say "  -> $out"
}

function Step-App {
  $arch = Get-Arch
  $dotnet = Find-Dotnet
  Say "build-windows: swift build -c release --product DuxCore"
  Invoke-Swift @('build', '-c', 'release', '--product', 'DuxCore', '-j', "$Jobs")
  Push-Location $Root
  try { $bin = (& swift.exe build @SwiftTarget -c release --show-bin-path | Select-Object -Last 1).Trim() } finally { Pop-Location }
  $core = Join-Path $bin 'DuxCore.dll'
  if (-not (Test-Path -LiteralPath $core)) { Fail "swift build produced no DuxCore.dll" }

  $rid = "win-$(InstallerArch $arch)"
  # What the window is built with (Windows\DUX\DUX.csproj reads them from the environment): the number of the
  # build, and where it looks for updates and the key it checks them against. Neither is a secret.
  $env:DUX_BUILD = "$(BuildNumber)"
  $env:DUX_UPDATE_FEED = UpdateFeedUrl
  $env:DUX_UPDATE_KEY = UpdatePublicKey
  if ($env:DUX_UPDATE_FEED -and $env:DUX_UPDATE_KEY) { Say "build-windows: the app looks for updates at $($env:DUX_UPDATE_FEED)" }
  else { Say "build-windows: **** no update key (WINDOWS_UPDATE_PUBLIC_KEY in release\release.env, or DUX_UPDATE_KEY): this app does not update itself ****" }
  $published = Join-Path $W 'dux-window'
  if (Test-Path -LiteralPath $published) { Remove-Item -Recurse -Force -LiteralPath $published }
  Run "the window (dotnet publish)" $dotnet @('publish', (Join-Path $Root 'Windows\DUX\DUX.csproj'), '-c', 'Release', '-p:RestoreLockedMode=true', "-p:Platform=$(InstallerArch $arch)", '-r', $rid, '--self-contained', 'true', '-o', $published, '-nologo', '-v:q')
  if (-not (Test-Path -LiteralPath (Join-Path $published 'DUX.exe'))) { Fail "dotnet publish produced no DUX.exe" }

  if (Test-Path -LiteralPath $AppDir) { Remove-Item -Recurse -Force -LiteralPath $AppDir }
  New-Item -ItemType Directory -Force -Path (Join-Path $AppDir 'Assistant') | Out-Null
  Copy-Item -Recurse -Force -Path (Join-Path $published '*') -Destination $AppDir
  Get-ChildItem -LiteralPath $AppDir -Recurse -Filter '*.pdb' | Remove-Item -Force
  Copy-Item -LiteralPath $core -Destination $AppDir
  Copy-Item -LiteralPath (Join-Path $EngineLink 'lib\duckdb.dll') -Destination $AppDir
  Copy-Item -LiteralPath (Join-Path $EngineLink 'source.json') -Destination (Join-Path $AppDir 'engine-source.json')

  # DuckDB's own client, for Terminal mode.
  $client = Get-Client $arch
  Copy-Item -LiteralPath $client -Destination $AppDir

  if (Test-Path -LiteralPath $ExtensionsDir) { Copy-Item -Recurse -LiteralPath $ExtensionsDir -Destination (Join-Path $AppDir 'extensions') }
  else { Say "note: no extensions in $ExtensionsDir (scripts\build-windows.ps1 engine): no remote files, and the documentation is searched without its index" }
  Copy-Item -LiteralPath (Join-Path $Root 'Resources\Assistant\duckdb-cheatsheet.md') -Destination (Join-Path $AppDir 'Assistant')
  Step-Docs
  Copy-Item -LiteralPath (Join-Path $Root 'build\knowledge\docs.duckdb') -Destination (Join-Path $AppDir 'Assistant')
  # The sample data of Ask's start page: where the core looks for it (Demo\penguins beside the program).
  Step-Demo
  New-Item -ItemType Directory -Force -Path (Join-Path $AppDir 'Demo') | Out-Null
  Copy-Item -Recurse -LiteralPath (Join-Path $Root 'build\demo\penguins') -Destination (Join-Path $AppDir 'Demo\penguins')
  # The world map of the geometry panel: where the window looks for it (Map\world.duxmap beside the program).
  Step-Map
  New-Item -ItemType Directory -Force -Path (Join-Path $AppDir 'Map') | Out-Null
  foreach ($name in @('world.duxmap', 'source.json')) { Copy-Item -LiteralPath (Join-Path $Root "build\map\$name") -Destination (Join-Path $AppDir 'Map') }
  # The built-in help's pages for Windows (Help), and the licences of what others made (Licenses), which About
  # shows: the names are the ones Workbench's AboutOutline gives.
  New-Item -ItemType Directory -Force -Path (Join-Path $AppDir 'Help'), (Join-Path $AppDir 'Licenses') | Out-Null
  Copy-Item -Path (Join-Path $Root 'Resources\Help\windows\*.md') -Destination (Join-Path $AppDir 'Help')
  $licences = @{ 'duckdb\LICENSE.txt' = 'duckdb-LICENSE.txt'; 'llama.cpp\LICENSE' = 'llama.cpp-LICENSE.txt'; 'swiftterm\LICENSE' = 'swiftterm-LICENSE.txt'
                 'vega\vega-LICENSE.txt' = 'vega-LICENSE.txt'; 'vega\vega-lite-LICENSE.txt' = 'vega-lite-LICENSE.txt'; 'vega\d3-LICENSES.txt' = 'd3-LICENSES.txt'
                 'duckdb-docs\NOTICE.md' = 'duckdb-docs-NOTICE.md'; 'palmerpenguins\NOTICE.md' = 'palmerpenguins-NOTICE.md'
                 'natural-earth\NOTICE.md' = 'natural-earth-NOTICE.md' }
  foreach ($from in $licences.Keys) { Copy-Item -LiteralPath (Join-Path $Root "ThirdParty\$from") -Destination (Join-Path $AppDir "Licenses\$($licences[$from])") }
  $helper = LlamaOut $arch
  if (Test-Path -LiteralPath (Join-Path $helper 'llama-server.exe')) {
    Get-ChildItem -LiteralPath $helper -File | Where-Object { $_.Extension -in @('.exe', '.dll') } | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $AppDir }
    Copy-Item -LiteralPath (Join-Path $helper 'source.json') -Destination (Join-Path $AppDir 'llama-source.json')
  } else {
    Say "note: no llama-server.exe in $helper (scripts\build-windows.ps1 llama): the app is built without Ask"
  }
  Copy-Runtime $AppDir $arch
  $size = [int]((Get-ChildItem -LiteralPath $AppDir -Recurse -File | Measure-Object Length -Sum).Sum / 1MB)
  Say "  -> $(Join-Path $AppDir 'DUX.exe') (the folder: $size MB)"
}

# The installer of the app's folder: build\windows\dist\dux-<version>-windows-<x64|arm64>.msi, the same file
# under the name that does not change with the version (dux-windows-<arch>.msi, for a link that always gives the
# latest), and dux-update-windows.json, which says what the latest is. Not signed: signing is a step of its own,
# with a certificate this script never sees. WiX ($WixVersion) is fetched as a tool of .NET into build\windows\tools.
function Step-Installer {
  $arch = InstallerArch (Get-Arch)
  $dotnet = Find-Dotnet
  if (-not (Test-Path -LiteralPath (Join-Path $AppDir 'DUX.exe'))) { Fail "no app in $AppDir (scripts\build-windows.ps1 app)" }
  # (A tool of .NET finds .NET by DOTNET_ROOT when it is not installed for the machine.)
  if (-not $env:DOTNET_ROOT) { $env:DOTNET_ROOT = Split-Path -Parent $dotnet }
  $tools = Join-Path $W 'tools'
  $wix = Join-Path $tools 'wix.exe'
  if (-not (Test-Path -LiteralPath $wix)) { Run "fetching WiX $WixVersion" $dotnet @('tool', 'install', 'wix', '--version', $WixVersion, '--tool-path', $tools) }
  $version = AppVersion
  $build = BuildNumber
  # The installer's version is the program's: an update is compared with what the program says it is.
  $program = [Reflection.AssemblyName]::GetAssemblyName((Join-Path $AppDir 'DUX.dll')).Version.ToString()
  if ($program -ne "$version.$build") { Fail "the app in $AppDir is $program, the installer would be $version.$build (give `app` and `installer` the same DUX_BUILD)" }
  New-Item -ItemType Directory -Force -Path $Dist | Out-Null
  $name = "dux-$version-windows-$arch.msi"
  $msi = Join-Path $Dist $name
  if (Test-Path -LiteralPath $msi) { Remove-Item -Force -LiteralPath $msi }
  $before = AppHashes
  Run "the installer (wix build)" $wix @('build', (Join-Path $Root 'Windows\Installer\DUX.wxs'), '-arch', $arch, '-d', "AppDir=$AppDir", '-d', "Version=$version.$build", '-d', "AppVersion=$version", '-d', "Arch=$arch",
                                        '-pdbtype', 'none', '-intermediatefolder', (Join-Path $W 'wix'), '-o', $msi)
  if (-not (Test-Path -LiteralPath $msi)) { Fail "wix build produced no $name" }
  Say "  -> $msi ($([int]((Get-Item -LiteralPath $msi).Length / 1MB)) MB)"
  # Making the installer reads the app's folder and must leave it as it was: files that were signed stay the signed ones.
  $after = AppHashes
  if ($after -ne $before) { Fail "the app's folder changed while the installer was made" }
  Step-Feed
}

# One line for every file of the app's folder, with its SHA-256: to see that a step left the folder alone.
function AppHashes {
  (Get-ChildItem -LiteralPath $AppDir -Recurse -File | Sort-Object FullName | ForEach-Object { (Sha256 $_.FullName) + ' ' + $_.FullName.Substring($AppDir.Length) }) -join "`n"
}

# What goes onto a release beside the installers, made anew from the installers that are in build\windows\dist
# (after they were signed too): each one's copy under the name that does not change with the version, and
# dux-update-windows.json, which names the installer of each architecture with its size and SHA-256.
#
# The feed is what an installed app asks for updates, and an app takes it only when it is signed with the key
# the app was built with (Windows\DUX\Updates\UpdateFeed.cs). With DUX_UPDATE_SIGNING_KEY in the environment the
# feed is written and signed by the feed tool, which then reads it back the way an app does, with the public
# key: a feed the apps would refuse is not written. Without the key the feed is written as it was before there
# were updates, unsigned: it lists the files, and no app takes it for an update.
function Step-Feed {
  $version = AppVersion
  $build = BuildNumber
  $installers = [ordered]@{}
  $files = @()
  $signers = @()
  foreach ($arch in @('x64', 'arm64')) {
    $name = "dux-$version-windows-$arch.msi"
    $msi = Join-Path $Dist $name
    if (-not (Test-Path -LiteralPath $msi)) { continue }
    Copy-Item -Force -LiteralPath $msi -Destination (Join-Path $Dist "dux-windows-$arch.msi")
    $signature = Get-AuthenticodeSignature -LiteralPath $msi
    $signer = if ($signature.Status -eq 'Valid') { $signature.SignerCertificate.Subject } else { '' }
    $installers[$arch] = [ordered]@{ file = $name; sha256 = (Sha256 $msi); size = (Get-Item -LiteralPath $msi).Length; signer = $signer }
    $files += @('--installer', "$arch=$msi")
    $signers += "$arch=$signer"
    Say "  -> ${name}: sha256 $(Sha256 $msi), $(if ($signer) { "signed by $signer" } else { 'NOT SIGNED' })"
  }
  if ($installers.Count -eq 0) { Fail "no installer in $Dist (scripts\build-windows.ps1 installer)" }
  $feedFile = Join-Path $Dist 'dux-update-windows.json'
  if (Test-Path -LiteralPath $feedFile) { Remove-Item -Force -LiteralPath $feedFile }
  if (-not $env:DUX_UPDATE_SIGNING_KEY) {
    WriteText $feedFile ((ConvertTo-Json -Depth 4 ([ordered]@{ schema = 1; app = 'DUX'; version = "$version.$build"; app_version = $version; build = $build; tag = "v$version"; installers = $installers })) + "`n")
    Say "build-windows: **** THE FEED IS NOT SIGNED: no signing key (DUX_UPDATE_SIGNING_KEY). No installed app takes it for an update. ****"
    Say "  -> $feedFile ($($installers.Keys -join ', '))"
    return
  }
  $key = UpdatePublicKey
  if (-not $key) { Fail "a signing key is given (DUX_UPDATE_SIGNING_KEY) but no public key (WINDOWS_UPDATE_PUBLIC_KEY in release\release.env, or DUX_UPDATE_KEY): no app could check the feed" }
  $notes = if ($env:DUX_NOTES) { $env:DUX_NOTES } else { Join-Path $Root "release\notes\$version.md" }
  if (-not (Test-Path -LiteralPath $notes)) {
    $notes = Join-Path $W 'feed-notes.txt'
    WriteText $notes "dux $version for Windows.`n"
  }
  $signerList = Join-Path $W 'feed-signers.txt'
  WriteText $signerList (($signers -join "`n") + "`n")
  Invoke-FeedTool 'writing and signing the feed' (@('write', '--version', $version, '--build', "$build", '--tag', "v$version", '--notes', $notes,
    '--url-base', (UpdateDownloadBase $version), '--public-key', $key, '--signers', $signerList, '--out', $feedFile) + $files)
  Say "  -> $feedFile ($($installers.Keys -join ', ')), signed"
}

# ---- signing
# Signing is not done by this script: it has no certificate and is given none. It says which files need a
# signature, hands them to a signer when one is named, and checks afterwards.
#
#   sign-list        writes build\windows\sign-files-<x64|arm64>.txt: every program and library of the app's folder
#                    that carries no valid signature, one full path a line. Those are ours (DUX.exe, DUX.dll,
#                    DuxCore.dll, llama-server.exe, which is built here) and whatever of others arrived unsigned.
#                    A file that its publisher signed is never in the list, and is never signed again.
#   sign-app         sign-list; then, when DUX_SIGNER names a program, runs it with the list's path as its one
#                    argument, and checks that every program and library of the folder is signed now. Without
#                    DUX_SIGNER it says, loudly, that the app is not signed, and goes on
#   sign-installer   the same for the installers in build\windows\dist (DUX_SIGNER gets a list of them), then makes
#                    the copies under the fixed names and the feed anew
#   verify-signed    fails unless every program and library of the app's folder and every installer carries a valid
#                    signature with a time stamp. For a build that is to be released
# (A function's list of none is nothing at all to the one that called it, and of one is that one: whoever counts the
# result puts it into @( ) first. The script is strict about a count of nothing.)
function UnsignedOf([string[]]$Files) { @($Files | Where-Object { (Get-AuthenticodeSignature -LiteralPath $_).Status -ne 'Valid' }) }
function AppBinaries { @(Get-ChildItem -LiteralPath $AppDir -Recurse -File | Where-Object { $_.Extension -in @('.exe', '.dll') } | ForEach-Object { $_.FullName }) }
function SignListFile { Join-Path $W "sign-files-$(InstallerArch (Get-Arch)).txt" }
function Step-SignList {
  if (-not (Test-Path -LiteralPath (Join-Path $AppDir 'DUX.exe'))) { Fail "no app in $AppDir (scripts\build-windows.ps1 app)" }
  $all = @(AppBinaries)
  $unsigned = @(UnsignedOf $all)
  $byPublisher = $all | Where-Object { $unsigned -notcontains $_ } | Group-Object { ((Get-AuthenticodeSignature -LiteralPath $_).SignerCertificate.Subject -split ',')[0] }
  foreach ($group in $byPublisher) { Say "build-windows: $($group.Count) files signed by $($group.Name): left alone" }
  WriteText (SignListFile) (($unsigned -join "`r`n") + "`r`n")
  Say "build-windows: $($unsigned.Count) files to sign -> $(SignListFile)"
  foreach ($file in $unsigned) { Say "    $($file.Substring($AppDir.Length + 1))" }
}
function Invoke-Signer([string]$List, [string]$What) {
  if (-not $env:DUX_SIGNER) {
    Say "build-windows: **** NOT SIGNED: $What. No signer is named (DUX_SIGNER). Windows will warn whoever opens it. ****"
    return $false
  }
  & $env:DUX_SIGNER $List
  if ($LASTEXITCODE -ne 0) { Fail "the signer ($($env:DUX_SIGNER)) failed (status $LASTEXITCODE)" }
  $true
}
function Step-SignApp {
  Step-SignList
  if (Invoke-Signer (SignListFile) "the app in $AppDir") {
    $left = @(UnsignedOf (AppBinaries))
    if ($left.Count -gt 0) { Fail "not signed after signing: $($left -join ', ')" }
    Say "build-windows: every program and library in $AppDir is signed"
  }
}
function Installers { @(Get-ChildItem -LiteralPath $Dist -Filter "dux-$(AppVersion)-windows-*.msi" -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) }
function Step-SignInstaller {
  $unsigned = @(UnsignedOf (Installers))
  $list = Join-Path $W 'sign-installers.txt'
  WriteText $list (($unsigned -join "`r`n") + "`r`n")
  if ($unsigned.Count -gt 0 -and (Invoke-Signer $list "the installers in $Dist")) {
    $left = @(UnsignedOf (Installers))
    if ($left.Count -gt 0) { Fail "not signed after signing: $($left -join ', ')" }
  }
  Step-Feed
}
function Step-VerifySigned {
  $bad = @()
  $installers = @(Installers)
  foreach ($file in (@(AppBinaries) + $installers)) {
    $signature = Get-AuthenticodeSignature -LiteralPath $file
    if ($signature.Status -ne 'Valid') { $bad += "$file ($($signature.Status))" }
    elseif (-not $signature.TimeStamperCertificate) { $bad += "$file (no time stamp)" }
  }
  if ($bad.Count -gt 0) { Fail "not signed as a release must be:`n  $($bad -join "`n  ")" }
  # The feed: with a key in the apps, a release has a feed that is signed with it and describes these installers.
  $key = UpdatePublicKey
  $feedFile = Join-Path $Dist 'dux-update-windows.json'
  # (Before the installers are made there is no feed to check: the app's folder alone was asked about.)
  if ($installers.Count -eq 0) { }
  elseif ($key) { Invoke-FeedTool "checking the feed's signature" @('verify', '--public-key', $key, $feedFile, $Dist) }
  else { Say "build-windows: **** no update key (WINDOWS_UPDATE_PUBLIC_KEY in release\release.env): the feed is not signed, and these apps do not update themselves ****" }
  $ours = (Get-AuthenticodeSignature -LiteralPath (Join-Path $AppDir 'DUX.exe')).SignerCertificate.Subject
  Say "build-windows: everything in $AppDir and every installer in $Dist is signed and time-stamped; DUX.exe by $ours"
}

if ($env:OS -ne 'Windows_NT') { Fail "this is the Windows build (on a Mac: scripts/fetch-duckdb.sh, scripts/build-llama.sh, swift build; on Linux: scripts/build-linux.sh)" }
foreach ($tool in @($Curl, $Tar)) {
  if (-not (Test-Path -LiteralPath $tool)) { Fail "$tool not found (Windows 10 1803 and later have it)" }
}
New-Item -ItemType Directory -Force -Path $Downloads | Out-Null
# Compiling is polite: the machine may be busy with something else. (What this starts takes the priority over.)
try { (Get-Process -Id $PID).PriorityClass = 'BelowNormal' } catch { }

$steps = if ($args.Count -gt 0) { $args } else { @('all') }
foreach ($step in $steps) {
  switch ($step) {
    'check' { Step-Check }
    'toolchain' { Step-Toolchain }
    'engine' { Step-Engine }
    'llama' { Step-Llama }
    'docs' { Step-Docs }
    'demo' { Step-Demo }
    'map' { Step-Map }
    'build' { Step-Build }
    'test' { Step-Test }
    'test-helper' { Step-TestHelper }
    'test-updates' { Step-TestUpdates }
    'app' { Step-App }
    'installer' { Step-Installer }
    'feed' { Step-Feed }
    'sign-list' { Step-SignList }
    'sign-app' { Step-SignApp }
    'sign-installer' { Step-SignInstaller }
    'verify-signed' { Step-VerifySigned }
    'all' { Step-Toolchain; Step-Engine; Step-Llama; Step-Build }
    default { [Console]::Error.WriteLine('usage: build-windows.ps1 [check|toolchain|engine|llama|docs|demo|map|build|test|test-helper|test-updates|app|sign-app|installer|feed|sign-installer|verify-signed|all]...'); exit 2 }
  }
}
