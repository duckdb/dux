# The SQL editor

In the SQL editor you write the statements yourself. Your SQL is at the top and the result is below it; drag the bar between them to give one of them more room.

## Running {#running}

- {{menu:Query > Run}} runs the statement the cursor is in, or every statement that the selection touches.
- {{menu:Query > Run All}} runs every statement in the tab, from the top.
- {{menu:Query > Cancel}} stops what is running.

A mark beside a statement shows that it has been run. When a statement fails, the place of the error is underlined and the message is shown below the editor.

## Live preview {#live-preview}

While you type, {{app}} runs the query you are writing and shows its first rows, marked as a preview. {{menu:Query > Run}} runs it in full.

A preview never changes anything. Only a single query is previewed: a statement that changes data, the database or a setting is checked but not run until you run it yourself, and a line tells you why. If the query needs a table that a statement above it creates and that statement has not been run yet, a button above the editor runs the statements above. A preview shows up to {{preview.rows}} rows and may take up to {{preview.time}}; you can change both in [Settings](help:settings#sql-editor).

The preview can show one part of a query by itself: a common table expression, a subquery or one branch of a UNION. Put the cursor in the part and press Ctrl+Shift+Down, or hold Ctrl and click in it. The line under the editor says what the preview is of, and the part is tinted in the text; click a name in that line to preview that part, or the whole query. Ctrl+Shift+Up steps out again, and Esc goes back to the whole query. A part that uses columns of the query around it cannot be previewed alone.

A query that reads a file from the web is previewed too, unless you turn that off with {{setting:SQL Editor > Preview remote files while typing}}. If that setting is {{ui:Ask first}}, a bar above the status line asks before anything is fetched: {{ui:Allow}} previews remote files in this window from then on, {{ui:Not Now}} leaves the query alone until you change it. A preview never queries a database on a server.

{{menu:Query > Live Preview}} and the {{ui:Live}} button above the editor turn previews on and off. They are the same switch as {{setting:SQL Editor > Preview queries while typing}}.

## Help while you type {#typing}

- **Completion** suggests names as you type: keywords, functions, your tables and columns, and file names inside quotes. Tab or Enter accepts the selected suggestion, Esc closes the list, and Ctrl+Space opens or closes it.
- **Documentation**: hold the pointer over a function, a table or a column to see what it is, or put the cursor in the name and press Shift+F1. Esc closes the card.
- **Signatures**: inside the brackets of a function, a line shows its arguments, with the one you are typing in bold. Shift+Alt+Down and Shift+Alt+Up step through the function's other signatures.
- **Errors** are underlined where they occur, with the message beside the line. When {{app}} knows a fix, {{menu:Query > Apply Fix}} applies it.
- {{menu:Query > Rename…}} renames an alias or a common table expression everywhere in its statement. {{menu:Query > Go to Definition}} jumps to the place in the statement where the name under the cursor is defined, and shows a table or a view in the sidebar.

## Results {#results}

A result is shown in a grid that loads rows as you scroll. Click a column header to sort by that column. {{ui:Chart}} shows the result as a chart ([Charts](help:charts)).

Click a cell to select it. To select a rectangle of cells, drag, or hold Shift and click or use the arrow keys. Click a row's number to select the row; Ctrl+A selects everything. Ctrl+C copies the selection, and the right-click menu copies it in other forms: {{ui:Copy with Column Names}}, {{ui:Copy as CSV}}, {{ui:Copy as Markdown}}, {{ui:Copy as SQL INSERT}} and, for a single column, {{ui:Copy as IN (…) List}}. The line below the grid shows what is selected, with the count, sum and average of the selected numbers. Drag the line between two column headers to change a column's width; double-click it to fit the column to its content.

Double-click a cell, or press Space, to see its whole value, with buttons to copy it ({{ui:Inspect Value}} in the right-click menu).

A list, a struct or a map is shown as a short summary in its cell. Click it, or press the Right arrow, to unfold it below its row, one line for each item or field; a line that contains more unfolds the same way. A long list shows its first fifty items and a line that shows more. The Left arrow folds it again.

A geometry has a small drawing of its shape in its cell. Click the drawing, or press Space, to open a map below the row: drag it to move it, hold Ctrl and turn the mouse wheel to zoom, and drag its lower edge to change its height; its buttons zoom, fit the shapes into view, and open the map in its own window. {{ui:Show on Map}} in the right-click menu puts the geometries of all selected cells on one map. {{app}} draws the map itself from map data that is part of the app; nothing is sent anywhere.

A preview is replaced as you go on typing. {{menu:Query > Keep Result}} keeps the preview that is on screen, as a pinned card in the strip above the result. The results of statements that you run are kept automatically.

Every run adds a card to the strip above the result. Click a card to see that result again; Esc in the grid goes back to the latest one. {{menu:Query > Show Older Result}}, {{menu:Query > Show Newer Result}} and {{menu:Query > Show Latest Result}} step through them. A card's menu runs its statement again, copies its SQL, puts it into the editor, pins the result (a pinned result stays when the others are cleared) or removes it. {{menu:Query > Clear Results}} removes all results except the pinned ones. Earlier results are kept as long as the window is open.

## The status line and the load bars {#load}

The line at the foot of the SQL view says what is shown: whether it is a preview or a run, how many rows and columns it has and how long it took, or why a statement is not previewed.

At its right end are three thin bars. They show how hard {{app}} itself is working, and nothing else on this computer: this window's program and the helper programs it started, such as the model and the DuckDB client of the terminal. While {{app}} is not working, the bars are three short ticks. The same bars are under the input in Ask. Every window shows its own load.

- The first bar is the **processor**: the processor time {{app}} uses, against all cores of this computer. A full bar means every core is busy with {{app}}.
- The second bar is **memory**: the memory {{app}} has taken for itself, against all the memory of this computer. It turns to a warm colour while {{app}} holds more than {{load.warning}} of it. That is the only colour the bars ever have.
- The third bar is the **disk**, in two lines. The upper line grows to the right with what {{app}} reads, the lower line grows to the left with what it writes. Each is full at {{load.disk-rate}}. Windows counts here everything a program reads and writes, so the little that passes between {{app}} and its helpers is in it too; a model that its helper loads is read in a way that Windows does not count.

Click the bars, or press Enter or Space with the keyboard on them, for the numbers and the last {{load.minute}} of each. Rest the pointer on a bar to read its value. The bars move smoothly from one reading to the next, {{load.per-second}} times a second; with animation effects switched off in the settings of Windows they are set without moving. In a high-contrast theme they have the theme's colours. Nothing is measured while the window is minimized or shows no bars, and what is measured is not stored or sent anywhere. {{setting:General > Show the load of dux}} switches the bars off ([Settings](help:settings#general)).

## Column statistics {#columns}

{{menu:View > Show Column Explorer}}, or {{ui:Columns}} above the editor, opens a panel beside the result with one card for each column: how many values are missing, how many are distinct, the range, the most common values and a small histogram. Click a card to select its column. The panel needs room: it is hidden while the window is narrow and comes back when you make the window wider.

## Formatting {#format}

{{menu:Query > Format SQL}} formats the statement the cursor is in, or the selected statements; {{menu:Query > Format All SQL}} formats the whole tab. The editor can also format automatically: while you type, when a statement ends, or when it is run. Choose when, and how keywords are written, in the menu of the {{ui:Format}} button or in [Settings](help:settings#sql-editor).

## Editing {#editing}

- When you type an opening bracket or quote, the closing one is added for you, unless you turn that off in Settings.
- Ctrl+/ turns the line into a comment, or a comment back into a line.
- Tab and Shift+Tab indent the selected lines, or move them back out.
- Alt+Down and Alt+Up go to the next or the previous statement; {{menu:Query > Select Statement}} selects the one the cursor is in.
- Shift+Alt+Right extends the selection by the statement's structure (the name, the expression, the clause, the statement); Shift+Alt+Left shrinks it again. Ctrl+Shift+\ jumps to the matching bracket.
- {{menu:Edit > Find > Find…}} and {{menu:Edit > Find > Replace…}} open the find bar; F3 and Shift+F3 go to the next and the previous match.
- {{menu:Edit > Find > Use Selection for Find}} ({{key:Edit > Find > Use Selection for Find}}) searches for the selected text without opening the find bar: select a name, press the shortcut, and F3 goes to its next match. The selection has to be inside one line.
- {{menu:View > Bigger}} and {{menu:View > Smaller}} change the size of the text; {{menu:View > Default Size}} resets it.

## Tabs {#tabs}

{{menu:File > New Tab}} opens a query tab, {{menu:File > Close Tab}} closes it, and {{menu:File > Reopen Closed Query Tab}} brings back the tab you closed last. {{menu:Query > Rename Query Tab…}} gives a tab a name. {{menu:Query > Show Next Query Tab}} and {{menu:Query > Show Previous Query Tab}} switch between tabs. Tabs and their text are kept with the window and come back the next time ([Your files](help:files#kept)).

## The sidebar {#sidebar}

The sidebar lists databases, schemas, tables, views and columns. Click a table to see its summary in a tab: its columns, each with the share of missing values, the number of different values, the range, and a small drawing of how the values are distributed (a histogram for numbers and dates, the most frequent values for text), and its first rows. Double-click it, or press Enter, to query it. The right-click menu has more: query in a new tab, copy the name, copy a SELECT statement. Drag a name from the sidebar into the editor to insert it where you drop it.
