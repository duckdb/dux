# dux

**Everything runs locally. Your data, your questions and the answers never leave your computer.**
**No telemetry, no analytics, no usage statistics, no account, no sign-in.**

dux, the DuckDB User eXperience, is an app for looking at and analysing your own data
files with [DuckDB](https://duckdb.org). You can ask questions in plain language, and a model that
runs on your own computer answers them with DuckDB queries; you can write SQL in an editor that shows
results, column statistics and how a query was executed; or you can use the DuckDB command
line client in a terminal window. The three are modes of the same window.

![A dux window in Ask mode: the question "Plot body mass against flipper length, by species", the query that was run for it, and the answer with a scatter chart of the Palmer penguins](docs/images/overview.png)

[![Download dux](docs/images/download.svg)][download]

The button downloads the disk image of the latest release for the Mac (`dux.dmg`).

| | Download | Needs |
| --- | --- | --- |
| macOS | [`dux.dmg`][download] | macOS 13 or later, on Apple silicon or Intel |
| Windows, x64 | [`dux-windows-x64.msi`][download-windows-x64] | Windows 11, on a processor with AVX2 (which Windows 11 requires anyway) |
| Windows, ARM64 | [`dux-windows-arm64.msi`][download-windows-arm64] | Windows 11 on ARM |

These links always give the latest release. All releases and their notes, with the files
named after their version (`dux-<version>.dmg`, `dux-<version>-windows-<x64 or arm64>.msi`),
are on the [releases page](https://github.com/duckdb/dux/releases).

dux for Windows is new with version 0.4.0 and does not have everything the Mac app has yet;
the notes of each release say what is missing. This page describes the Mac app, and says so
where Windows differs.

This is a preview: things may change from one release to the next. Official DuckDB
downloads are at https://duckdb.org.

Up to version 0.1.13 the app was called DuckDB, and its bundle `DuckDB.app`; up to 0.3.0 its
name was written in capitals. It is the same app: a copy that is installed updates itself to
dux and takes the new name, with its settings, its models and its saved windows where they
were.

## Contents

- [Install and first start](#install-and-first-start)
- [First steps](#first-steps)
- [Privacy and security](#privacy-and-security)
- [When something is wrong](#when-something-is-wrong)
- [In a terminal, on Linux and on the Mac](#in-a-terminal-on-linux-and-on-the-mac)
- [For developers](#for-developers)

## Install and first start

1. Open the disk image and drag dux to the Applications folder.
2. Open dux from Applications. If you open it from the disk image instead, it offers to
   move itself to Applications.

No administrator is needed. If your account may not change the Applications folder, the
Finder asks for an administrator's name and password at step 1: open dux from the disk
image instead and choose "Move to Applications". It then goes to the Applications folder
in your home folder (`~/Applications`), where it also keeps itself up to date without one.

The app and the disk image are signed with the Developer ID of the Stichting DuckDB
Foundation and notarized by Apple.

On Windows, open the installer for your kind of processor. It installs dux for your account
(no administrator is asked for) and adds it to the Start menu; "Installed apps" in Windows'
Settings removes it. The installer and the programs in it are signed.

**The model for Ask.** Asking questions in plain language needs a model file, which is not
part of the download. The app offers to get one ("Get a Model…"; later under Models… in the
menu with the DuckDB mark, or in Settings > Ask). Which model is offered depends on how fast
it will answer on your computer. On a Mac with Apple silicon, where the graphics processor
computes the whole model, that is Qwen3.5 9B, a download of about 5.7 GB, from 16 GB of
memory. A Mac with 32 GB or more is offered a larger one instead (Qwen3.5 27B, 16.7 GB; from
48 GB Qwen3.5 35B-A3B, 22 GB), and can still choose the 9B in the list. Where the model is
computed on the processor, as in the version for Windows, the offer is the smallest model,
Qwen3.5 4B (2.7 GB): it is the quickest there and gets queries wrong more often. The larger
ones are in the list, marked "Will be slow on this computer". On a computer with less than
16 GB no model is offered; the SQL editor and the terminal work as always. Model files
are kept in `~/Library/Application Support/DuckDB/Models` (on Windows in
`%LOCALAPPDATA%\DuckDB\Models`). A model file you already have
(GGUF) can be imported instead of downloaded.

![The list of models: Qwen3.5 35B-A3B, 27B, 9B and 4B, each with the size of its download and the memory it needs, one of them in use](docs/images/models.png)

**Updates.** The app looks for a new version by itself, about once a day, and tells you when
there is one. It never downloads or installs an update without your word. dux > Check
for Updates… looks now; the automatic check can be switched off in Settings > General.
On Windows both are in the menu behind the three dots in the title bar.

**The command line.** Settings > General has "Add to PATH": with it, typing `duckdb` in any
terminal runs the DuckDB inside the app. For this the app adds a few marked lines to your
shell's startup file, after asking; deleting them undoes it.

## First steps

A window has a switch in its toolbar: **Ask**, **SQL** and **Terminal**.

### Ask

![Ask: the question "Which species is the heaviest?", the steps taken with their SQL, and the answer with its result table](docs/images/ask.png)

- Drop files or a folder on the start page, or press Open… (⌘O). CSV, Parquet, JSON and
  Excel files, archives and DuckDB databases are understood. The app looks at what you gave
  it and says what is in it.
- No data at hand? Choose "Try it with the Palmer penguins" on the start page; the sample
  comes with the app.
- Type a question. The model writes DuckDB queries, the app runs them, and the answer shows
  the result tables it is based on. The steps it took are listed with the answer, each with
  its SQL.
- Ask for a chart ("plot body mass against flipper length") and the answer contains one.
  Every result also has a Chart button, and SQL and Columns beside it.
- Follow-up questions refer to what came before. A question typed while an answer is still
  being worked on is queued.
- The model can only read. When you ask for something that changes data (a new table, a
  file written to disk), it proposes the statement: "dux proposes a change. Nothing has
  been run." It runs only when you press Run This.
- The files of a conversation appear in the SQL editor as views in a database named `files`
  in the sidebar, so `FROM files.<name>` works in any query tab. Nothing is written into
  your files for this.
- Questions about DuckDB itself ("How do I read a CSV file that uses semicolons?") are
  answered from a copy of the DuckDB documentation that is inside the app.

### SQL

![The SQL editor: the sidebar with the tables of a database, a query in a tab, its result in a grid and the Column Explorer with statistics beside it](docs/images/sql.png)

- An editor with query tabs (New Query Tab, ⌘T), completion, and Format SQL (⌥⌘L).
- Run (⌘↩) runs the statement under the cursor or the selection, Run All (⇧⌘↩) every
  statement of the tab, Cancel (⌘.) stops a run.
- Live Preview (⇧⌘L) shows the result of the query you are typing while you type it. A
  preview only ever reads; it never changes anything.
- Results appear in a grid under the editor. Earlier results of a tab can be looked at
  again (Show Older Result, Show Newer Result), and Keep Result (⌘D) pins one. Cells and
  rows can be copied as text, CSV, Markdown or SQL.
- A GEOMETRY value shows a small sketch of its shape in its cell. Click it to see the shape
  on a map under the row, or select several and choose Show on Map. The map is part of the
  app: nothing is sent anywhere.

  ![A result with a geometry column: each cell has a sketch of its shape and a label, and the row of a route from Amsterdam to Rome is expanded to a map of Europe with the route on it](docs/images/geometry.png)

- The status line under a result says what is shown (preview or run, rows, columns, time)
  and, for selected cells, their count and for numbers their sum, average, smallest and
  largest. At its right end, three thin bars show the load of dux itself (the app and the
  helper programs it started; nothing else on the Mac): processor time against all cores,
  memory against the Mac's memory, and what is read from and written to the disk. Click
  the bars for the numbers and the last 60 seconds. Nothing of it is stored or sent
  anywhere, and Settings > General switches the bars off. The same bars are under the
  input in Ask.
- View > Show Column Explorer (⌘I) shows statistics for every column of a result.
- The switch Results | Execution shows how the statement was executed: its operators with
  their times and row counts.
- The sidebar lists the databases, schemas, tables and views of the window. File > Open…
  opens a DuckDB database file in a window of its own; Attach Database… adds one to the
  current window.
- Extensions… in the menu with the DuckDB mark lists DuckDB's extensions and installs them.

### Terminal

The official DuckDB command line client, in a terminal that is part of the app: View >
Terminal (⌘2) switches the window to it, View > Editor (⌘1) switches back, and File > New
Terminal Window (⌥⌘N) opens one directly. When the window is on a database file, the
terminal opens that file, and switching back hands it to the editor again; the editor's text
and tabs stay, its results do not.

![Terminal mode: the DuckDB command line client in the window, with three queries on the database and their results](docs/images/terminal.png)

### In the Finder

Select a Parquet file or a SQL file in the Finder and press Space: Quick Look shows the first
1,000 rows of the Parquet file as a table, with the columns' names and types and the number
of rows in the file, and the SQL file laid out as Format SQL lays it out, in the editor's
colours. The preview only reads the file. A SQL file's statements are shown and never run.

A DuckDB database (`.duckdb`, `.ddb`, `.db`) and a SQLite database (`.sqlite`, `.sqlite3`,
`.db3`, `.db`) show their structure and some rows: a line about the file (which kind, its
storage version or page size, its size, how many tables and views), the schemas, tables and
views in a list with their row counts, and for the one chosen its columns with their types,
its indexes and its first 100 rows. A view is shown as its SQL and is not run. What a `.db`
file is, the preview tells by the file's first bytes. A database that is open in another
program, encrypted, or written by a DuckDB the app cannot read says so in a sentence.

Where a preview has little room, in the Finder's preview pane (View > Show Preview) and in
the last column of the column view, it is a short overview: what a database is and its
tables with their row counts, the largest first; a Parquet file's rows and columns and the
columns with their types; the first lines of a SQL file.

![The Quick Look preview of a DuckDB database: a line about the file, its tables and views in a list, and the columns and first rows of the table that is chosen](docs/images/quicklook.png)

### Settings

dux > Settings… (⌘,) has four panes: General (appearance, font, what opens at launch,
updates, the command line), Ask (models, the query log), SQL Editor (live preview, format,
editor) and Data (databases, results, extensions).

![The Settings window with the SQL Editor pane in front: live preview, Format SQL and the editor](docs/images/settings.png)

## Privacy and security

Everything the app does with your data happens on your own computer.

- **No cloud inference.** The model is a file on your disk and runs in a helper process
  that belongs to the app. The helper listens only on the loopback address (127.0.0.1), on
  a port the system picks at each start; every request needs a key that is made anew at
  each start; and it is built without the ability to download anything.
- **No telemetry.** The app has no analytics, no usage statistics, no crash reporter and no
  log upload. There is no account and nothing to sign in to. What the app notes for its own
  use (the saved session, kept results, a log of why it quit) stays in your Library folder.
- **The model only reads.** Its queries run in a read-only transaction, with a limit on rows
  and time. Statements that change something are shown as proposals and run only when you
  press Run This.

What does go over the network, and when:

| What | When | Where to |
| --- | --- | --- |
| The model file | When you press Download in the models list (and when a paused download continues) | `huggingface.co` and the storage host it redirects to. The request carries the app's name and version and nothing about you or your computer; the file is checked against a known SHA-256 |
| Update checks | About once a day while the app is open, and when you choose Check for Updates…. If you added `duckdb` to your PATH, using it at a terminal asks the app to look as well, at most once in 24 hours | A request for the update feed on `github.com` (`duckdb/dux`), which redirects to GitHub's file host. It carries the app's name and version. Sending a system profile is switched off. On Windows the request is for `dux-update-windows.json` at the same place and carries the app's name and version and nothing else |
| An update | When you agree to install one | The same place. An update is installed only if it is signed with the key inside the app |
| DuckDB extensions | When you install one, or when a query needs a core extension that is not installed yet (reading an Excel file, for instance). Settings > Data switches the automatic install off | DuckDB's extension repository, by DuckDB itself. The request carries DuckDB's name and version, the kind of computer (operating system and processor) and the app's name and version, and nothing about you |
| Remote data | When a query names a remote file or database (`https://`, `s3://`, …): your own SQL, a live preview of it, or a query the model writes because the question is about such a file | Wherever the query says. Settings > SQL Editor > "Preview remote files while typing" can be set to "Ask first" or "Off"; this holds for the model's queries too. Besides what the query itself says, the request carries the same as an extension download: DuckDB's name and version, the kind of computer and the app's name and version |
| The documentation | When you choose DuckDB Documentation or The Command Line Client in the Help menu | Your browser opens `duckdb.org` |

DuckDB names itself on the requests it makes, for extensions and for remote data, as every
program on the web does. From the app it says, for instance,
`duckdb/v2.0.1(osx_arm64) capi dux/0.2.0`, followed by the identifier of DuckDB's build:
DuckDB's version, the operating system and processor it was built for, and the app's name
and version, so that the people who run those servers can see which programs use them.
Nothing in it is about you or your data, and nothing more about your computer than that. In
the terminal the requests are made by DuckDB's command line client, which names only itself
(`duckdb/v2.0.1(osx_arm64) cli`). `PRAGMA user_agent` shows what is sent.

The documentation the model looks things up in is inside the app and is not fetched.

The previews in the Finder run in a part of the app that the system keeps in a sandbox: it
can read the file it is shown and nothing else on the computer, and it has no access to the
network.

The DuckDB in the terminal is the official command line client, unchanged. What you type
there is DuckDB's own business: it reads and writes what your statements say.

## When something is wrong

- **"The model does not fit into this Mac's memory right now."** Close other apps and ask
  again, or choose a smaller model under Models…. Qwen3.5 9B needs about 7.5 GB of
  memory, the larger models 20.5 and 24 GB.
- **No Ask, or no model offered.** On a computer with less than 16 GB of memory the app offers no
  model. The SQL editor and the terminal are not affected.
- **A model download stopped.** Press Resume in the models list: it continues where it
  stopped.
- **An answer is wrong.** The model is small and runs locally; it makes mistakes. Every
  answer lists the queries it ran, so you can check them, and SQL on a result shows its
  statement.
- **The app went away.** It writes why it quit to
  `~/Library/Application Support/DuckDB/Logs/quit.log`. If macOS showed a crash report,
  that is useful as well.
- **Reporting a problem.** Open an issue at
  https://github.com/duckdb/dux/issues. Say which version you have (dux >
  About dux), which macOS and which Mac, and what you did. Attach the last lines of the
  quit log if the app went away. Look through what you attach first: file names and SQL may
  be in it.

## In a terminal, on Linux and on the Mac

There is no dux app for Linux. The same window can be used in a terminal there, also over
SSH: `dux`, with Ask, the SQL editor and the DuckDB command line client as its three modes,
the same menus, and keys in place of ⌘ (F10 opens the menus, F1 the help).

The releases after 0.3.0 have it as an archive, for x86_64 and for arm64, each with a GPG
signature beside it (`.asc`):

```sh
tar -xzf dux-<version>-linux-x64.tar.gz     # or -arm64: a folder dux
dux/dux                                     # or: dux/dux sales.duckdb orders.csv
```

It runs where the C library is 2.34 or newer (Red Hat's 9 and what is made of it, Debian 12,
Ubuntu 22.04, and what came after them) and asks the system for nothing but the C and the
C++ library; nothing is installed, and the folder can be anywhere. The model of Ask runs on
the processor in it. `gpg --verify dux-<version>-linux-x64.tar.gz.asc
dux-<version>-linux-x64.tar.gz` checks the signature. `dux` does not look for updates.

It can be built from this repository as well, on the machine it runs on, and then uses an
NVIDIA GPU when the CUDA toolkit is there:

```sh
scripts/build-linux.sh        # Ubuntu 22.04, 24.04 or 26.04; x86_64 or arm64
build/linux/dux/dux           # or: build/linux/dux/dux sales.duckdb orders.csv
```

The script fetches or builds everything under `build/` (the Swift toolchain, the engine, the
model's helper, the DuckDB client) and installs nothing into the system; the few packages it
expects to be there already are listed at its top (`build-essential`, `cmake`, `curl` and
the like). `build/linux/dux` is a folder that can be copied elsewhere as it is. So far `dux`
has been used on Ubuntu 26.04 on arm64 and, a little, on Fedora 43 on x86_64.

On a Mac, `dux` is inside the app, in the releases after 0.4.1, for Apple silicon and Intel:

```sh
/Applications/dux.app/Contents/Helpers/dux sales.duckdb
sudo ln -s /Applications/dux.app/Contents/Helpers/dux /usr/local/bin/dux     # once, to type just: dux
```

It shares the models, tabs and conversations of the app, and a database that is open in the app
is locked for it. `docs/DEVELOPING.md`, "dux in a terminal", has how to build it, what it is
made of, its keys, and what of the Mac app is not in it.

## For developers

The app is a Swift package (AppKit; no Xcode project). It builds with the Command Line
Tools alone.

Requirements: macOS 13 or later, the Command Line Tools (`xcode-select --install`), and
`cmake` and `ninja` (`brew install cmake ninja`) for the parts of DuckDB and the model
helper that are built from source. The first build downloads DuckDB, its httpfs and fts
extensions' sources, Sparkle and SwiftTerm.

```sh
scripts/fetch-duckdb.sh        # the DuckDB client and engine into build/ (several minutes the first time)
swift build                    # the app's executable and the command-line tools
swift test                     # the tests

scripts/build-llama.sh         # optional: the helper that runs the model; without it the app has no Ask
scripts/build-demo-data.sh     # optional: the penguins sample of the start page
scripts/build-app.sh           # build/dux.app, universal, signed for this Mac only
open build/dux.app
```

`swift build` and `swift test` need only what `scripts/fetch-duckdb.sh` leaves in `build/`.
The documentation pack for Ask is built from a checkout of the DuckDB website
(`scripts/build-docs-pack.sh <duckdb-web checkout>`); without it the model cannot look
things up. Releasing (signing, notarization, the disk image, the update feed) is described
in the developer document.

| Path | What is there |
| --- | --- |
| `Sources/` | The app (`DuckDB`), the engine behind its windows (`DuckDBEngine`), the windows' models (`Workbench`), asking (`Assistant`, `AssistantLlama`), charts (`VegaLite`, `ChartViews`), the terminal's logic (`LauncherCore`), and `duckdb-ask`, Ask as a command-line program |
| `Tests/` | The tests of those targets (`swift test`) |
| `Resources/` | `Info.plist`, the icon, what the model is told about DuckDB |
| `scripts/` | Fetching and building the parts, building the app, tools for testing on screen |
| `release/` | Signing, notarization, the disk image, the update feed, release notes |
| `ThirdParty/` | Licences and notices of what the app contains or is derived from, the DuckDB logo |
| `docs/` | `DEVELOPING.md`, and the images of this file |

- [`docs/DEVELOPING.md`](docs/DEVELOPING.md): how the app works, how it is built, tested
  and released.
- [`ARCHITECTURE.md`](ARCHITECTURE.md): the modules of the database window and the
  contracts between them.

**Licence.** MIT, copyright Stichting DuckDB Foundation; see [`LICENSE`](LICENSE). The
licences and notices of third-party parts are under [`ThirdParty/`](ThirdParty/). The DuckDB
name and logo are trademarks of the Stichting DuckDB Foundation
(https://duckdb.org/trademark_guidelines).

[download]: https://github.com/duckdb/dux/releases/latest/download/dux.dmg
[download-windows-x64]: https://github.com/duckdb/dux/releases/latest/download/dux-windows-x64.msi
[download-windows-arm64]: https://github.com/duckdb/dux/releases/latest/download/dux-windows-arm64.msi
