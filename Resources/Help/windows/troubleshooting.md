# When something is wrong

## Ask does not answer {#ask}

Ask needs a model on this computer. Choose {{menu:DuckDB > Models…}} and press {{ui:Download}} next to a model ([The local model](help:model#download)).

On a computer with less than {{model.minimum}} of memory, no model is recommended. The SQL editor and the terminal work without one.

## The model {#model}

- An answer takes very long: when the model is computed on the processor and not on a graphics card, an answer can take minutes. A smaller model answers faster, but less well.
- The model does not fit into memory: it needs its memory in addition to everything else that is open; {{model.name}} needs about {{model.memory}}. Close other programs, or choose a smaller model.
- The model does not load: the message in Ask says how the helper program ended. What the helper wrote while it started is in `{{folder.caches}}\Assistant\llama-server.log`; the log of the start before that is next to it, as `llama-server.previous.log`. The files contain no questions and no answers.
- "This computer's processor lacks…": on x64 the helper needs a processor with AVX2, which every processor that Windows 11 supports has.
- A download stopped: {{ui:Resume}} continues from where it stopped. If the file was damaged on the way, it is deleted, and {{ui:Try Again}} starts the download again from the beginning.

## A database does not open {#database}

A database file can only be open in one program at a time. If another program has it open, or another window of {{app}}, DuckDB says so in its message; close the database there first.

{{app}} cannot read a file that was written by a newer version of DuckDB than the one it contains ({{duckdb.version}}).

## A statement fails {#statement}

The message below the editor comes from DuckDB, and the place it refers to is underlined in your SQL. {{menu:DuckDB > DuckDB Documentation}} opens DuckDB's documentation in your browser.

## Reporting a problem {#report}

Report problems and suggest improvements at [{{issues}}]({{issues}}). Include the version ({{menu:dux > About dux}} shows it) and the steps that led to the problem. Reports are public: do not include data that others should not see.
