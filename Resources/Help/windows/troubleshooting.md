# When something is wrong

## Ask does not answer {#ask}

Ask needs a model on this computer. {{menu:DuckDB > Models…}} shows the list; press {{ui:Download}} there ([The local model](help:model#download)).

On a computer with less than {{model.minimum}} of memory no model is recommended. The SQL editor and the terminal work as always.

## The model {#model}

- An answer takes very long: the helper of this version computes on the processor, not on a graphics card, and an answer can take minutes. A smaller model answers faster and less well.
- The model does not fit into memory: it needs its memory beside everything else that is open, {{model.name}} about {{model.memory}}. Close other programs, or choose a smaller model.
- A download stopped: {{ui:Resume}} goes on from what has arrived. If the file was damaged on the way it is removed, and {{ui:Try Again}} starts anew.

## A database does not open {#database}

A database file can be open in one program at a time. If another program has it, or another window of {{app}}, DuckDB says so; close it there first.

A file that was written by a newer DuckDB than the one inside ({{duckdb.version}}) cannot be read by it.

## A statement fails {#statement}

The message under the editor is DuckDB's own, and the place it names is underlined in the text. {{menu:DuckDB > DuckDB Documentation}} opens DuckDB's documentation in your browser.

## Telling us {#report}

Problems and wishes are collected at [{{issues}}]({{issues}}). Say which version this is ({{menu:DUX > About DUX}} shows it) and what you did. Do not put data in a report that others should not see.
