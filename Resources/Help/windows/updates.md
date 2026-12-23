# Updates

An installed copy of {{app}} checks for a new version automatically, about once a day, and whenever you choose {{menu:dux > Check for Updates…}}. Nothing is downloaded or installed unless you agree.

## Checking {#check}

{{menu:dux > Check for Updates…}} checks now and tells you what it found. A new version is offered together with its release notes:

- {{ui:Install Update}} downloads the installer; {{ui:Install and Relaunch}} then closes the app, lets Windows Installer replace it, and opens it again. Your settings and your models are kept.
- {{ui:Skip This Version}} stops offering this version.
- {{ui:Remind Me Later}} offers it again another day.

{{setting:General > Check for updates automatically}} in Settings turns the daily check on and off. The same switch is in the dux menu, below the command.

## What a check sends {#sends}

A check sends one request for a small file that names the newest version, and a second one for the installer if you agree to an update. Both go to GitHub, where the releases of {{app}} are published. Each request says that it comes from {{app}}, and which version, and nothing else: nothing about you, this computer or your data.

## What is trusted {#trusted}

The file that names the newest version is signed, and the app ignores a file whose signature was not made with the key the app was built with. An installer is run only if its size and its checksum match what the signed file states, and only by Windows Installer, for your account. A version that is not newer than this one is never offered.

## A copy that does not update itself {#off}

A copy that was not installed with the installer, or that was built without a key, does not update itself: the dux menu and Settings say so, and the command and the switch are greyed out. To update such a copy, download the new installer and run it yourself.

## The DuckDB inside {#duckdb}

The app and the DuckDB it contains have separate version numbers: this is {{app}} {{version}} with DuckDB {{duckdb.version}}. {{menu:dux > About dux}} shows both, and the first line of the DuckDB menu shows DuckDB's. A new version of the app can come with a new version of DuckDB.
