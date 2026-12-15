# Settings

{{menu:dux > Settings…}} opens Settings as a page over the window; Esc, or the arrow at its top left, goes back. It has four sections; every change applies at once and is kept. The ? beside a section's name opens this page at its part.

## General {#general}

- {{setting:General > Appearance}} is {{ui:System}}, {{ui:Light}} or {{ui:Dark}}. System follows Windows. The same choice is in the menu, under {{menu:View > Appearance > System}}.
- {{setting:General > Text size}} sets the text of the SQL editor. It goes from {{text.smallest}} to {{text.largest}} points and is {{text.default}} as it comes.
- {{setting:General > Open new windows in}} decides whether a new window opens with the editor or with the terminal.
- {{setting:General > Confirm before closing a running session}} asks before a terminal whose DuckDB is still running is left or closed.
- {{setting:General > Check for updates automatically}}: on, an installed {{app}} looks for a new version about once a day ([Updates](help:updates)). The same switch is in the dux menu.

## Ask {#ask}

The list at the top shows the models: which one answers, with buttons to download, use and delete them ([The local model](help:model)).

- {{setting:Ask > Hide the query log in Ask}}: off, every answer shows the statements that were run, with what came back. On, they are folded to one line that opens with a click.
- {{setting:Ask > Clear Unpacked Files}} removes the copies of archives that {{app}} unpacked to look into them ([Your files](help:files#archives)). They are unpacked again when needed.

## SQL Editor {#sql-editor}

- {{setting:SQL Editor > Preview queries while typing}} is the live preview ([The SQL editor](help:editor#live-preview)); the {{ui:Live}} button over the editor is the same switch. Under it, {{setting:SQL Editor > Rows of a live preview}} and {{setting:SQL Editor > Time budget of a live preview}} say how many rows a preview shows and how long it may take: {{preview.rows}} rows within {{preview.time}} as it comes. They rest while the preview is off.
- {{setting:SQL Editor > Preview remote files while typing}} is {{ui:On}}, {{ui:Ask first}} or {{ui:Off}}. It decides whether a query that reads a file from the web is previewed as you type ([Privacy and security](help:privacy#remote)). With {{ui:Ask first}} such a query is not previewed, and a line under the editor says so; run it to see its result.
- {{setting:SQL Editor > Format SQL}} decides when the editor lays your SQL out by itself: {{ui:While typing}}, {{ui:When a statement ends (;)}}, {{ui:When a statement is run}}, or only when you ask for it.
- {{setting:SQL Editor > Keywords}} writes keywords in {{ui:UPPER CASE}}, in {{ui:lower case}}, or leaves them {{ui:As typed}}.
- {{setting:SQL Editor > Format pasted statements}} lays out SQL that you paste.
- {{setting:SQL Editor > Show documentation when the pointer rests on a name}}, {{setting:SQL Editor > Show a function’s signature while typing its arguments}} and {{setting:SQL Editor > Close brackets and quotes automatically}} switch three of the editor's helps off and on.

When and how SQL is formatted is also in the menu of the {{ui:Format}} button over the editor.

## Data {#data}

- {{setting:Data > Show the Column Explorer beside results}} opens the column statistics beside a result. It is the same switch as {{menu:View > Show Column Explorer}}.
- {{setting:Data > Keep previous results up to}} limits the memory that the earlier results of a window may use. When they need more, the oldest give their rows back first; a pinned result keeps its rows.
- {{setting:Data > Install core extensions automatically when a query needs them}}: off, a query that needs an extension fails until you install the extension yourself. It applies to windows opened from then on.

## What the Mac has more {#mac}

{{app}} for the Mac has settings for things that the window for Windows does not do yet: the font, bringing windows and tabs back when the app opens, the markers that preview one part of a query and keeping results between launches. They appear here when the features do.
