# Getting started

{{app}} is an app for working with your data in DuckDB. You can ask questions about your data in plain language, write SQL in an editor that shows results as you type, and use the DuckDB command line client. Everything runs on this computer; your data is not sent anywhere.

## The three modes {#modes}

Each window works on one database. The switch in the middle of the title bar chooses one of three modes:

- **Ask** ({{key:View > Ask}}): type a question, and a model that runs on this computer answers it using DuckDB. See [Asking questions](help:asking).
- **SQL** ({{key:View > SQL}}): an editor for SQL, with the results below it. See [The SQL editor](help:editor).
- **Terminal** ({{key:View > Terminal}}): the DuckDB command line client. See [The terminal](help:terminal).

Ask and SQL share the window's database, so you can ask about a table right after you create it in SQL. The terminal takes over a database file while it is in front and gives it back when you switch to another mode.

## Opening your data {#open}

Choose {{menu:File > Open…}}, drag files onto the window, or open a file with {{app}} from File Explorer. You can open several files at once.

- A DuckDB database opens in its own window.
- A SQL file opens in a query tab.
- A data file (CSV, Parquet, JSON, Excel) is added to the conversation in Ask, or becomes a query in a new tab in SQL. See [Your files](help:files).

{{menu:File > New Window}} opens another window with a new, empty database in memory. Each window runs as its own program, and closing the last one quits {{app}}.

## The menu {#menu}

{{app}} has no menu bar. Every command is in the menu behind the button with three dots at the right of the title bar; F10 opens it too. It contains the menus {{app}}, File, Edit, Query, View, DuckDB and Help. This help names a command together with its menu, like this: {{menu:dux > Settings…}}. Most commands also have a keyboard shortcut ([Keyboard shortcuts](help:shortcuts)).

The sidebar on the left lists the database's tables, views and columns; {{menu:View > Show Sidebar}} shows and hides it. Click a table to see a summary of it.

## Where to go next {#next}

- [The local model](help:model): what Ask needs before it can answer
- [Privacy and security](help:privacy): what stays on this computer, and what uses the network
- [Settings](help:settings)
- [When something is wrong](help:troubleshooting)

This is {{app}} {{version}}, with DuckDB {{duckdb.version}}.
