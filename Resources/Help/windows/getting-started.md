# Getting started

With {{app}} for Windows you can ask questions about your data in plain language, write SQL in an editor, and use the DuckDB command line client in a window. Everything runs on this computer.

## The three modes {#modes}

A window is one database, and it has three modes. The switch in the middle of the title bar chooses between them:

- **Ask** ({{key:View > Ask}}): you type a question, and a model that runs on this computer answers it with DuckDB. See [Asking questions](help:asking).
- **SQL** ({{key:View > SQL}}): an editor for SQL with the results under it. See [The SQL editor](help:editor).
- **Terminal** ({{key:View > Terminal}}): the DuckDB command line client. See [The terminal](help:terminal).

Ask and SQL work on the same database at the same moment. The terminal takes a database file over while it is in front, and gives it back when you leave.

## Opening your data {#open}

{{menu:File > Open…}} takes files and DuckDB databases, several at once. So does a drop on the window, and a file that is opened with {{app}} from the File Explorer.

- A DuckDB database opens in a window of its own.
- A SQL file opens in a query tab.
- A data file (CSV, Parquet, JSON, Excel) goes to the conversation in Ask, or becomes a query in a new tab. See [Your files](help:files).

{{menu:File > New Window}} opens another window with a new database in memory. Every window is a program of its own: closing the last one ends the app.

## The menu {#menu}

Windows apps of this kind have no menu bar. Every command is in the menu behind the button with the three dots at the right of the title bar, which F10 opens too. Inside it are the menus {{app}}, File, Edit, Query, View, DuckDB and Help; this help writes a command with its menu, as in {{menu:DUX > Settings…}}. Nearly every command has a key ([Keyboard shortcuts](help:shortcuts)).

The sidebar at the left lists the database's tables, views and columns ({{menu:View > Show Sidebar}}). A click on a table shows its summary.

## Where to go on {#next}

- [The local model](help:model): what Ask needs before it can answer
- [Privacy and security](help:privacy): what stays on this computer, and what uses the network
- [Settings](help:settings)
- [When something is wrong](help:troubleshooting)

This is {{app}} {{version}}, with DuckDB {{duckdb.version}} inside.
