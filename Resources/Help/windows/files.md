# Your files

{{app}} reads your files where they are. Nothing is copied or uploaded.

## Giving files to a conversation {#ask}

Drop files or folders on the window while Ask is in front, or choose them with {{menu:File > Open…}}. Each is shown as a small label over the field; its x stops asking about it. The model is told what the files are and reads them with DuckDB.

CSV, Parquet, JSON and Excel files are read directly. A folder is looked through for such files.

## Archives {#archives}

A zip or tar archive is unpacked into a folder of the app's first, up to {{archive.files}} files and {{archive.size}}. The copies are removed when they have not been used for a week, and {{setting:Ask > Clear Unpacked Files}} in Settings removes them at once.

## In the SQL editor {#editor}

With the SQL editor in front, an opened data file becomes a query in a new tab, which is run. A SQL file opens as text in a tab.

## Databases {#databases}

A DuckDB database file opens in a window of its own. {{menu:File > Attach Database…}} attaches another database file to the window in front, read-only if you tick so; the sidebar lists what is attached, and the menu of a database there detaches it.

A new window has a database in memory. Its tables are gone when the window is closed: saving it as a file is not built on Windows yet. To keep tables, open a database file, or attach one and create the tables there.
