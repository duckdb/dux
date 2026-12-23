# dux for Windows: for developers

dux for Windows is the same app as on the Mac with a window made for Windows. This page says how it is put
together, how to build and test it, and how to check a change by looking at the window.

## How it is put together

| Part | Where | What it is |
| --- | --- | --- |
| The window | `Windows/DUX` | A WinUI 3 program in C# (Windows App SDK, .NET 8), not packaged, with .NET and the Windows App SDK beside it. Views and nothing else: no SQL, no model, no file handling. |
| The core | `Sources/DuxCore` | A library with a C interface (`DuxCore.dll`), built from this Swift package. It holds the engine (`DuckDBEngine`), the same models as the Mac app's windows (`Workbench`), asking (`Assistant`, `AssistantLlama`), charts (`VegaLite`, drawn with GDI+ through `CWinGraphics`) and Terminal mode (the system's pseudo-console and the terminal emulation). |
| Updates | `Windows/DUX/Updates`, `Windows/UpdateFeed` | Looking for a new version, checking it, installing it; and the tool that writes and signs the feed. See "Updates". |
| The installer | `Windows/Installer/DUX.wxs` | A Windows Installer package for one person, one for x64 and one for ARM64. |
| The build | `scripts/build-windows.ps1` | Fetches or builds everything, pinned and checked. Its head says what each step does. |
| Looking at the window | `scripts/windows-ui` | `drive.ps1` works the window from outside, `prove.ps1` runs the scenes in `steps/`. |

There is no web view, no inference outside the computer, one copy of DuckDB, and only DuckDB's public interface.

### The interface between window and core

Five functions (`Sources/DuxCore/Entry.swift`, `Windows/DUX/Core.cs`), all called on the window's thread, which is
the process's main thread and the core's main actor:

- `dux_launch(argumentsJSON)` is asked first: is this copy of the program a window, or has it handed what it
  was started with to a window that is there (below, "Files, windows and what is kept")? Then the program ends.
- `dux_start(argumentsJSON, callback)` starts the core; the callback gets events.
- `dux_call(commandJSON)` is a command: `{"cmd": "run"}`, `{"cmd": "setText", "text": "…"}`. The answer is JSON.
- `dux_pump()` lets the core's waiting work run. The window calls it on a timer.
- `dux_free`, `dux_last_error`.

