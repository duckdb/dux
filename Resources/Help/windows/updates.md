# Updates

An installed {{app}} looks for a new version by itself, about once a day, and when you choose {{menu:DUX > Check for Updates…}}. Nothing is fetched or installed without your word.

## Checking {#check}

{{menu:DUX > Check for Updates…}} looks now and says what it found. A new version is offered with its release notes:

- {{ui:Install Update}} fetches the installer; {{ui:Install and Relaunch}} then closes the app, lets Windows Installer replace it, and opens it again. Your settings and your models stay.
- {{ui:Skip This Version}} does not offer this version again.
- {{ui:Remind Me Later}} offers it again another day.

{{setting:General > Check for updates automatically}} in Settings switches the daily look off and on. The same switch is in the DUX menu, under the command.

## What a check sends {#sends}

One request for a small file that names the newest version, and one for the installer when you agree to an update. Both go to GitHub, where the releases of {{app}} are. Each says that {{app}} asks, with its version, and nothing else: nothing about you, this computer or your data.

## What is trusted {#trusted}

The file that names the newest version is signed, and the app reads nothing of a file whose signature is not made with the key it was built with. An installer is run only when its size and its checksum are the ones the signed file states, and only by Windows Installer, for your account. A version that is not newer than this one is never offered.

## A copy that does not update itself {#off}

A copy that was not put in place by the installer, and one that was built without a key, do not update themselves: the DUX menu and Settings say so, and the command and the switch are grey. For such a copy a new version is a new installer, which you download and run yourself.

## The DuckDB inside {#duckdb}

The app has its own version, and the DuckDB inside it has another: this is {{app}} {{version}} with DuckDB {{duckdb.version}}. {{menu:DUX > About DUX}} shows both, and the top of the DuckDB menu shows DuckDB's. A new version of the app can bring a new DuckDB.
