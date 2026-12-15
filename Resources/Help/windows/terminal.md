# The terminal

Terminal mode is the DuckDB command line client in the window: the same program as `duckdb` in a console, with its dot commands, its history and its `.duckdbrc`.

## The database {#database}

The client opens the window's database. A database file can be open in one program at a time, so the editor lets go of the file while the terminal is in front, and takes it back when you switch to Ask or SQL. A database in memory stays the editor's: the terminal then starts a client of its own, with a database in memory of its own, and the line at the top says so.

Leaving the terminal ends the client. If something is still running there, you are asked first ({{setting:General > Confirm before closing a running session}} in Settings). The same question comes when you close the window.

## Keys {#keys}

What you type goes to the client. Ctrl+C interrupts a statement. The keys of the three modes ({{key:View > Ask}}, {{key:View > SQL}}, {{key:View > Terminal}}), F1, F10 and F11 stay the window's.

{{menu:File > New Terminal Window}} opens a new window that begins in the terminal, and {{setting:General > Open new windows in}} makes every new window do so.

## The client's documentation {#documentation}

{{menu:Help > The Command Line Client}} opens the client's documentation in your browser.
