# The local model

Ask is answered by a language model that runs on this computer. The model is a file on your disk; a small helper program beside the app loads it and answers over a connection that never leaves this computer. Nothing you ask and nothing in your data is sent anywhere ([Privacy and security](help:privacy)).

The SQL editor and the terminal need no model.

## Which model {#which}

{{app}} offers {{model.name}}, an open model under the {{model.licence}} licence. It is a download of {{model.download}} and needs about {{model.memory}} of memory while it runs.

It is recommended for a computer with {{model.minimum}} of memory or more. The list of models also shows {{model.small.name}} ({{model.small.download}}), marked {{says:Below the recommended minimum: expect wrong answers}}.

On a computer with more memory a larger model is recommended instead: {{model.larger}}. The list shows every model this computer can run, with what each needs. You can download more than one and choose with {{ui:Use}}.

The helper of this version computes on the processor, not on a graphics card: an answer can take minutes.

## Getting the model {#download}

Ask offers the models with a {{ui:Download}} button while none is ready. {{menu:DuckDB > Models…}} and the Ask section of Settings show the whole list. Nothing is downloaded until you press {{ui:Download}}.

The file comes from {{model.source}} and is checked against its published checksum before it is used. {{ui:Pause}} keeps what has arrived, and {{ui:Resume}} goes on from there, also after the app was closed. {{ui:Cancel}} removes what has arrived.

When the download is finished and no other model was chosen, the model is used at once.

## Where it is, and removing it {#stored}

Models are kept in `{{model.folder}}`. {{ui:Delete}} in the list removes a model's file. You can download it again later.

## A model file of your own {#import}

{{ui:Import a Model File…}} in the list takes a model in the GGUF format that you have on disk and copies it into the app's folder. How well another model answers is for you to find out.

## Memory and speed {#memory}

The model is loaded when you first ask, which takes a moment, and stays loaded while you use it. After some minutes without a question it is unloaded, and the memory is free again. Closing the window ends it too.
