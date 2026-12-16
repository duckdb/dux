# The SQL editor

The SQL editor is where you write DuckDB SQL yourself. Results appear under the text, as you type or when you run a statement. The sidebar at the left lists your databases with their tables, views and columns.

## Query tabs {#tabs}

Each query tab has its own text, its own results and its own undo. The + beside the tabs, or {{key:File > New Tab}}, opens a new one. Double-click a tab to rename it, drag it to move it.

{{menu:File > Close Tab}} closes the tab in front, and {{menu:File > Reopen Closed Query Tab}} brings it back. The text of your tabs is kept as you type and is there again the next time ([Settings](help:settings#general)).

## Running statements {#running}

- {{menu:Query > Run}} runs the statement the cursor is in. With a selection it runs every statement the selection touches.
- {{menu:Query > Run All}} runs every statement of the tab, from the top.
- {{menu:Query > Cancel}} stops what is running.

Statements end with a semicolon. Marks beside the text show which statements have been run in this tab.

## Live preview {#live-preview}

While you type, {{app}} runs the query you are writing and shows its first rows, marked as a preview. {{menu:Query > Run}} runs it in full.

A preview never changes anything. Only a single query is previewed: a statement that changes data, the database or a setting is checked but not run until you run it, and a line says why. A preview shows up to {{preview.rows}} rows and is given {{preview.time}}; both can be changed in Settings.

A query that reads a file from the web is previewed too, unless you say otherwise with {{setting:SQL Editor > Preview remote files while typing:}}. Databases on a server are never queried by a preview.

{{menu:Query > Live Preview}} switches previews off and on for the window; {{setting:SQL Editor > Preview queries while typing}} is the setting for new windows.

## Help while you type {#typing}

- **Completion** offers names as you type: keywords, functions, your tables and columns, and file names inside quotes. Tab or Return takes the chosen one, Esc closes the list.
- **Documentation**: rest the pointer on a function, a table or a column to see what it is.
- **Signatures**: inside the brackets of a function, a line shows its arguments.
- **Errors** are underlined where they are, with the message beside the line. Where {{app}} knows a fix, {{menu:Query > Apply Fix}} applies it.
- {{menu:Query > Format SQL}} lays the statement out; {{menu:Query > Format All SQL}} the whole tab. Settings decides whether this happens by itself.
- {{menu:Query > Rename…}} renames an alias or a common table expression everywhere in its statement. {{menu:Query > Go to Definition}} shows a table in the sidebar.

## Results {#results}

A result is a grid. Rows are read as you scroll, so a large result opens at once.

- Click a column's header to sort by it; click again for the other direction, and a third time for the order it came in.
- Select cells and copy them. Right-click for {{ui:Copy with Column Names}}, {{ui:Copy as CSV}}, {{ui:Copy as Markdown}} and {{ui:Copy as SQL INSERT}}.
- Click a value marked with a chevron to expand or collapse it in the grid. Expand a field or array element to see the next level. This works for JSON, VARIANT, STRUCT, LIST, ARRAY, MAP and UNION. You can also move through the fields with the up and down arrows and press Space to expand or collapse a branch; the right arrow expands and the left arrow collapses. Hold Option while you click or press the right arrow to expand every level at once.
- A value that is not expanded is shown in short: its first fields or elements, with `…` for what is left out. A long list shows its first 50 elements; click the "… more" line under them for the next 200.
- What you expanded stays with its row when you sort the result. A new run starts collapsed.
- A GEOMETRY value is shown as a small sketch of its shape with a short label that says its kind and how many points or parts it has. Click the chevron or the sketch to show the shape on a map under its row; click again to hide it. Drag the map to move it, pinch or scroll with ⌘ held to zoom, and drag its lower edge to make it higher. The button at the right of the map's buttons opens it in a window of its own. The map is part of dux and needs no network. See [Geometries on a map](help:editor#geometry).
- Right-click a cell and choose {{ui:Inspect Value}} to open its inspector. Select a field or element and click {{ui:Copy path}} to copy its DuckDB expression.

### Geometries on a map {#geometry}

- Select several geometry cells, or whole rows, right-click and choose {{ui:Show on Map}} to see all of them on one map in a window. Up to {{map.cells}} cells are shown.
- BLOB columns that hold WKB, and text columns that hold WKT or WKB as hexadecimal digits, are recognised from their first rows and shown the same way.
- The map shows countries, states and provinces, lakes, rivers and cities. A column whose coordinate system is not longitude and latitude, for example `GEOMETRY('EPSG:28992')`, is shown on a plain grid in its own units, with a line that says why: dux does not reproject.
- With the keyboard: the right arrow shows the map of the selected geometry, the left arrow hides it, and Space does either. Click the map to give it the keyboard: + and − zoom, the arrows move, 0 fits the shape again, and Esc goes back to the grid.
- Copying a geometry cell copies its text, as DuckDB writes it.

To get a whole result out as a file, write it with SQL:

```sql
COPY (FROM flights WHERE delay > 60) TO 'late.csv';
```

## Column statistics {#columns}

{{menu:View > Show Column Explorer}} opens a panel beside the result with one card for each column: how many values are missing, how many are distinct, the range, the most common values and a small histogram. Click a card to select its column.

Clicking a table or a view in the sidebar shows a summary of it: its columns with the same statistics, its first rows and its definition.

## The Execution view {#execution}

Over a result, {{ui:Results}} and {{ui:Execution}} change what the area shows. Execution shows how DuckDB ran the statement: the operators it used, with the time each took and the rows that passed through it. Use it to see where a slow query spends its time.

## The status line and the load bars {#load}

The line under a result says what is shown: whether it is a preview or a run, how many rows and columns it has and how long it took. When cells are selected, the line also says how many, and for numbers their sum, average, smallest and largest.

At its right end are three thin bars. They show how hard dux itself is working, and nothing else on this Mac: dux and the helper programs it started, such as the model and the DuckDB client of a terminal. While dux is not working, the bars are three short ticks. The same bars are under the input in Ask.

- The first bar is the **processor**: the processor time dux uses, against all cores of this Mac. A full bar means every core is busy with dux.
- The second bar is **memory**: the memory dux holds, against all the memory of this Mac. It turns to a warm colour while dux holds more than {{load.warning}} of it. That is the only colour the bars ever have.
- The third bar is **transfer**, in two halves. The left half is the disk: the upper line grows to the right with what dux reads, the lower line grows to the left with what it writes. Each is full at {{load.disk-rate}}. The right half is the network in the same way, full at {{load.network-rate}}. macOS does not tell an app how much it moved over the network, so this half shows what dux counts itself: the web requests of DuckDB in the windows of dux (remote files over https or s3 that a query reads or writes, and extensions that DuckDB downloads), and the download of a model. A request of DuckDB's is counted when it has ended, so a long one shows as a step at its end and not while it runs. What the DuckDB client of a terminal moves is not counted.

To count DuckDB's requests, dux keeps DuckDB's own log of them switched on in memory and empties it as it reads it; you can see it at work in `duckdb_logs`. If you switch DuckDB's logging on yourself with `CALL enable_logging(…)`, dux leaves your log alone, and counts DuckDB's requests only while your logging includes them (`HTTP`). After `CALL disable_logging()`, dux waits until you have emptied your log with `CALL truncate_duckdb_logs()` before it counts again.

Click the bars for the numbers and the last {{load.minute}} of each. Rest the pointer on a bar to read its value. The bars move smoothly from one reading to the next, {{load.per-second}} times a second; with Reduce Motion switched on in the system settings they are set without moving. Nothing is measured while no window with the bars can be seen, and what is measured is not stored or sent anywhere. {{setting:General > Show the load of dux}} switches the bars off ([Settings](help:settings#general)).

## Kept results {#kept}

A preview is replaced as you type on. {{menu:Query > Keep Result}} keeps the preview that is on screen; the results of statements you run are kept by themselves. Kept and earlier results are shown as a strip of cards; {{menu:Query > Show Older Result}}, {{menu:Query > Show Newer Result}} and {{menu:Query > Show Latest Result}} step through them. The strip shows as many cards as fit. The button at its end, and {{ui:Earlier Results}} in the Query menu, list all of them, with a pin beside the ones you kept and a check mark at the one on screen; choose one to see it again.

{{menu:Query > Clear Results}} removes the earlier results; the ones you kept with {{menu:Query > Keep Result}} stay. Hold ⌥ and the command is {{ui:Clear All Including Pinned}}, which removes those too. Earlier results take up to {{results.kept}} for a window unless you change it ([Settings](help:settings#data)).

## Databases {#databases}

A window works on one database: a file, or a scratch database that is not a file yet. {{menu:File > Attach Database…}} adds another database file to the window, so that one query can read both. Right-click an attached database in the sidebar to detach it.

{{menu:File > Save Database As…}} writes the window's database to a new file, and the window goes on with that file.

## Extensions {#extensions}

{{menu:DuckDB > Extensions…}} lists DuckDB's extensions for the window in front, with which are built in, installed and loaded, and buttons to install, load and update them. Installed extensions are shared with the `duckdb` command line client.

As it comes, DuckDB installs one of its core extensions by itself when a query needs it; this uses the network. {{setting:Data > Install core extensions automatically when a query needs them}} switches that off.
