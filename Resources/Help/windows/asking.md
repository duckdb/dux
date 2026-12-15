# Asking questions

In Ask you type a question about your data and get an answer with the numbers behind it. The answer is written by a model that runs on this computer ([The local model](help:model)); the numbers come from DuckDB, which runs the statements the model writes.

## A question {#question}

Type into the field at the bottom and press Return. While the answer is written, the line over the field says what is being done, and {{ui:Stop}} ends it (Esc does the same). A question that you send while another is answered waits its turn; you can take it back while it waits.

An answer has up to {{ask.seconds}} seconds, and each statement in it {{ask.statement-seconds}}.

## What an answer shows {#answer}

- **The query log**: the statements that were run, each with what came back. It is one line that opens with a click. {{menu:View > Hide Query Log in Ask}} decides whether it is folded as it comes.
- **Text**: what the model says about the result.
- **Results**: each as a table under the sentence it belongs to. {{ui:Chart}} shows a result as a chart ([Charts](help:charts)); the buttons beside it show the statement, copy it, and open it in the SQL editor.

The numbers in a table are DuckDB's. The sentences are the model's: read them against the table.

## Changes {#changes}

The model only reads. When you ask for something that changes data, it proposes the statement, and nothing happens until you press {{ui:Run This}}.

## Asking again {#again}

The pencil beside a question lets you change it and ask again. That replaces this answer and the ones after it.

## Conversations {#conversations}

{{menu:File > New Tab}} begins a new conversation while Ask is in front. The earlier ones are in the list at the top right. Conversations end with the window: they are not kept between launches on Windows yet.

## The start page {#start}

Before the first question, Ask shows where to begin: a place to drop files, a button to open them, and the sample data (the Palmer penguins) with questions to try.
