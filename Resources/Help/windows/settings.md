# Settings

{{menu:dux > Settings…}} opens Settings as a page over the window. Press Esc, or click the arrow at the top left, to go back. Settings has four sections. Every change takes effect immediately and is saved. The ? beside a section's name opens this page at the part about that section.

## General {#general}

- {{setting:General > Appearance}} is {{ui:System}}, {{ui:Light}} or {{ui:Dark}}. System follows the setting in Windows. You can make the same choice in the menu, under {{menu:View > Appearance > System}}.
- {{setting:General > Text size}} sets the size of the text in the SQL editor, from {{text.smallest}} to {{text.largest}} points. The default is {{text.default}}.
- {{setting:General > When dux opens}} is {{ui:Restore windows and tabs from last time}} or {{ui:Start with a new window}}. Restoring brings back your windows with their query tabs, their text and their conversations ([Your files](help:files#kept)). If you start with a new window, {{menu:File > Reopen Windows from Last Session}} brings the others back.
- {{setting:General > Open new windows in}} chooses whether a new window opens with the editor or with the terminal.
- {{setting:General > Confirm before closing a running session}} asks before you leave or close a terminal in which DuckDB is still running.
- {{setting:General > Show the load of dux}} shows three thin bars at the right end of the status line and under the input in Ask: the processor, memory and disk load of {{app}} itself ([The SQL editor](help:editor#load)). When it is off, nothing is measured.
- {{setting:General > Check for updates automatically}}: when it is on, an installed copy of {{app}} checks for a new version about once a day ([Updates](help:updates)). The same switch is in the dux menu.

## Ask {#ask}

The list at the top shows the models and which one is in use, with buttons to download, use and delete them ([The local model](help:model)).

- {{setting:Ask > Hide the query log in Ask}}: when it is off, every answer shows the statements that were run, with what came back. When it is on, they are folded to one line that opens with a click.
- {{setting:Ask > Clear Unpacked Files}} deletes the copies of archives that {{app}} unpacked in order to read them ([Your files](help:files#archives)). They are unpacked again when needed.

## SQL Editor {#sql-editor}

- {{setting:SQL Editor > Preview queries while typing}} is the live preview ([The SQL editor](help:editor#live-preview)); the {{ui:Live}} button above the editor is the same switch. Below it, {{setting:SQL Editor > Rows of a live preview}} and {{setting:SQL Editor > Time budget of a live preview}} set how many rows a preview shows and how long it may take; the defaults are {{preview.rows}} rows and {{preview.time}}. They are greyed out while the preview is off.
- {{setting:SQL Editor > Preview remote files while typing}} is {{ui:On}}, {{ui:Ask first}} or {{ui:Off}}. It chooses whether a query that reads a file from the web is previewed as you type ([Privacy and security](help:privacy#remote)). With {{ui:Ask first}}, such a query is not previewed until you agree: a bar above the status line asks. {{ui:Allow}} previews remote files in this window from then on; {{ui:Not Now}} leaves the query alone until you change it. You can always run the query to see its result.
- {{setting:SQL Editor > Format SQL}} chooses when the editor formats your SQL automatically: {{ui:While typing}}, {{ui:When a statement ends (;)}}, {{ui:When a statement is run}}, or only when you ask for it.
- {{setting:SQL Editor > Keywords}} writes keywords in {{ui:UPPER CASE}}, in {{ui:lower case}}, or leaves them {{ui:As typed}}.
- {{setting:SQL Editor > Format pasted statements}} formats SQL when you paste it.
- {{setting:SQL Editor > Show documentation when the pointer rests on a name}}, {{setting:SQL Editor > Show a function’s signature while typing its arguments}} and {{setting:SQL Editor > Close brackets and quotes automatically}} turn three of the editor's aids on and off.

The menu of the {{ui:Format}} button above the editor has the same choices for when and how SQL is formatted.

## Data {#data}

- {{setting:Data > Reattach databases from the last session}} attaches the databases that were attached to a window again when the window comes back. Databases on a server are attached again only if you allow it.
- {{setting:Data > Keep scratch databases on disk between launches}}: when it is off, a new database that has not been saved to a file is kept in memory, which is fast, but its tables are lost when the app closes. When it is on, the database is a file in the app's own folder, and its tables come back. The setting applies to windows that you open afterwards.
- {{setting:Data > Show the Column Explorer beside results}} shows statistics about each column beside a result. It is the same switch as {{menu:View > Show Column Explorer}}.
- {{setting:Data > Keep previous results up to}} limits the memory that a window's earlier results may use. When they need more, the rows of the oldest results are dropped first; a pinned result keeps its rows.
- {{setting:Data > Install core extensions automatically when a query needs them}}: when it is off, a query that needs an extension fails until you install the extension yourself. The setting applies to windows that you open afterwards.