The window holds no state of its own beyond what is on screen. The core says `{"event": "state"}` when something
changed; the window then asks for the state (`{"cmd": "state"}`) and shows it (`MainWindow.Render`). What is large
or slow comes as an event of its own: `grid` (a result's rows or widths changed), `chart` (a picture file),
`map`, `terminal`. A result is named by its target: `sql` (the editor's), `ask:<id>` (one of an answer's),
`summary` (a table's rows).

### The result grid

`ResultGrid.cs` is a grid of its own, not a list control: it has views only for the rows in sight (a pool of
row views that are filled again as the grid moves, and only the columns in sight in each), scrolls by row and
not by pixel height (a result of millions of rows has no tall panel behind it), and rows are as high as what
is folded out under them. What it shows and what the keyboard and the pointer do is not decided in C#: the
core holds, for each target, a `Workbench.GridSession` (`Sources/DuxCore/GridCore.swift`), which is the Mac
grid's rules without a view: the pages of rows (`ResultPageCache`), the selection as one rectangle
(`GridSelection`), the widths (fitted to the first rows, grown as more are seen, kept once set by hand), what
is folded out (`InlineNestedGrid`, `GeometryCells`), the selection's numbers for the status line, and what a
key does. The window asks for the rows in sight (`gridRows`), tells what was pressed (`gridPointer`, `gridKey`,
`gridToggle`, `gridWidth`, `gridFit`) and draws the answer. The head of `GridCore.swift` lists the commands.

- **Nested values.** A list, a struct, a map or a VARIANT is a summary in its cell
  (`NestedFormatter.summary`) with a mark that folds it out under its row, line by line, a list's first fifty
  items and a line that shows more. A click on the cell or a line, Space or Enter, Right and Left fold; Alt
  with the click folds all levels (Alt with Left or Right is the Query menu's, in the grid too); Up and Down go
  through the lines.
- **Geometries.** A geometry's cell has a small drawing of its shape (`GeometrySketch`, drawn as a XAML path)
  and what it is. A click on the drawing, or Space, opens the map under the row (`MapPanel`, below); its lower
  edge is dragged to make it higher; it opens in a window of its own; "Show on Map" in the grid's menu shows
  the selected cells' geometries on one map.
- **Selection and copying.** A click, Shift with a click or the arrows, a drag, the row's number, Ctrl+A,
  Ctrl with an arrow to the edge, Page Up and Down, Home and End. The menu has the Mac's commands: Copy
  (Ctrl+C, tab-separated), Copy with Column Names (Ctrl+Shift+C), as CSV, as Markdown, as SQL INSERT, as an
  IN (…) list, Inspect Value, Show on Map. The text is made by `SelectionCopy` and put on the clipboard by
  the core (it can be hundreds of megabytes, and does not travel through the window); a long copy shows its
  progress and can be cancelled.
- **Sorting and widths.** A click on a header sorts by the engine: ascending, descending, as it came. A
  divider is dragged; a double click fits the column to the rows in sight. Widths are fitted by counting
  characters, as the Mac's first fit is; a word of wide letters can be cut by a few points until its divider is
  dragged.
- **A value whole.** A double click, Space or Enter on a cell that does not fold: a flyout with the value as
  text, or as an outline for a nested one, with "Copy value" and "Copy path" (`Workbench.CellInspection`,
  `CellInspector.cs`).
- **Earlier results.** Every run leaves a card in the strip over the result (`ResultStripBar.cs`; the entries
  and their words are `Workbench.ResultHistory` and `ResultStrip`, `Sources/DuxCore/HistoryCore.swift`
  describes them): "Latest" first, then the newest the strip has room for, and the list of all at its end.
  A click shows that result again, Escape in the grid goes back to the latest; a card's menu runs its
  statement again, copies its SQL, inserts it into the editor, pins or removes it. Query > Show Older Result,
  Show Newer Result and Show Latest Result are Alt+Left, Alt+Right and Alt+Home. A live preview leaves no
  card by itself: Query > Keep Result (Ctrl+D) keeps the one on screen, pinned, under the statement the cursor
  is in (`QueryTabModel.keepPreview`, as the Mac's ⌘D). Settings >
  "Keep previous results up to" is the memory they may use. They are kept while the window is open.

With `DUX_GRID_TIMING` set to a file's name the grid writes a line for each layout and for each frame that
came late while it moved; scene 32 uses it for a result of a hundred thousand rows.

What a view shows is made in `Workbench`, as values, by code that both the Mac's tests and the Windows tests
run: `AskOutline` (a conversation: questions, steps with their statements, text, results, proposals, what
waits), `AskStart` (the start page), `SidebarOutline` (the tree of databases, its menus, what a click does) and
`SummaryOutline` (a table's summary). The wording and the rules are the Mac's; `Sources/DuxCore/AskCore.swift`
and `SidebarCore.swift` put them into the state and take the commands; the views are `AskPane.cs`,
`TurnView.cs`, `SidebarPane.cs` and `SummaryPane.cs`.

The sources of an answer (the passages of the documentation it cites) are buttons under its text. A click asks
the core for the passage (`askSource`), which reads it from the documentation pack beside the program
(`Assistant\docs.duckdb`, the one the model looks things up in) and tells it as the event `askSource`: the heading,
the text as prose and where it is from, made by `AskOutline.passage`, whose line about the documentation the Mac's
popover shows too. The window shows it in a flyout at the source (`TurnView.ShowPassage`); nothing leaves the
computer, and no browser is opened. Answers played from a file (`DUX_ASK_SCRIPT`) read the same pack. The ids are
`Ask.Source.<turn>.<n>` and, of the open passage, `Ask.Passage.Heading`, `Ask.Passage.Text.<n>` and
`Ask.Passage.Source`.

A window's conversations are a list here, not a strip of tabs: "Conversations" under the question's field, shown
when there is more than one. Under the list's names stand the commands for the one in front, which
`AskOutline.conversations` makes with the list: "Rename…" (a dialog; an empty name gives the conversation its first
question back, the Mac's rule), "Move Up" and "Move Down" (a place at a time, where the Mac's tab is dragged;
`moveConversationInFront` in `Sources/Workbench/Ask/AskWindow.swift`, and the conversation stays in front), and
"Close This Conversation". The commands are `askRename` and `askMove`. With Ask in front the Query menu's "Rename
Query Tab…" reads "Rename Conversation…" and names the conversation, as on the Mac. Names and order are kept with
the window. The ids are `Ask.Conversation.<n>` (a line of the list), `Ask.Conversation.Rename`, `.MoveUp`,
`.MoveDown`, `.Close`, and `Ask.Rename.Name` (the dialog's field).

The editor's result has two sides, as on the Mac: a switch at its head ("Results | Execution", kept with the tab)
shows its rows, or how the statement that is shown was run. The Execution side (`Windows/DUX/ExecutionView.cs`)
draws what `Sources/DuxCore/TraceCore.swift` describes (the command `execution`) from `Workbench`'s
`ProfileGraph`, with the measures of a box in the window's fonts: the figures of the statement, its operators as
boxes in a tree with the lines between them, each box in the colour of its share of the time, and beside the
tree the list of where the time went. A click (or Enter) on a box opens what DuckDB says about the operator, one
on a run of cheap operators shows each of them, one on a row of the list brings its box into sight; what is open
and what is marked is the core's (`Workbench.ProfileTreeState`, which the Mac's view draws by too). "Fit" and
"100%" set the size of the tree (Ctrl and the wheel go further), "Copy as Text" puts the operators with their
numbers on the clipboard. A statement without a trace (one that failed, a tab in which nothing was run) has a
sentence there instead. There is no live preview on Windows yet, so the trace is always that of a run; the
progress of a running statement per pipeline is not shown on either platform.

To add a feature:

1. If its logic is in the Mac app's AppKit code, move the part that has nothing to do with the screen into
   `Workbench` (the Mac's tests must still pass), so that both windows use it.
2. In `Core.swift`, add what the window must know to the state, and a command for what it can do. Keep to JSON
   values; no pointers cross the interface.
3. In `Windows/DUX`, add the view. Give every control a person can act on an `AutomationProperties.AutomationId`
   (`Sql.Run`, `Ask.Input`) and a name: screen readers use them, and so do the scenes.
4. Add a test of the command to `Tests/DuxCoreTests`, and steps to a scene in `scripts/windows-ui/steps`.

### The SQL editor

The text is in the system's own text box (`Windows/DUX/SqlEditor.cs`), so typing, the input methods, selection,
the clipboard, undo, the context menu and what a screen reader reads are the system's. The box does not paint
its letters; the editor paints them over it in the colours of their tokens, each line where the box says it
stands (`GetRectFromCharacterIndex`), and only the lines on screen. Around it are the line numbers, the marks of
statements that were run, the band of the cursor's line and the mark of an error. In high contrast the box paints
its own letters in the system's colours and nothing is coloured.

Everything the editor knows about SQL is the core's (`Sources/DuxCore/Editing.swift`), which keeps an
`EditorSession` (`Sources/Workbench/Editor/EditorSession.swift`) for every tab. The session has the Mac editor's
rules on the same code (`SyntaxSnapshot`, `SyntaxColoring`, `EditorCommands`, `EngineFormatter`,
`ExecutionLedger`): the window says what changed (`edit`) and where the cursor is (`caret`), and gets back the
change to make, which it makes through the box's selection so that Undo takes it back as one step. The colours
are `EditorPalette` (the Mac's palette; a test holds the two together).

Beside every session the core keeps an `EditorAssistant` (`Sources/Workbench/Editor/EditorAssistant.swift`): what
stands beside the text. It has the Mac editor's `CompletionController`, `LiveQueryController`, `FunctionLookup`
and `NameLookup`, and the rules the Mac's view controller has around them, so the window only draws
(`Windows/DUX/EditorPopups.cs`) and passes keys on:

- **Suggestions.** The list comes while a word is typed (tables, columns after a dot, functions, keywords, the
  files of a folder inside a quoted path), ranked as on the Mac. It stands under the word, follows the text, and is
  a list with items to UI Automation; the row that is chosen is also announced. Up, Down, Page Up and Page Down
  move in it, Tab takes the row, Enter takes it once the person has looked at the list (moved in it or typed on),
  Esc dismisses it, Ctrl+Space calls it and sends it away. A dot, a comma, a space or an opening bracket takes
  the row that was chosen with the arrows first. A click takes a row.
- **Signatures.** Inside the brackets of a call, a card shows the function's signature with the argument that
  is being written in bold (and said in words in its accessible name). It stands above the line that is being
  typed with the line before it left free, so that both can be read; under the line where there is no room above. Shift+Alt+Down and
  Shift+Alt+Up go through the function's other signatures. Esc sends it away.
- **What a name is.** The pointer at rest on a function, a table or a column, or Shift+F1 with the cursor in it,
  shows the same card with what the name is. (F1 alone is dux Help everywhere in the window, as ⌘? is on the
  Mac, where the editor's own key is the help's key with one more held, ⌃⌘?.)
- **Live preview.** A query is run while it is written (as the Mac does it: limited, never a statement that
  changes something) and its rows are in the result pane; the status line says "Preview". The status line is at
  the foot of the view, as wide as the window: it takes a second line in a narrow window before anything is cut.
  For a statement that is not previewed it says why, and while the rows of an earlier preview are still there
  they are dimmed and the line says that they are those of the last preview. What DuckDB says is
  wrong is marked where it is while typing, with the fix when DuckDB proposes one. A query on a table that a
  statement further up would make is not an error: that statement gets a mark in the margin ("needed"), the status
  line says what the query depends on, and a button runs the statements above. The Live button in the row at the
  top turns it off and on; Query > Live Preview (Ctrl+Shift+L) and the line "Preview queries while typing" of
  Settings are the same switch, and the rows and the time of a preview and whether remote files are previewed
  are the lines under it.
- **A part of a statement.** The preview can be of one part of the statement: a CTE, a subquery, one branch of a
  UNION, an item of a select list. Which part is `Workbench.PreviewTargeting`, the Mac editor's own, which the
  `EditorAssistant` keeps beside the preview: Ctrl+Shift+Down steps in towards the cursor (the Mac's ⌃⌘↓),
  Ctrl+Shift+Up out again, a click with Ctrl (the Mac's ⌘) takes the innermost part there, Esc goes back to the
  whole statement. What was chosen stays while the cursor moves and while its statement is typed in, an edit
  outside its statement gives it up, and it is kept with the tab. Under the text a line of crumbs says what the
  preview is of ("Preview of whole query › totals"; `Sql.PreviewOf`, `Sql.Crumb.<n>`), each crumb a button; the
  line is there while the statement has parts. The part is tinted in the text with a bar in the margin, and the
  status line names it ("Preview of CTE totals · 4 rows"). A part that cannot run alone (it uses columns of the
  query around it) falls back to the whole query, and the status line says so.
- **A table's summary.** Each column's line ends with how its values are spread ("Distribution"): the histogram
  of a number or a date, or the most frequent values of anything else as shares of one bar, where some value
  occurs more than once. Which it is, and what it says in words (the name of `Summary.Distribution.<line>` and
  its tooltip), is `ColumnSpread` in Workbench, which the Mac's view draws from too.
- **Remote files.** With "Preview remote files while typing" at "Ask first" (Settings) a query that reads a file
  from the web is not previewed and nothing is fetched: a bar over the status line asks ("Preview reads from
  https://…", `Sql.Consent`), as on the Mac. "Allow" previews remote files in this window from now on (the
  setting stays as it is: `PreviewPolicy.allowingRemotePreviews`, which the Mac's window asks too; the command is
  `remoteConsent`); "Not Now" leaves the statement alone until it is edited (`QueryTabModel.consentDeclined`).
- **The cursor's ways.** See the keys below. Go to Definition (F12) on a name the statement defines itself (a
  CTE, an alias) selects the place where it is defined; on a table or a view of the catalog it shows that table
  in the sidebar, as on the Mac (`QueryNavigation.definition`, which the Mac's editor asks too): the sidebar
  comes when it was hidden, what the table stands in is opened, a filter that hides it is cleared
  (`SidebarOutline.reveal`), and its row is selected and scrolled into sight. The keyboard stays in the editor
  and no summary opens. Files dragged into the text write what the Mac writes (`FROM
  'path'` in an empty statement, the quoted path elsewhere); a table or a column dragged out of the sidebar
  writes its name.

Nothing of this is on the path of a keystroke: the list and the preview are asked for after the letter is on
screen, their answers come as an event (`editor`) and through the state, and the state carries the tab's text
only when the window does not have it (`textHave`, `textId`).

| Keys | What they do |
| --- | --- |
| Ctrl+Enter, F5 | Run the statement the cursor is in, or every statement the selection touches |
| Ctrl+Shift+Enter | Run All |
| Esc while something runs, Ctrl+Break | Cancel |
| Ctrl+Shift+F | Format SQL: the statement of the cursor, or those of the selection |
| Shift+Alt+F | Format All SQL |
| Ctrl+/ | Make the line a comment, or the comment a line again |
| Tab, Shift+Tab | Move the selected lines in or out |
| Alt+Down, Alt+Up | Go to the next or the previous statement |
| Ctrl+F, Ctrl+H, F3, Shift+F3 | Find, replace, the next and the previous place |
| Ctrl+F3 | Use Selection for Find: what is selected becomes what is looked for, and nothing else happens |
| Ctrl+Plus, Ctrl+Minus, Ctrl+0 | Larger, smaller, the usual size of the letters |
| Ctrl+Space | The list of suggestions, or away with it |
| Alt+Enter, Ctrl+. | Apply the fix of the error the cursor is in |
| Shift+F1 | What the name under the cursor is |
| F2 | Rename the alias, the CTE or the column alias under the cursor, everywhere in its statement |
| F12 | Go to where the name under the cursor is defined in the statement |
| Ctrl+Shift+\ | Go to the bracket's partner |
| Shift+Alt+Right, Shift+Alt+Left | Select more by the statement's structure, and less again |
| Shift+Alt+Down, Shift+Alt+Up | The next and the previous signature of a function |
| Ctrl+Shift+Down, Ctrl+Shift+Up | The preview steps into the statement, towards the cursor (a CTE, a subquery, a branch of a UNION alone), and out again |
| Ctrl with a click | The innermost part of the statement there is previewed alone |

No key is Ctrl+Alt with a letter: that is AltGr, which types characters on many keyboards. The Format button's
menu has when the editor formats by itself (while typing, as on the Mac, unless chosen otherwise).

### The Column Explorer

Beside the editor's result stands the Column Explorer (`Windows/DUX/ColumnExplorer.cs`, put in its place by
`MainWindow.Explorer.cs`): one card for each column, with the share of NULLs, the number of distinct values, the
mean and the range, and a histogram for numbers and dates or the most frequent values for text. The numbers are
computed by the engine, in the background, through the Mac's own model (`StatisticsModel`), only while the
explorer is in sight, and histograms only for the cards in sight. What a card says, every number as text and
how long every bar is, is made by `ColumnCardOutline` and `ExplorerOutline` in `Workbench`, which the Mac's view
draws from as well; `Sources/DuxCore/ExplorerCore.swift` hands them to the window (`explorer`, and the event
`explorer` when numbers arrive), and the window only draws: a list whose rows are the cards, so a result of
hundreds of columns makes the cards in sight. A click on a card, or Enter or Space on it, selects its column in
the grid and brings it into sight; a column selected in the grid marks its card. The button "Columns" over the
editor, Ctrl+I, View > Show Column Explorer and the line of Settings "Show the Column Explorer beside results"
are one switch, the setting the Mac keeps under the same name. As on the Mac the explorer is shown when it is
wanted, the result has rows, the tab shows the rows and not the Execution side, and the place for a result is
at least 640 wide (`ExplorerOutline.isShown`: the
window says how wide that place is, the core says whether the explorer is there). Its width is fixed; the Mac's
can be dragged.

A result of an answer has the same cards: "Columns" under its rows (`Ask.Columns.<place>`, offered by
`AskOutline` when the rows are kept and the result is not a single value) opens a second `ColumnExplorer` in a
flyout at the button (`TurnView.cs`, `DataView.ShowExplorer`), as the Mac's popover does: 290 wide and as high as
its cards, to a limit (`ExplorerOutline.popoverWidth` and `popoverHeight`, which the Mac's popover is measured by
too). The core keeps one `StatisticsModel` for it (`answerModel` in `ExplorerCore.swift`): `explorerOpen` with
`"target":"ask:r3"` shows the result and starts computing, `explorer`, `explorerVisible` and `explorerRetry` with
that target are about it, the event `explorer` with the target says that numbers arrived, and `explorerClose`
(sent however the flyout closed) ends the computing. One is open at a time; a result that was run again is
followed, and one whose rows went answers `gone`, which closes the flyout. A card that is chosen selects its
column in the answer's rows when they are shown, and the column selected there is the card that is marked. This
explorer does not depend on the setting or on the window's width. Its ids are `Ask.Explorer` and what follows it
as beside the editor (`Ask.Explorer.Title`, `.Basis`, `.Card.<n>`, …).

### Around the modes: the menu, Settings, the help, About, the models

A WinUI window has no menu bar. The Mac's commands are in one menu behind the button with the three dots at the
right of the title bar (F10 opens it), in the Mac's menus as menus inside it: dux, File, Edit, Query, View,
DuckDB, Help. So a command has the same path on both platforms, and the help can name it. Which commands there
are, where they stand, and their keys on both platforms is one list, `AppCommands` in
`Sources/Workbench/Commands/AppCommands.swift`. A test on the Mac holds it against the menu bar the Mac app
builds (`Tests/AppTests/HelpTests.swift`), command by command and key by key; the window for Windows builds its
menu and its keys from it (`MainWindow.Around.cs`). A command says what it is on Windows: in the menu (with keys,
and whether the menu has to listen for them or the editor already does), the system's (minimise, quit), the
Mac's only, not built yet (with what it waits for), or a place another part fills.

| Keys on Windows | Command | On the Mac |
| --- | --- | --- |
| F10 | The menu | the menu bar |
| Ctrl+, | Settings… | ⌘, |
| F1 | dux Help | ⌘? |
| Ctrl+N, Ctrl+Shift+N | New Window, New Terminal Window | ⌘N, ⌥⌘N |
| Ctrl+T, Ctrl+W, Ctrl+Shift+T | New Tab, Close Tab, Reopen Closed Query Tab | ⌘T, ⌘W, ⌥⌘T |
| Ctrl+O | Open… | ⌘O |
| Ctrl+S, Ctrl+Shift+S | Save Database… (a database that is not a file yet), Save Database As… | ⌘S, ⇧⌘S |
| Ctrl+Shift+W (and Alt+F4) | Close Window | ⇧⌘W |
| Ctrl+Z, Ctrl+Y | Undo, Redo | ⌘Z, ⇧⌘Z |
| Ctrl+Tab, Ctrl+Shift+Tab | Show Next, Previous Query Tab | ⌃⇥, ⌃⇧⇥ |
| Ctrl+Shift+L | Live Preview | ⇧⌘L |
| Ctrl+D | Keep Result (the live preview on screen becomes a pinned card of the strip) | ⌘D |
| F2, F12, Alt+Enter or Ctrl+. | Rename…, Go to Definition, Apply Fix (the editor's keys) | none, ⌃⌘J, ⌥↩ |
| Ctrl+1, Ctrl+2, Ctrl+3 | Ask, SQL, Terminal | ⌘1 (Editor), ⌘2 (Terminal) |
| Ctrl+I | Show or Hide Column Explorer | ⌘I |
| Ctrl+Shift+K | Clear (the terminal's screen and the lines above it) | ⌘K |
| F11 | Full Screen | the system's ⌃⌘F |

The editor's keys are in the table of the section above; the menu names them and does not listen for them a
second time. `AppCommands.keyProblems()` (a test wants it empty) finds a key that is there twice, a key of the
editor's taken for something else, and Ctrl+Alt with a letter; `AppCommands.editorKeys` is the list of the
editor's keys it goes by. F1 is the help's and not the editor's: the editor asks what a name is with Shift+F1.
Ctrl+Shift+E is kept free for the window of extensions. In the terminal the keys go to the client, except the
modes' keys, F1, F10, F11 and Ctrl+Shift+K (Clear; Ctrl+K alone is the client's, which cuts the line with it).

Use Selection for Find does what it does on the Mac: the selection (inside one line: the find field has one
line) becomes the text of the find bar, which stays closed if it was; the keyboard and the selection stay. The
first F3 after it is a step already and shows the bar with the count. Ctrl+F3 is the key because it is the key
of "find what is selected" in Windows editors.

Clear follows `TerminalClear` (`Sources/AppBasics`), the rule of the Mac's terminal: at its prompt the client is
typed Ctrl-L and draws the prompt again; while a statement runs the client reads no key (Ctrl-L would wait and
then take the result away), so the screen is emptied without it. Whether the client is at its prompt is read
off its console, as the Mac reads it off the terminal: the client reads its keys itself there and gives the
console back while it runs a statement. A pseudo-console's owner has two pipes and no console, so
`PseudoConsole` joins the client's console for the moment of the question (`AttachConsole`) and leaves it again.
The screen of a running client is the pseudo-console's first: it is emptied there, as `cls` does it, and the
pseudo-console tells the window, which only forgets the lines above. Emptied in the window alone, the lines
would come back with the next change of the window's size.

Settings and the help are pages over the mode's view (`PageHost` in `MainWindow.xaml`; `SettingsPage.cs`,
`HelpPage.cs`), with a way back at the top left, Esc and Alt+Left. About and the list of models from the menu are
dialogs (`AboutDialog.cs`, `ModelsList.cs`); the same list is the first thing in the Ask section of Settings.

- **Settings.** The lines are values made by `SettingsOutline` (`Sources/Workbench/Settings`): each line with the
  name it is kept under, its words, what it can be set to and whether Windows has it. The Mac's four panes are four
  sections. A setting is kept under the same name as on the Mac, through the same classes (`AppSettings`, now in
  the target `AppBasics`, `WorkbenchSettings`, `AskSettings`). A line whose feature Windows does not have yet is
  not shown; `SettingsOutline.leftOut()` lists them with the reason. `DUX_SETTINGS=<name>` keeps the settings
  under another name (the scenes and the tests use it, so that they never change a person's): Foundation keeps
  such a suite as `<name>.plist` in the account's local application data, whatever `LOCALAPPDATA` says.
- **The help.** The pages for Windows are files of their own, `Resources/Help/windows/*.md`, because they describe
  another window: they are read by the same code as the Mac's (`HelpDocument`), filled with this window's menu
  and the app's own figures, searched by the same search, and shown by the window's own text controls, never by a
  browser. `Tests/WorkbenchTests/AroundTheModesTests.swift` holds them against the menu, the settings and the
  words in the window's code, on both platforms. The build copies them to `Help` beside the program.
- **About.** `AboutOutline` says the version, the DuckDB inside and whose work is in the app; the licences are
  files in `Licenses` beside the program, which the build copies from `ThirdParty`.
- **The models.** `ModelsOutline` gives the list with the Mac's words and buttons (the Mac's list takes its
  buttons from the same code). `DUX_MODEL_CATALOGUE=<file>` offers a list of one's own from an address on this
  computer, for the scenes: `scripts/windows-ui/model-server.ps1` serves small files slowly, or breaks off.
  Which model is offered goes by speed (`ModelChoice.recommended(among:on:)`): this build's helper computes on the
  processor, so the smallest model is the offer and the larger ones say "Will be slow on this computer". A list
  of the scenes is shown as on a computer whose graphics processor takes whole models, so that the scenes look
  the same everywhere; `"compute": "processor"` in the list's file shows it as this build shows the real one.

What of the Mac's window this one has, where a setting or a command depends on it, is said in one place,
`WindowsFeature.present` in `Sources/Workbench/Settings/SettingsOutline.swift` (`livePreview`, `editorHelp`,
`updates`, `session`): naming a feature there brings its lines of Settings and its commands of the menu, in the Mac's places
and words. All four are there. The editor's lines of Settings are written to the preferences the editor reads
(`Editing` in the core), and the core brings the tab's editor in step when one changes. The updater is there. Its commands are made in `MainWindow.xaml` and kept by `MainWindow.Updates.cs`;
when the menu opens they are put into the dux menu, where the list of commands has `app.updates` (dux > Check
for Updates…, the switch, and this copy's version). The line of Settings "Check for updates automatically" is
the same switch, read and written through the updater's own `UpdateSettings`, not through the preferences.

### Files, windows and what is kept

Every window is a process of its own, and there is no process behind them. So what the Mac keeps as one session
(`SessionStore`: the windows, the closed ones, the ones of last time, and for each database its tabs and
conversations) is kept here as one folder for each window, `Session\<key>` in the app's folder of the account's
local application data, each written by the same `SessionStore` with one window in it; the session is the folders
together (`WindowSessions` in `Sources/Workbench/WindowSessions.swift`). The key is the database file's
(`TabStore.key(forFile:)`), or one made for a database that is not a file. A process holds the file `live` in its
folder open for as long as it runs, with its window's handle in it: a folder whose `live` can be opened for
writing has no window. The model of a window (`DatabaseWindowModel`) is the Mac's, with the Mac's store, so tabs,
text, conversations and the sidebar's state are written as on the Mac, within a second of a change; the window
adds its place, its mode and whether its database had tables in memory. A process that is ended from outside
leaves the folder as it was last written, and the next launch brings the window back from it.

What a process becomes when it starts is decided in one place, `WindowLaunch` (shared, tested on both
platforms), from its arguments, the folders, and which of them are live:

| Started | No window is open | Windows are open |
| --- | --- | --- |
| with nothing | the windows of last time (or, with "Start with a new window", a new one; the others wait for File > Reopen Windows from Last Session) | a new window |
| with a database file | the windows of last time, and the database in a window of its own | its window comes forward if it has one, otherwise a window of its own |
| with other files (SQL, data, folders, archives) | the windows of last time; the files go to the one that was in front | they go to the window that was last in front; the process that was started ends |

So a second launch never makes a second window of one database, and never a window for a file of SQL: the
process hands the paths to the window (`WM_COPYDATA` with a mark of the app's, `Placement.cs`) and ends. That is
what the Mac does with a file opened from the Finder while the app runs. Arguments: file paths; `--window <key>`
(the window of that folder), `--terminal`, `--database <file>`.

Closing the last window is what Quit is on the Mac: nothing is asked, and everything comes back, except when
tables in memory would be lost (`CloseQuestion`, with Save Database As…). An answer stands for that closing:
Close closes without the question coming again, and Save Database As… closes the window once the database is in
the file (it stays when no file is chosen or the save fails). Closing one window of several is the
Mac's closing of a window: a database file's window goes without a question, its tabs stay with the file; for a
scratch window the Mac's question (Keep for Later, Discard, Save Database As…). The closed windows are the
folders that say so, the last ten. An empty scratch window leaves nothing behind.

The file commands use the Mac's rules and words (`FileWords`, `OpenPlan`, `QueryFile`, `RecentList`,
`DatabaseWindowModel.saveDatabase`); the panels are the system's (`FileSavePicker`). The recent files are in the
preferences under the Mac's name, shown in File > Open Recent and on Ask's start page, and told to Windows
(`SHAddToRecentDocs`) for the taskbar's list. `Sources/DuxCore/SessionCore.swift` and
`Windows/DUX/MainWindow.Files.cs` are the two files.

The installer makes the app known for the file types the Mac app claims: `Applications\DUX.exe` with its
`SupportedTypes`, a ProgID for databases, data files and SQL files with a document icon
(`Assets\Document.ico`, made by `scripts/make-windows-icon.swift`), `OpenWithProgids` under each extension, and
`RegisteredApplications` with the app's capabilities, all under `HKEY_CURRENT_USER`. It never writes an
extension's default value or `UserChoice`: the app is offered in "Open with" and in Default apps, and is the
default only where a person chose it (or where nothing else opens the type). Uninstalling removes every key.

`DUX_SESSION=<folder>` keeps the session (`Session`, `Scratch`) in that folder instead of the person's; the
scenes and the tests use it.

### The icons

The icon is DuckDB's, a disc with two shapes, in the logo's two colourings: the dark disc with yellow shapes,
which is for a light surface, and the yellow disc with dark shapes, which is for a dark one (yellow on white is
hard to see, and so is the dark disc on a dark taskbar). `scripts/make-windows-icon.swift` draws three files
into `Windows/DUX/Assets`, each with every size from 16 to 256 pixels: `dux-light.ico`, `dux-dark.ico`, and
`DUX.ico`, the dark disc with a thin yellow ring at its edge, which has an outline on any surface. Run it on a
Mac when the logo changes; with a folder as its argument it also writes two sheets to look at.

Windows has two settings (Settings > Personalization > Colors): "Windows mode" for its own surfaces, the taskbar
among them, and "app mode" for the windows of apps. They can differ. The app is not packaged, so Windows knows
one picture of it, the one in the program's file; only a window that runs can give another:

| Where | Follows the setting | What it shows |
| --- | --- | --- |
| The taskbar's button of a window that is open, the window switcher (Alt+Tab) | yes, "Windows mode", at once when it changes | the window's two icons, small and large: `dux-light.ico` on a light taskbar, `dux-dark.ico` on a dark one |
| The title bar | yes, the window's appearance ("app mode", or what Settings in the app says), at once | the same two, as a picture the window draws itself |
| High contrast, both of the above | | `DUX.ico`: the colours are the person's own |
| The program's file in Explorer, the Start menu, search, a button pinned to the taskbar while the app is not open, the file of a database (`.duckdb`), "Installed apps" | no | `DUX.ico`, from the program's file and the installer |

`IconChoice.cs` is the rule (surface and setting in, icon out; `Windows/DUX.Tests` runs it), `WindowIcon.cs`
reads the settings (`SystemUsesLightTheme` under `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`
for the taskbar, the window's own `ActualTheme` for the title bar, the system's high contrast) and gives the
window its icons with `WM_SETICON`. Both of them, the large and the small, are the taskbar's kind, and they
are given together, the small one last: the taskbar draws the large one, but looks at it again only when the
window is given a small one (seen on Windows 11: a large icon given alone left the old picture on the button).
The caption, where the small one would otherwise be, is drawn by the window. The window's
procedure (`Placement.cs`) says when a setting changed (`WM_SETTINGCHANGE` and its kin), and the choice is made
again. The picture in the title bar is the icon file's own picture of the size the screen's scale asks for,
not a larger one scaled down. Scene 47 changes the two settings one at a time and looks at both icons.

The pictures that do not follow the setting could only do so in a packaged app (one with an identity, installed
as MSIX or registered beside the files): its manifest names pictures for a dark and for a light taskbar
(`altform-unplated`, `altform-lightunplated`). A shortcut and a program's file have one icon.

Things that were learned the hard way:

- A control that takes clicks must say it handled the press (`args.Handled = true`). A press nobody handled goes
  up to the window's own scroll viewer, which takes the keyboard away. Test with real input (below).
- Use the system's brushes and styles (`ThemeResource`), so that light, dark and high contrast follow the system.
  A brush looked up in code (`Application.Current.Resources[...]`) is the theme's of that moment and stays so
  when the theme changes: name it in markup instead (a style or a template made with `XamlReader`).
- A program for the console that the app starts beside itself (the model's helper, the system's `tar`) must be
  started with `CREATE_NO_WINDOW`: the app has no console, and Windows gives such a child one of its own, which
  is a window on the person's screen for as long as the child runs. Foundation's `Process` cannot say so;
  `WindowlessProcess` (Sources/Assistant) starts these, and .NET's `ProcessStartInfo.CreateNoWindow` does it for
  what the window starts. The scenes play the model's answers from a file and start no helper, which is how
  this was missed: the scene with the model (5, `-Ask`) now fails when a window or a console comes up with the
  helper, ends the app outright and fails when the helper is still there afterwards.
- The requests to the model's helper (`/health`, the streamed answer) do not go through `URLSession` on Windows
  but over a socket of our own (`LlamaWire.swift`). `URLSession` watches its sockets with Dispatch sources, and
  Dispatch for Windows (Swift 6.4.3) takes a socket's source apart unsafely: the system's thread pool can still
  call Dispatch's callback for a socket whose wait Dispatch has closed. The process then ends inside
  `dispatch.dll` or the thread pool: an access violation in `dispatch.dll`, or STATUS_INVALID_PARAMETER
  (0xc000000d) from `SetThreadpoolWait`, depending on the version of Windows. Every request to the helper
  ends with a socket being let go of while the other side may still send or close; it was one run in some
  dozens of the tests of `AssistantLlamaTests`, and a program of a hundred lines that only makes, reads and
  cancels Dispatch sources on sockets ends that way within a minute or two. The download of a model still uses
  `URLSession` (one connection per download, where the helper has hundreds): anything new that talks to a
  local server again and again should not.
- A job that drives the window must not open a console window of its own: it takes the keyboard away mid-scene.
  The same goes for every other job that starts in that desktop session while a scene runs, a build as much as a
  scene: its console is in front for about half a second, and the keys that are struck meanwhile go to it. That
  is what a character missing from a typed text was (one `n` of a word, once in some eighty typings); start such
  jobs without a window (`conhost.exe --headless cmd.exe /c ...`). `drive.ps1` says in a `note:` line whose
  window was in front when it sees one there.
- `DUX_LOG=<file>` also gets `<file>.window`: what the window says when something in it fails, and
  `<file>.edits`: a line for every key and character the editor's text box was given, every change of its text
  with what the core was told, every change the editor made itself, and when the window or the box lost the
  keyboard. When a typed text is not what was typed, the lines say whether the character arrived.
- Commands belong where they cannot be pushed out of sight at a small window size: in the row at the top.
- An element can be the child of one panel only. Make a new one for a view that is made anew; adding the old one
  again ends the app ("No installed components were detected").
- A brush taken from the resources in code belongs to the theme of that moment. What stays on screen across a
  change of theme must be given its brushes again (`ActualThemeChanged`); what is made anew gets the right ones.
- A panel has no element for screen readers: put the `AutomationId` on a control or a text inside it.
- The window tells the core what changed, not the whole text: a 450 KB script cost 35 ms per keystroke through
  the JSON interface, the change alone costs 13 ms. `prove.ps1` types into a 5,000-line script and fails when half
  of the keystrokes take more than 50 ms to be on screen (`DUX_EDITOR_TIMING=<file>` makes the editor write them
  down: length, lines, then milliseconds of painting, from key to paint, in the handler, in the core).
- `GetRectFromCharacterIndex` counts from the box's inner text view, throws for an empty text, and says nonsense
  for a character far out of sight; and a rectangle's height is not the distance of two lines (16 against 16.27
  at 14 pixels), which adds up over 5,000 lines.
- A `KeyboardAccelerator` whose key is a mark (the comma of Ctrl+,) never fires, and Ctrl+Tab is taken by a text
  box that accepts Tab before an accelerator sees it. The window listens for those in `PreviewKeyDown`.
- F10 and Alt alone put a window into the system's menu mode (the next keys go to a menu that is not there). The
  window's procedure (`Placement.cs`) takes `SC_KEYMENU` without a letter and does nothing with it.
- An element that a menu has shown cannot be put into another menu. The menus inside the menu are made once and
  only their commands are made anew when the menu opens; the updater's commands stay where they were put.
- A command of a menu that opens a dialog runs after the menu has closed (`DispatcherQueue.TryEnqueue`).
- A dialog follows the appearance chosen in Settings through `RequestedTheme = Ui.Theme`. Giving it the window's
  `ActualTheme` fixes it: it then stays light when the system goes dark.
- Foundation on Windows writes the preferences when it is told to (`synchronize`), not when the program ends:
  the core does so whenever the state changed.
- What must happen in the place of a typed character (the chosen suggestion taken by a comma, a closing bracket
  typed over its partner) is done by the core when the character has arrived (`edit`), as a change after it.
  `BeforeTextChanging` cannot be used for it: by then the box has moved its cursor past the character already,
  for a key of the keyboard as for one that is injected as a character (the scenes' `type`), and what is worked
  out from the cursor there is worked out for the wrong place.
- A popup that is a child of the editor's own grid is in the window's picture (`PrintWindow`) and in its
  automation tree; a `Flyout` is a window of its own and in neither.
- Rows made in code keep the brushes they were made with: when the theme changes, make them again. A
  `StaticResource` in a control's own resources is the theme's of the moment it was loaded; put it in
  `ThemeDictionaries`.
- Foundation says that a file is not there (`FileManager.fileExists`) when a program has opened it for itself
  alone, which is how DuckDB has a database that is open, also in the same process. Ask `FilePresence.exists`
  (`Sources/Workbench/OpenDecision.swift`), which asks Windows for the file's attributes; nothing can be read of
  such a file either, so its name says what it is.
- A path is one file in any case on Windows: a database's key (`TabStore.key(forFile:)`) is made of the path in
  lower case there.
- The settings are read anew (`Preferences.fresh()`) before a list that several windows add to is read or added
  to: every window is a program, and each has its own copy of the preferences in memory.
- A button's access key (Alt+F) also answers to Shift+Alt+F. A key of the editor with Alt in it must not share
  its letter with an access key.

### The map panel

Geometries on the world's outlines, as on the Mac: `Windows/DUX/MapPanel.cs` (the control `MapPanel`, and
`MapWindow`, a window with one panel), `Sources/DuxCore/MapCore.swift` (`MapPanels`: the panels of the core) and
`MapPicture.swift` (the drawing). What is on the map is not decided on this side: `Sources/Geometry` has the
panel as values (`MapSession`: the geometries, the view, fit, pan and zoom; `MapScene`: the picture as a list of
drawing operations; `ARCHITECTURE.md`, "Geometries and the map"), tested on the Mac against the Mac's own
drawing. `MapPicture` follows that list with GDI+ into a PNG, as the charts are drawn, with Segoe UI for the
names. The world's outlines are the app's map file, `Map\world.duxmap` beside the program (`DUX_MAP` names
another); without it the geometries stand on a graticule with a line that says so. No map service, no tiles
from a server, no web view.

A panel is opened in the core for an id (`MapPanels.open(id:items:crs:title:)`, by whoever has the geometries:
the result grid, and an answer's result that is shown on a map) and shown by a `MapPanel` made for the same id.
An item can have a name that is written beside it, a radius for its dot and a place in the palette (`MapItem`). The control tells the core its size, the
display's scale and whether it is dark (`mapView`), and the picture arrives as the event `map`; the head of
`MapCore.swift` has the commands and the event. A picture of the whole world is some ten thousand line pieces
and is drawn on a queue of its own, never on the window's thread. While a gesture runs, the control moves and
scales the picture it has (within the limits the core sent with it) and sends the gesture's steps when it has
settled (`MapPanel.SettleDelay`, the Mac's 0.18 s; at once when the button is let go, or for a key or a
button); only the newest picture asked for is drawn and shown. The read-out under the pointer is asked of the
core for each move (`mapReadout`): it is arithmetic, not a drawing.

Hands and keys: drag moves; Ctrl and the wheel zoom around the pointer (in a window the wheel alone does; a
panel inside something that scrolls, `Inline`, leaves the plain wheel to that); a double click zooms in by
two, with Shift out; with the keyboard on the map + and − zoom, 0 fits, the arrows move by 80, and Escape is
the host's (`EscapePressed`; a `MapWindow` closes). The buttons are Zoom Out, Zoom In, Zoom to Fit and, in an
inline panel, Open in a Window (`OpenInWindow` is the host's too). For a screen reader the panel is an image
named by what it shows ("3 geometries: 1 line, 2 points, from … to …, shown on a map of the world"), with
where the view is as its help text; its ids are the one the host gives and, after it, `.ZoomOut`, `.ZoomIn`,
`.ZoomToFit`, `.OpenInWindow` and `.Readout`.

**In an answer.** A result that the model drew with its `map` tool, or whose "Map" switch is on, is shown on
the same panel (`DataView` in `TurnView.cs`; `AskCore.swift` has the commands). The state of the result says
`map` (the map is shown; a result that was asked for as a map then has no grid), `mapOffered` (the switch is
there) and `mapColumns`. The view asks `askMapPanel` for the result's panel: the core reads the rows
(`AskMaps.scene`: up to five thousand, the names, the sizes, one colour for points), opens a panel of the map's
side with them and says so in the event `askMapPanel`, with the lines for under the map (rows beyond the limit,
rows without a position) or the sentence that says why there is no map. The panel stands in a card of its own,
320 high, with a divider under it to drag (120 to 900, `Ask.MapEdge.<place>`); it is an inline panel, so the
plain wheel scrolls the conversation and "Open in a Window" (`askMapWindow`) shows the same shapes large. The
"Map" switch is `askMap`; with it off the rows are in the grid again, and the core gives the panel back with
its next state (also when another conversation comes in front). The ids are `Ask.Map.<place>` (the panel),
`Ask.MapToggle.<place>`, `Ask.MapNotes.<place>`, `Ask.MapStatus.<place>` (what is said in the map's place) and
`Ask.MapSaid.<place>` (why the switch brought no map); the paragraphs of an answer are `Ask.Prose.<turn>.<n>`.

### The load bars

At the right end of the SQL view's status line and under Ask's input: three thin bars that show the load of dux
itself, as on the Mac (the settled design: `Sources/AppViews/LoadBarsView.swift` says what each mark is). A
click, Enter or Space opens a flyout with the numbers and the last minute.

What is measured (`Sources/SystemLoad/LoadSamplerWindows.swift`) is this window's process and every process
it started, and theirs: the model's helper, DuckDB's client in the terminal with its console, a program of the
system's. Nothing about the computer as a whole is read anywhere.

- **Which processes.** The system's list of processes (a Toolhelp snapshot) names for each one who started it;
  the list is walked from the window's own process downwards, six levels deep and 256 processes at most. That
  finds a helper however it was started (`WindowlessProcess`, the pseudo-console, Foundation's `Process`), so the
  places that start them need not say so, and a job that the model's helper is in for another reason is left
  alone. A process's number is given out again after it ended: a helper is only taken when it began after the
  process named as its parent. Every window is a process of its own, and a window opened from another one
  (`newWindow`) is no helper of it: a process under the window with the program's own name is left out, with
  everything under it. Each window shows its own load. Of the list only numbers and program names are read.
- **Processor.** `GetProcessTimes`, kernel and user time, as a rate between two readings, per process and then
  added (`RateTracker`: a helper that ended takes its counter with it and is not negative work). Held against
  all logical processors (`GetActiveProcessorCount` for all groups).
- **Memory.** `GetProcessMemoryInfo`, the private bytes (`PrivateUsage`: what a process has committed for
  itself), added, against the computer's memory (`GlobalMemoryStatusEx`). A model that its helper maps from its
  file is not private memory of the helper; what the helper allocates is.
- **Disk.** `GetProcessIoCounters`, `ReadTransferCount` and `WriteTransferCount`. Windows counts every read and
  write operation of a process there, whatever it is on: files above all, but also pipes (what a helper prints
  to the window's process, the terminal's text) and devices. Those are small against the bar's full length
  (100 MB/s) and are not taken out; the flyout's line and the bar's tip say "files and pipes". A mapped file's
  pages are no read operations: a model as its helper loads it is not in the count. Socket operations are
  counted by Windows as "other", which is not read.
- **Clock.** `QueryPerformanceCounter`.

The arithmetic is the Mac's (`LoadModel`: smoothing, the last minute, when the bars make way for ticks, the
memory warning) and so are the words (`LoadWords`; `LoadOutline` puts both into plain values). The core keeps no
time: the window asks with `load` four times a second (`LoadMonitor` in `LoadBars.cs`) while the setting is on,
the window is on screen and not minimized, and a set of bars is in sight or its flyout is open; when it stops it
says `loadPause`, and the next reading starts afresh. With "Show the load of dux" off, nothing is read.

The window draws (`Windows/DUX/LoadBars.cs`): the bars are a quiet button (`Sql.Load`, `Ask.Load`; its item
status is `bars` or `ticks`, with ` warning`), which takes Tab but not the keyboard when it is clicked. Over each
bar is a place with the bar's tip, whose name for a screen reader is the bar's name and value (`Sql.Load.cpu`,
`.memory`, `.disk`). The marks are scaled, not resized, and move with a transition of a quarter of a second;
with the system's animation effects off there is no transition, no fade between ticks and bars, and the flyout
comes without its animation. The colours are resources of the app per theme (`App.xaml`); in high contrast they
are the system's (the text of a button, its grey, the highlight for the warning) on a button as the system
draws one. The flyout (396 by 292) is inside the window, so a picture of the window has it: `Load.Title`, and
for each of `cpu`, `memory`, `disk` the ids `Load.Row.`, `Load.Value.` (`Load.Warned.` while the
warning is on), `Load.Note.` and `Load.History.` (an image by its name; the second line of the disk's is dashed).

For pictures and for the scene, `DUX_LOAD_SCENE` names a file: while it holds `idle`, `busy` or `memory`,
the readings are that state of a made-up computer (`LoadExample`, ten cores and 16 GB) and nothing
of this one is read; with anything else in it, the real readings.

## Building

On Windows 11 with Visual Studio's C++ tools, Swift and .NET's SDK 8 (the head of the script says how to get
each):

```
powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1 toolchain engine llama
powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1 app          # build\windows\DUX\DUX.exe
powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1 installer    # build\windows\dist\*.msi
```

For ARM64 on an x64 machine, set `ARCH=arm64` and run the same steps (`engine llama app installer`). It needs
Visual Studio's component "MSVC ARM64 build tools". The products are beside the x64 ones (`build\windows\DUX-arm64`).
What is built that way cannot run on the machine that built it.

`app` makes the documentation pack the assistant looks things up in (`docs`: the documentation's sources at the
commit pinned in `scripts/build-docs-pack.sh`, fetched with git and cut into passages as the Mac build cuts them;
the two packs hold the same passages). Git must be on the `PATH` for it.

The window's packages are pinned: `Windows/DUX/packages.lock.json` names every package and its hash for both
architectures, and the build restores in locked mode, so a package that is not as the file says stops it. After
changing a `PackageReference`, write the file anew with
`dotnet restore Windows\DUX\DUX.csproj -r win-x64 --force-evaluate` (and once with `-r win-arm64`) and commit it.

While working on the window alone, `dotnet build Windows\DUX\DUX.csproj -p:Platform=x64 -r win-x64` and
`swift build --product DuxCore` are quicker; copy both products into one folder with what `app` puts there.

`app` also makes the sample data of Ask's start page (`demo`: the Palmer penguins as two Parquet files, from the
sources and with the checksums that `scripts/build-demo-data.sh` pins for the Mac build) and puts it beside the
program (`Demo\penguins`), so both installers carry it.

`app` makes the world map as well (`map`: `build\map\world.duxmap`, 8 MB, from the seven Natural Earth archives
that `scripts/build-map-data.sh` names and pins, each checked before it is read; 31 MB are fetched once) and puts
it beside the program (`Map\world.duxmap`, with `Map\source.json` and the notice in `Licenses`). The builder is
this repository's own `dux-map-build` (`Sources/MapBuild`), built for the machine that builds, also when the app is
for ARM64. The file is the Mac build's, byte for byte: both builds hold it against the one sum pinned in that
script (`MAP_SUM`) and stop when it is another file. A second run finds the map there and makes nothing.

`DUX_LOG=<file>` makes the core write a log, and `<file>.err` gets what the runtime says when it stops. The
windows of the app are programs of their own with the same `DUX_LOG`: they share both files (`LastWords.swift`).
`DUX_WINDOW_STATE=<folder>` keeps what the window remembers about itself (the sidebar's width, whether it is
shown) in that folder instead of the person's. `DUX_ASK_SCRIPT=<file>` plays answers from a file in place of a
model (`Sources/DuxCore/ScriptedAsk.swift` says how it is written; `scripts/windows-ui/ask-script.json` is one):
the statements run and the tables and charts are their results, only the sentences are the file's. The scenes
use both.

## Signing

The build signs nothing by itself. `sign-list` writes the list of files that need a signature (ours, and what
arrives unsigned from others, such as Swift's runtime); `sign-app` and `sign-installer` hand the list to the
program named by `DUX_SIGNER`; `verify-signed` fails unless everything is signed and time-stamped. (The
workflow, below, names no program: it runs `sign-list`, signs the files of the list in a step of its own, and
then `verify-signed`.) A release is
made as `app`, `sign-app`, `installer`, `sign-installer`, `verify-signed`. `installer` takes the folder as it is,
and checks that making the installer did not change a file of it. Files their publishers signed (DuckDB's client
and library, Microsoft's) are never signed again.

## Updates

An installed dux looks for a new version by itself, about once a day, and when dux > Check for Updates… is
chosen in the menu behind "More" (the button with three dots in the title bar). It offers what it finds with the release notes
(Install Update, Skip This Version, Remind Me Later), fetches the installer when told to, and on Install and
Relaunch closes, lets Windows Installer replace it, and opens again. "Check for updates automatically" in the
same menu switches the daily look off. Nothing is fetched or installed without the person's word. The code is
in `Windows/DUX/Updates` and `Windows/DUX/MainWindow.Updates.cs`; no library is used for it.

**What is trusted.** The feed is one file, `dux-update-windows.json`, on the newest release
(`WINDOWS_UPDATE_FEED_URL` in `release/release.env`). It names the newest version and, for x64 and ARM64, the
installer's address, size and SHA-256, and it is signed: ECDSA with P-256 and SHA-256, which Windows and .NET
check themselves. The app holds the public key (`WINDOWS_UPDATE_PUBLIC_KEY`, built in by `app`) and reads
nothing of a feed whose signature is not from that key. An installer is run only if its size and SHA-256 are
the ones in the signed feed, only by Windows' own `msiexec`, for the account. A release that is not above the
installed version is never offered, and the installer filed under a kind of processor must be the one for it.
`Windows/DUX/Updates/UpdateFeed.cs` describes the file.

**What a check sends.** One request for the feed, to `github.com` (which sends it on to GitHub's file host),
and one for the installer when an update is agreed to. Each says `dux/<version>` as the program that asks,
and nothing else: no identifier, no cookie, nothing about the person, the computer or the data. A test holds
this (`ACheckSaysWhoAsksAndNothingElse`).

**A copy that does not update itself** says so in the menu, and its commands are grey there: one built without
a key (as this repository is until a key is made), and one that was not put in place by the installer (the
folder `app` makes).

**The key, once.** Whoever releases makes a key pair and keeps the private key out of the repository:

```
dotnet run --project Windows\UpdateFeed -- new-key <file for the private key>
```

prints the public key, which goes into `release/release.env` as `WINDOWS_UPDATE_PUBLIC_KEY` (it is not a
secret). With OpenSSL: `openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out <file>`, and
`openssl pkey -in <file> -pubout -outform DER | base64` for the public key. The private key (the text of that
file) is given to the release as the environment variable `DUX_UPDATE_SIGNING_KEY`, in the workflow from a
secret of the signing environment. Every copy released before the key was set updates by hand, once. To
change the key later, put both public keys in the setting (with a comma) for a release or two.

**In a release.** `feed` (which `installer` and `sign-installer` run) writes the feed from the installers in
`build\windows\dist`; with `DUX_UPDATE_SIGNING_KEY` it signs it, and reads it back the way an app does. The
notes are `release/notes/<version>.md`. `verify-signed` fails when a key is set and the feed is not signed with
it, or does not describe the installers beside it. `app` and `installer` must be given the same `DUX_BUILD`: the
program's fourth number is what an update is compared by.

**Tests.** `scripts\build-windows.ps1 test-updates` runs `Windows/DUX.Tests`: a feed that was changed, one
without a signature, one signed with another key, an older release, the installer of the other kind of
processor, a download that was changed, and what a request carries. Every key in them is made for the run.
`scripts\windows-ui\prove-update.ps1` shows the whole of it on a desktop with real clicks: an older build is
installed, a newer one served from the same computer with a key made for the test, and the app updates itself;
then it is shown an installer with one byte changed, and a feed signed with another key. Its head says what
it needs.

## Tests

```
powershell -ExecutionPolicy Bypass -File scripts\build-windows.ps1 test
```

runs the tests of everything the core is made of, and of the core itself (`Tests/DuxCoreTests`: commands in,
state and events out, against the real engine, without a window). `TEST_FILTER=DuxCoreTests` runs only those.
`Tests/DuxCoreTests/LoadCoreTests.swift` has the load bars' sampler against the system as it is (the process
itself first, a program it started with it, processor time in seconds) and the reading the window gets, from
made-up samples: no test of them sleeps or holds anything against the clock on the wall.
Set `TEST_TEMP` to a folder outside your home folder (the head of the script says why).

## The workflow

`.github/workflows/windows.yml` builds, tests, signs and releases on GitHub's own machines, with
`scripts/build-windows.ps1` and nothing else:

| when | what |
| --- | --- |
| pull request | build and test, x64 and ARM64: no secret, a read-only token, nothing is written |
| push to `main` | build and test |
| "Run workflow" on `main` | build and test, then build again from nothing and sign. The two installers are kept with the run for 14 days. Nothing is released. With the repository variable `WINDOWS_SIGN_ON_MAIN=true`, every push to `main` does this too. |
| tag `vX.Y.Z` | build, sign, and publish on the GitHub release of the tag (`release/publish-github-windows.sh`). No tests: the commit is one of `main` and was tested there. |

x64 runs on `windows-2022` (Visual Studio 2022). ARM64 runs on `windows-11-arm`, a machine of that kind, so
its tests run too. If that image stops working, put `windows-2022` in its place in the two lists of machines
in the workflow: ARM64 is then built on x64 as on a developer's machine, and its tests do not run (the run
says so in a warning).

The tests have 45 minutes there (build included). A test process that crashes or does not end fails the
run: the summary page says which process it was, where it crashed (for a library without symbols, the library
and the place in it) and which tests had no result (`scripts/windows-test-report.ps1`, which reads any saved
output of `swift test`); Windows' crash dump, when it wrote one, is kept with the run.

What is tested: `swift test`, that is the core and everything it is made of, on both architectures; then
the app's folder and the installer are built, unsigned. What is not tested there: the window itself.
`scripts/windows-ui` needs a desktop session and somebody who looks at the pictures. The installer is built,
not installed.

`llama-server` is built for a fixed set of processor instructions, the same on every machine that builds:

| | Compiler | Instructions | What the build checks |
| --- | --- | --- | --- |
| x64 | Visual Studio's | AVX2, FMA, F16C, BMI2 (`GGML_NATIVE=OFF`), no AVX-512 | `system_info` of the built helper says `AVX2 = 1`, `FMA = 1`, `F16C = 1` and no `AVX512` |
| ARM64 | clang of the Swift toolchain, with Ninja | NEON and the dot product (`-march=armv8.2-a+dotprod`), no i8mm, no SVE | clang defines `__ARM_NEON` and `__ARM_FEATURE_DOTPROD`; on an ARM64 machine `system_info` says `NEON = 1` and `DOTPROD = 1` |

Visual Studio's compiler does not define `__ARM_NEON` for ARM64, and llama.cpp then compiles its plain C
loops: a helper built that way is many times slower. That is why ARM64 is built with clang. llama.cpp
chooses these instructions when it is compiled, not when it runs, so the level is the lowest that every
supported machine has: Windows 11 runs on no x64 processor without AVX2 and on no ARM64 processor without
the dot product. The app looks before it starts the helper and says so in Ask on a processor that lacks them.
`LLAMA_NATIVE=1` (x64) builds for the processor of the machine that builds instead; such a helper is for
that machine only.

`build-windows.ps1 test-helper`, the first part of `test`, starts the built helper the way the app does, with
a small model that `scripts/build-inputs.lock` pins (19 MB): it fails when `system_info` lacks an instruction
set of the table, when the helper is not ready within two minutes, when it has a window, or when it writes
nothing. The processor, the threads, the load time and the tokens per second go to the run's summary page.
On a machine that builds for the other architecture the helper cannot be run, and the step says so.

The app starts the helper with `-lv 4` and keeps what it says in `%LOCALAPPDATA%\DuckDB\Cache\Assistant\llama-server.log`
(the start before in `llama-server.previous.log`), with a first line of the app's about the program, the model
and the machine, and a last one about how it ended. A helper that ends while it starts is reported in Ask
with its exit code and its last lines.

How the helper is started, and what the log says about it:

- *At full speed.* Windows slows a program down that has no window in front, most of all on battery
  ("power throttling"), and the helper never has a window. The app switches that off for the helper
  (`SetProcessInformation`, `ProcessPowerThrottling`, execution speed: never throttled) and starts it at normal
  priority. The log's line `speed:` says what Windows answered when asked afterwards.
- *With a said number of threads.* As many as the processor has cores; on a processor with fast and efficient
  cores, the fast ones only (four or more of them). Left alone, the helper takes every core, and its threads
  wait for the slowest. The same line says the count and why.
- *Where the model computes* is read from the helper's own lines once the model is loaded, never assumed from
  the build: `using device …`, `offloaded N/M layers to GPU`, `system_info: …`. The app writes it into the log in
  plain words (`the model runs on NVIDIA GeForce RTX 4050 Laptop GPU, 25 of 33 layers`, or
  `the model runs on the processor (AVX2)`) and shows the same behind "In use" in Settings, Models
  (`In use · runs on the processor (AVX2)`). While no helper has the model loaded (before the first question,
  and after the helper has stopped) the line says what is expected, as an expectation: `In use · will run on
  the processor`, with the reason when the helper for graphics cards is there and cannot start; `will run on
  <card>` when that helper found a card the last time it loaded a model (kept beside its log,
  `llama-server.runs-on.json`, and for the model in use in the window's memory); and `will run on a graphics
  card if one can be used, otherwise on the processor` before its first loading (`LlamaRuntime.expectation`). A helper
  for a graphics card that computes on the processor says why (no card it can use, none of the layers went
  there, or it did not start), and the helper's lines about it follow in the log.
- *The advice about the models* (which one is "Recommended for this computer", which rows say "Will be slow on
  this computer", and the sentence that says why) goes by the same finding, not by the build
  (`LlamaRuntime.compute(home:)`, `LlamaAcceleration.compute`, `ModelChoice`). With the helper for graphics
  cards, before its first loading nothing is known: the advice is the processor's, and the larger models say
  "May be slow on this computer" and that the app finds out when it loads a model, not that there is no graphics
  card. After a loading that used a card, the card's memory decides (what it said it had free, `- 5862 MiB
  free`; the most it ever said is kept): a model that fits into nine tenths of it is whole on the card, and the
  largest such model is the recommended one; a larger one is partly on the processor and says so. What was seen
  of the model that was loaded is a fact about that model (25 of 33 layers is partly, whatever the memory says)
  and a bound for the others; where the card did not say its memory, nothing is claimed of the larger models.
  After a loading that found no card, the processor's advice is said as a fact. The list changes as soon as the
  helper has said it, also while Settings is open (`LlamaModelLibrary.learn`).
- *A model that the memory has room for three times* stays loaded for half an hour after the last question,
  others for five minutes: loading a model and reading the first prompt again are the slow part without a
  graphics card.

**The helper for graphics cards** (x64, `LLAMA_GPU=vulkan` when the helper is built): a second program,
`llama-server-vulkan.exe`, beside the plain one, built from the same sources with `-DGGML_VULKAN=ON`. It is
built with the Vulkan SDK that `scripts/build-inputs.lock` pins (headers, `vulkan-1.lib`, `glslc.exe`), which
the build downloads, checks and unpacks into `build\windows\vulkan-sdk` without an administrator; nothing of
the SDK is in the app, and nothing has to be installed where the app runs. The helper needs Windows'
`vulkan-1.dll`, which every current graphics driver brings. The app starts it only where that library loads
from `System32`; else, and when it does not come up, the plain helper is started as before (the log says
which program runs, and why). `DUCKDB_APP_GPU=off` keeps to the plain helper.

The helper is not told how many layers go to the card (`-ngl auto`): llama.cpp measures the card's free
memory and puts there what fits beside the context, leaving a gigabyte free, and the rest of the model
computes on the processor. With a discrete card and one in the processor, llama.cpp takes the discrete one.
A machine without a card that Vulkan can use computes on the processor with this helper as with the plain
one; `build-windows.ps1 test-helper` runs both where it can and prints what each said.

A signed run has four jobs after the tests. `plan` says what the run makes and, for a tag, stops unless the
tag is `v` + `APP_VERSION` of `release/release.env`, `Windows/DUX/DUX.csproj` has the same `<Version>`, the
commit is on `main` and `release/notes/<version>.md` is there. `build` makes the app's folder for each
architecture from nothing (no cache), without any secret. `sign` takes the two folders, has Azure Trusted
Signing sign what `sign-list` names, makes the installers from the signed folders, has those signed, and runs
`verify-signed`; it compiles nothing. `release` (tags only) puts `dux-<version>-windows-x64.msi`,
`dux-<version>-windows-arm64.msi`, their copies `dux-windows-x64.msi` and `dux-windows-arm64.msi`, and
`dux-update-windows.json` on the release, the feed last, and reads them back by checksum. The installer's
fourth number is `APP_BUILD`.

The release is made if it is not there, not as the latest one. It is marked as the latest only when the
Mac's feed (`appcast-macos.xml`) is on it as well, because "latest" is one mark for both platforms; if the
Windows files arrive first, the macOS workflow marks it when it is done.

Set up once, by somebody who administers the repository:

1. The environment `windows-signing` (Settings > Environments), admitting the branch `main` and tags `v*`
   only, with required reviewers: each signing run then waits until one of them approves it.
2. The three secrets of Azure Trusted Signing, `AZURE_CODESIGN_TENANT_ID`, `AZURE_CODESIGN_CLIENT_ID` and
   `AZURE_CODESIGN_CLIENT_SECRET`, as secrets of that environment. (The organisation's secrets of the same
   names work as well once the repository is given access to them, but an organisation's secret can be read
   by any workflow of the repository, on any branch; a secret of the environment only by the signing job.)
   The account, the certificate profile and the endpoint are not secrets and are in the workflow.
3. The update key ("Updates", above, says how it is made): the public key in `release/release.env` as
   `WINDOWS_UPDATE_PUBLIC_KEY`, in a pull request, and the private key, the whole text of its PEM file, as the
   secret `WINDOWS_UPDATE_SIGNING_KEY` of the same environment
   (`gh secret set WINDOWS_UPDATE_SIGNING_KEY --env windows-signing --repo <owner>/<name> < <file>`). The
   signing job wants both or neither: with neither it says on the summary page that the apps do not update
   themselves and that the feed is not signed, and goes on; with only one of them it stops before it signs
   anything.
4. A rule that only maintainers may push tags `v*` (the macOS workflow needs the same one).
5. Last, the repository variable `WINDOWS_SIGNING_READY=true`
   (`gh variable set WINDOWS_SIGNING_READY --body true --repo <owner>/<name>`).

Until then a push to `main` is built and tested and that is all, "Run workflow" says in a notice that signing
is not set up, and a tag fails with that message instead of releasing. Before the first tag, run the workflow
once by hand on `main` and look at the signed installers it keeps.

## What the window does not show yet

The Mac's window is ahead in places. In the editor: the markers in the margin (the small eyes) and the hint
beside a part under the pointer, which choose which part of a statement is previewed (the keys, a click with Ctrl
and the crumbs do). In Ask: colours in the statements; conversations are moved a place at a time in their list,
not dragged.
Of the Mac's menu bar this command is not in the menu yet (`AppCommands` says what it waits for):
Extensions…. Find Next and Find Previous are the editor's keys only (F3, Shift+F3). Of the Mac's settings these
are not there, because what they are about is not: the font, the markers of a statement's parts, keeping results
between launches.
Of files and windows: Open… has no "Open databases read-only"; holding Shift at launch does not start with a new
window; a window whose database file is gone says so but offers no Locate…; saving a database shows a notice
but no progress and cannot be cancelled; results are not kept between launches; windows are not joined into
tabs; the File Explorer shows no preview of a database. In the result: the Query menu has no list of the earlier
results (the strip's button has it), and a line of that list has no menu of its own.
`docs/DEVELOPING.md`, "The shared code on Windows", lists what the shared code itself does differently there.

## Looking at the window

In a desktop session (not over ssh, not as a service):

```
powershell -ExecutionPolicy Bypass -File scripts\windows-ui\prove.ps1 [-Ask] [-Only 7,9]
```

starts the app once for each scene in `scripts\windows-ui\steps`, works the window, and leaves pictures of it in
`build\windows\shots`. It fails when a step does not do what it says. Look at the pictures: a test cannot see that
something is ugly.

A scene is a text file of steps (`drive.ps1` lists them). Two kinds of input:

- Through UI Automation (`click`, `set`, `mode`): quick and exact, but it goes around the mouse and the keyboard.
  It cannot show that a click gives a control the keyboard.
- Real input (`clickat`, `type`, `key`, `paste`, `focused`; also `rclickat`, `dblclickat`, `dragedge`, `wheel`):
  the pointer is moved and pressed and keys are struck as the system sees a mouse and a keyboard do it. Use it
  for everything a person clicks or types into. The pointer cannot leave the screen, and a window of 1200 by 800
  may be larger than the screen: `drive.ps1` moves the window so that what is clicked is on it.
  What is read off the screen has to be on it whole: `forward` counts the painted pixels of a progress bar
  there, so it moves the window until the whole bar is on the screen, not only its middle (a click on the
  button beside a bar can leave the window with half of the bar beyond the screen's edge).
  `typefast` and `typekeys` hand a whole text to the system in one piece, as characters and as keys of the
  keyboard: it arrives as fast as the app takes it, and `squeezed` then looks for every character of it.

Every scene has a number of its own (`-Only` goes by it): 1 to 4 and 6 to 9 are the window, files, the terminal
and the editor's text; 10 to 15 Ask and the sidebar; 16 to 19 what stands beside the editor's text (suggestions,
signatures and cards, the live preview, the cursor's ways); 20 to 27 Settings, the menu and its keys, the help,
About and the list of models; 28 a name dragged out of the sidebar; 29 a copy that does not update itself; 30 to
36 the result (nested values, the selection and what is copied, a hundred thousand rows, the Column Explorer, the
Execution side, the earlier results, geometries and their maps); 37 statements typed faster than anybody types; 38
the status line; 39 a new window, and the sidebar that comes with its first table; 40 to 45 files and windows; 46 the rows of an
answer, which grow with what is folded out under them; 47 the window's icons under the system's two settings for
light and dark; 50 the load bars in the status line and under Ask's input, their flyout, and the setting that
switches them off; 51 a map in an answer (points with a name and a size, a GEOMETRY column, and rows with nothing
to place, which stay rows with a sentence that says why); 52 the question before the last window closes with tables
in memory (Cancel, Save Database As… with and without a file, and Close, which is asked once); 60 the list of
conversations (a name, a place up and down, the first question back); 61 the sources of an answer, each of which
opens its passage of the documentation; 62 the Column Explorer of an answer's result; 54 to 57 the
advice in the list of models by what the model's helper found (nothing yet, no graphics card, a card that took a
part of the smallest model, a card that takes the next larger one whole); 65 Go to Definition on a table, which
the sidebar shows; 66 the preview of one part of a statement, and the crumbs that say which; 67 the bar that asks before a remote
file is previewed (the file is served on this computer); 68 the distribution of a column's values in a table's
summary; 58 Use Selection for
Find; 59 Clear in the terminal, at the prompt and while a statement runs; 5 is
the one with the model (`-Ask`). Every scene keeps its settings under a name of its own (`DUX_SETTINGS`), never
among the person's, and begins with the settings as they come; 21 and 26 look at what the scene before them left
(as 14 does with the window's state of 13), so run them with it: `-Only 20,21`. The models that are downloaded
are small files from `model-server.ps1` on the same computer (`DUX_MODEL_CATALOGUE`). With `DUX_NO_BROWSER`
set, as every scene has it, a link that would open the browser is written to the log instead.

Scenes 40 to 44 are files and windows: what is kept when the app is closed and when its process is ended, files
given on the command line while a window is open, saving a database and making one, and the questions at closing.
They start the app again within a scene (`launch`, `kill`, `attach`, `copies`) and keep their session in a folder
of their own (`DUX_SESSION`). Scene 45 needs the app installed and is run with
`prove.ps1 -Associations -App <installed folder> -Only 45`: it reads the registry and opens a database the way a
double click does (`shell start`).

The scenes of Ask and of the sidebar (10 to 14) run without a model: their answers are played from
`ask-script.json`. `-Ask` adds the scenes with the model on the computer: 5 asks it a question, 53 looks at
where Settings says the model computes, before it is loaded and after (minutes without a graphics card).

`shot` is a picture of the window itself, whole at any size, without menus and tips (they are windows of their
own); `screenshot` copies what is on the screen where the window is, with them. For a `screenshot` the window must
be on the screen entirely (`size 800 560` on a small screen): `drive.ps1` moves a larger one about. A window on a
database file shows the file's path, so the folder of the data files is in the pictures; `-Under <folder>` makes
it in another place than the temporary folder.

`theme dark` and `theme light` switch the system's two settings (`theme dark windows` and `theme dark apps`
only one of them); take pictures in both.
