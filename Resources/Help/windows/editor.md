# The SQL editor

The SQL editor is where you write statements yourself. The text is at the top, the result under it, as you type or when you run a statement; the bar between them can be dragged.

## Running {#running}

- {{menu:Query > Run}} runs the statement the cursor is in, or every statement the selection touches.
- {{menu:Query > Run All}} runs every statement of the tab, from the top.
- {{menu:Query > Cancel}} stops what is running.

A mark beside a statement shows that it was run. When a statement fails, the place is underlined and the message stands under the editor.

## Live preview {#live-preview}

While you type, {{app}} runs the query you are writing and shows its first rows, marked as a preview. {{menu:Query > Run}} runs it in full.

A preview never changes anything. Only a single query is previewed: a statement that changes data, the database or a setting is checked but not run until you run it, and a line says why. When the query needs a table that a statement above it makes and that statement has not been run, a button over the editor runs the statements above. A preview shows up to {{preview.rows}} rows and is given {{preview.time}}; both can be changed in [Settings](help:settings#sql-editor).

A query that reads a file from the web is previewed too, unless you say otherwise with {{setting:SQL Editor > Preview remote files while typing}}. Databases on a server are never queried by a preview.

{{menu:Query > Live Preview}} and the {{ui:Live}} button over the editor switch previews off and on; it is the same switch as {{setting:SQL Editor > Preview queries while typing}}.

## Help while you type {#typing}

- **Completion** offers names as you type: keywords, functions, your tables and columns, and file names inside quotes. Tab or Return takes the chosen one, Esc closes the list, Ctrl+Space opens and closes it.
- **Documentation**: rest the pointer on a function, a table or a column to see what it is, or press Shift+F1 with the cursor in the name. Esc sends the card away.
- **Signatures**: inside the brackets of a function, a line shows its arguments, the one you are writing in bold. Shift+Alt+Down and Shift+Alt+Up go through the function's other signatures.
- **Errors** are underlined where they are, with the message beside the line. Where {{app}} knows a fix, {{menu:Query > Apply Fix}} applies it.
- {{menu:Query > Rename…}} renames an alias or a common table expression everywhere in its statement. {{menu:Query > Go to Definition}} goes to where the name under the cursor is defined in its statement.

## Results {#results}

A result is a grid that reads rows as you scroll. A click on a column's head sorts by it. {{ui:Chart}} shows the result as a chart ([Charts](help:charts)).

A value that is a list, a struct or a map is shown as DuckDB writes it, in one cell.

## Formatting {#format}

{{menu:Query > Format SQL}} lays out the statement of the cursor, or those of the selection; {{menu:Query > Format All SQL}} the whole tab. The editor can also format by itself: while you type, when a statement ends, or when it is run. The menu of the {{ui:Format}} button and [Settings](help:settings#sql-editor) choose when, and how keywords are written.

## Editing {#editing}

- Brackets and quotes bring their partner as you type them, if you leave that switched on.
- Ctrl+/ makes the line a comment, or the comment a line again.
- Tab and Shift+Tab move the selected lines in or out.
- Alt+Down and Alt+Up go to the next or the previous statement; {{menu:Query > Select Statement}} selects the one the cursor is in.
- Shift+Alt+Right selects more by the statement's structure (the name, the expression, the clause, the statement), Shift+Alt+Left less again. Ctrl+Shift+\ goes to a bracket's partner.
- {{menu:Edit > Find > Find…}} and {{menu:Edit > Find > Replace…}} open the find bar; F3 and Shift+F3 go to the next and the previous place.
- {{menu:View > Bigger}} and {{menu:View > Smaller}} change the size of the text; {{menu:View > Default Size}} takes it back.

## Tabs {#tabs}

{{menu:File > New Tab}} opens a query tab, {{menu:File > Close Tab}} closes it, and {{menu:File > Reopen Closed Query Tab}} brings the last closed one back. {{menu:Query > Rename Query Tab…}} names a tab. {{menu:Query > Show Next Query Tab}} and {{menu:Query > Show Previous Query Tab}} go through them. Tabs end with the window: they are not kept between launches on Windows yet.

## The sidebar {#sidebar}

The sidebar lists databases, schemas, tables, views and columns. A click on a table shows its summary in a tab; a double click, or Return, queries it. The right mouse button has more: query in a new tab, copy the name, copy a SELECT statement. A name dragged from the sidebar into the editor is written where it is dropped.
