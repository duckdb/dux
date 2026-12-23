# The terminal

Terminal mode runs the DuckDB command line client inside the window. It is the same program as `duckdb` in a console, with its dot commands, its history and its `.duckdbrc`.

## The database {#database}

The client opens the window's database. A database file can only be open in one program at a time, so the editor lets go of the file while the terminal is in front and opens it again when you switch to Ask or SQL. A database in memory cannot be handed over: for such a window the terminal starts a client with its own, separate database in memory, and the line at the top says so.

Leaving the terminal ends the client. If something is still running there, you are asked first; {{setting:General > Confirm before closing a running session}} in Settings turns the question off. You are asked the same when you close the window.

## Keys {#keys}

Everything you type goes to the client. Ctrl+C interrupts a statement. Only the shortcuts for the three modes ({{key:View > Ask}}, {{key:View > SQL}}, {{key:View > Terminal}}), F1, F10, F11 and {{key:View > Clear}} are still handled by the window.

{{menu:File > New Terminal Window}} opens a new window that starts in the terminal. {{setting:General > Open new windows in}} in Settings chooses the mode in which every new window starts.

## Clear {#clear}

{{menu:View > Clear}} ({{key:View > Clear}}) empties the terminal: the screen and the lines scrolled above it. The client's prompt comes back at the top, and its history of statements is kept. A statement that is running goes on, and its result appears on the empty screen. The command is also in the menu that a right click in the terminal opens.

## The client's documentation {#documentation}

{{menu:Help > The Command Line Client}} opens the client's documentation in your browser.
