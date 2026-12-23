# Your files

{{app}} reads your files where they are. Nothing is copied or uploaded.

## Giving files to a conversation {#ask}

While Ask is in front, drag files or folders onto the window, or choose them with {{menu:File > Open…}}. Each one appears as a small label above the question box; click the x on a label to remove the file from the conversation. The model is told what the files are and reads them with DuckDB.

CSV, Parquet, JSON and Excel files are read directly. A folder is searched for such files.

## Archives {#archives}

A zip or tar archive is first unpacked into a folder that belongs to the app, up to {{archive.files}} files and {{archive.size}}. The unpacked copies are deleted when they have not been used for a week; {{setting:Ask > Clear Unpacked Files}} in Settings deletes them right away.

## In the SQL editor {#editor}

While the SQL editor is in front, a data file that you open becomes a query in a new tab, and the query is run. A SQL file opens as text in a tab.

## Databases {#databases}

A DuckDB database file opens in its own window. If the database is already open, its window comes to the front instead. {{menu:File > Attach Database…}} attaches another database file to the current window, read-only if you tick that option. The sidebar lists the attached databases; right-click one there to detach it.

{{menu:File > New Window}} opens a window with a new, empty database that is not a file yet: a scratch database. It is kept in memory, and its window is called Scratch 1, Scratch 2 and so on. {{menu:File > Save Database As…}} saves it to a file, and the window continues with that file. In a window that already has a file, the command saves a copy, and the window continues with the copy. {{menu:File > New Database File…}} creates the file first: it asks where to put it, and if a file with that name exists, that file is moved to the Recycle Bin.

## From outside the app {#outside}

The installer registers {{app}} with Windows for DuckDB database files (`.duckdb`, `.ddb`, `.db`), data files (`.csv`, `.tsv`, `.parquet`, `.json`, `.jsonl`, `.ndjson`, `.xlsx`) and SQL files (`.sql`), so that it appears under **Open with** for these files in File Explorer. It does not make itself the default app for any of them. To do that, use **Choose another app** in the same menu, or the Default apps page in Windows Settings. Uninstalling the app removes all of this.

A file opened this way, or passed to `DUX.exe` on a command line, opens as it does with {{menu:File > Open…}}: a database in its own window, anything else in the window you used last. If the app is not running, it starts with that file.

{{menu:File > Open Recent}} lists the files you opened last, and so does the start page of Ask. {{ui:Clear Menu}} at the end of the list empties it. A file that no longer exists is not listed.

## What is kept {#kept}

When {{app}} opens, its windows are as you left them: each on its database, with its query tabs and their text, its conversations, the mode and the place on the screen. What you type is written down within a second or two, so it is there again even after the computer or the app stopped without warning. {{setting:General > When dux opens}} in Settings starts with a new window instead; {{menu:File > Reopen Windows from Last Session}} then brings the others back.

Tables are kept when the database is a file. A scratch database is in memory, so its tables end with its window; a window that comes back says so. With {{setting:Data > Keep scratch databases on disk between launches}} on, a new scratch database is a file of the app's and its tables come back too. Results are not kept: run the query again.

## Closing a window {#closing}

Closing the last window ends the app, and everything comes back the next time. Only when tables in memory would be lost does the app ask first, once: {{ui:Close}} closes and lets the tables go, {{ui:Save Database As…}} saves the database to a file you choose and then closes, and {{ui:Cancel}} leaves the window open.

Closing one window of several closes that window only. A window on a database file is closed without a question: its tabs are kept with the file and are there when you open it again. For a scratch window the app asks: {{ui:Keep for Later}} keeps its tabs for {{menu:File > Reopen Closed Window}}, which brings back the last {{closed.count}} windows you closed; {{ui:Discard}} forgets it. An empty scratch window is closed without a question.
