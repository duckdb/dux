# Asking questions

In Ask you type a question about your data and get an answer with the numbers behind it. A model that runs on this computer writes the answer ([The local model](help:model)); the numbers come from DuckDB, which runs the SQL statements the model writes.

## A question {#question}

Type your question in the box at the bottom and press Enter. Shift+Enter starts a new line. While the answer is being written, the line above the box shows what is happening; {{ui:Stop}} or Esc ends it. If you send a question while another is still being answered, it waits its turn, and you can remove it while it waits.

An answer is given up to {{ask.seconds}} seconds in all, and each statement in it up to {{ask.statement-seconds}} seconds.

## What an answer shows {#answer}

- **The query log**: the statements that were run, each with what came back. It can be folded to one line, which opens with a click; {{menu:View > Hide Query Log in Ask}} chooses whether answers show it open or folded.
- **Text**: what the model says about the result.
- **Results**: each as a table below the sentence it belongs to. {{ui:Chart}} shows a result as a chart ([Charts](help:charts)), and {{ui:Columns}} shows statistics of each of its columns ([Column statistics](help:editor#columns)): click a column's card to select that column in the table. The buttons beside the statement show it, copy it, or open it in the SQL editor.

The numbers in a table come from DuckDB and are exact. The sentences are written by the model and can be wrong: check them against the table.

## Sources {#sources}

When the model looked something up in the DuckDB documentation, the answer lists its {{ui:Sources}} below the text. Click a source to read the passage it refers to. The documentation is part of {{app}} and is read on this computer: nothing is fetched from the internet.

## Places on a map {#maps}

Ask where things are, for example "where are our stations?" or "show the delivery areas on a map", and the answer shows the rows on a map of the world. {{app}} draws the map itself from map data that is part of the app: nothing is downloaded while you look at it.

A result can be shown on the map when it has a GEOMETRY column, or a longitude and a latitude in two number columns. Points can be labelled with a name and sized by a number. Drag the map to move it, hold Ctrl and turn the mouse wheel to zoom, and drag its lower edge to change its height. The buttons in its corner zoom, fit all shapes into view again, and open the map in its own window. Hold the pointer over a shape to see its name and position.

The rows are still there: switch {{ui:Map}} off below the map to see them. A result that can be shown on a map has the {{ui:Map}} switch even when the model did not draw one. When a result has no positions, the answer says so and shows the rows.

A map is drawn from up to {{map.rows}} rows; a line below it tells you when there are more.

## Changes {#changes}

The model only reads your data. When you ask for something that changes data, it proposes a statement, and nothing is changed until you press {{ui:Run This}}.

## Asking again {#again}

Click the pencil beside a question to edit it and ask again. The new answer replaces the old one and all answers after it.

## Conversations {#conversations}

While Ask is in front, {{menu:File > New Tab}} starts a new conversation. With more than one, {{ui:Conversations}} under the question box lists them; click one to bring it in front. A conversation is named after its first question.

Under the list are the commands for the conversation in front. {{ui:Rename…}} gives it a name of your own; {{menu:Query > Rename Query Tab…}} does the same while Ask is in front, where it reads {{ui:Rename Conversation…}}. Leave the name empty to call the conversation after its first question again. {{ui:Move Up}} and {{ui:Move Down}} change its place in the list. {{ui:Close This Conversation}} closes it.

Conversations are kept with the window, with their names and their order, and are there again the next time you open it ([Your files](help:files#kept)).

## The start page {#start}

Before the first question, Ask shows ways to begin: a place to drop files, a button to open them, and sample data (the Palmer penguins) with questions to try.
