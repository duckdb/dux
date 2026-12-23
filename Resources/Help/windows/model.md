# The local model

Ask is answered by a language model that runs on this computer. The model is a file on your disk. A small helper program that comes with the app loads the file and answers over a connection that never leaves this computer. Nothing you ask and nothing in your data is sent anywhere ([Privacy and security](help:privacy)).

The SQL editor and the terminal work without a model.

## Which model {#which}

The smallest model that {{app}} offers is {{model.name}}, an open model under the {{model.licence}} licence. It is a download of {{model.download}} and needs about {{model.memory}} of memory while it runs.

A model is offered on a computer with {{model.minimum}} of memory or more. Which one is recommended depends on where the model is computed. On the processor, it is the smallest model: the only one that answers at a bearable pace there. It gets queries wrong more often than the larger models, and its first answer in a conversation can still take a minute or more. On a graphics card, it is the largest model that fits into the card's memory as a whole.

The list shows every model this computer can run, with what each needs. The larger ones ({{model.larger}}) answer better. A model that would be computed on the processor, wholly or in part, is marked {{says:Will be slow on this computer}}: an answer can take minutes. Until a model has been loaded for the first time, {{app}} does not know whether a graphics card can be used; the larger models are then marked “May be slow on this computer”, and the advice is corrected as soon as a model has been loaded. You can download more than one and switch between them with {{ui:Use}}.

## Getting the model {#download}

While no model is ready, Ask shows the models with a {{ui:Download}} button. {{menu:DuckDB > Models…}} and the Ask section of Settings show the whole list. Nothing is downloaded until you press {{ui:Download}}.

The file is downloaded from {{model.source}} and checked against its published checksum before it is used. {{ui:Pause}} keeps what has been downloaded so far, and {{ui:Resume}} continues from there, even after the app was closed. {{ui:Cancel}} deletes what has been downloaded so far.

When the download has finished and no other model is in use, the new model is used right away.

## Where it is, and removing it {#stored}

Models are stored in `{{model.folder}}`. {{ui:Delete}} in the list deletes a model's file. You can download it again later.

## A model file of your own {#import}

{{ui:Import a Model File…}} in the list copies a model file in GGUF format from your disk into the app's folder. How well a model of your own answers is something you have to try.

## Memory and speed {#memory}

The model is loaded when you first ask, which takes a moment, and stays loaded while you use it. After some minutes without a question it is unloaded, and the memory is free again. Closing the window ends it too.

Where the model is computed decides how fast it answers. On a computer with a 64-bit Intel or AMD processor, the helper computes the model on a graphics card when Windows has a graphics driver for it that supports Vulkan. Otherwise, and on ARM computers, the model is computed on the processor, which is slower. The list of models says which it is for the model in use: before the model is loaded, where it is expected to run, for example “In use · will run on the processor”; once it is loaded, where it does run.
