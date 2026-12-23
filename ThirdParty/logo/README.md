# DuckDB icon

`DuckDB_icon-lightmode.svg` is the official DuckDB icon, unchanged, from the DuckDB website's
design manual:

- repository: https://github.com/duckdb/duckdb-web
- path: `images/designmanual/DuckDB_icon-lightmode.svg`
- fetched from `main` at commit 2e6b5de75bbf5def5bc50b97de018a92aae1c611 (the file was last
  changed in 689b8184f37c44ccc4faab6d7c1075f102618233, 2026-10-22)
- as served: https://duckdb.org/images/designmanual/DuckDB_icon-lightmode.svg
- SHA-256: dc75e0d2055e5f42560f4892efd4ce3219241ab801ab88c3dbc2c6b681af0782

The DuckDB name and logo are trademarks of the Stichting DuckDB Foundation
(https://duckdb.org/trademark_guidelines).

`DuckDB_icon-darkmode.svg` is the same icon for dark backgrounds (the yellow disc), unchanged:

- as served on 14 December 2026: https://duckdb.org/images/designmanual/DuckDB_icon-darkmode.svg
  (the same bytes as in the logo package the asset page https://duckdb.org/design/ links to,
  https://duckdb.org/design/duckdb.zip)
- SHA-256: 2abd0830ada822447103d31deba6e045f67f29044e6671bb8356d1546e7f3766

The files' names follow the page they are made for, not what is in them: "lightmode" is the
dark disc with yellow shapes, for light backgrounds; "darkmode" is the yellow disc with dark
shapes, for dark backgrounds. (The sentence in the manual that describes the two has them the
other way round; the manual's own pictures and the files agree with each other.)

`Resources/AppIcon.icns` is made by `scripts/make-icon.sh`: `DuckDB_icon-darkmode.svg`, drawn
as it is (not redrawn, not recoloured, no effect on it), centred on a plain charcoal tile
(#1a1a1a, the dark of the logo files) in the shape of macOS app icons, with the clear space the
design manual (https://duckdb.org/design/manual/) asks for: the height of the D of the word on
every side, which is 0.44 of the disc's width. `scripts/make-icon.swift` has the measures.
The `.icns` is committed, so a build does not depend on the renderer; run the script again only
when the logo changes. The app declares no document icons of its own: the Finder makes them
from the app icon.

The icons of the app for Windows (`Windows/DUX/Assets/*.ico`) are made by
`scripts/make-windows-icon.swift`: the two files' shapes in the two files' colours, drawn at every
size Windows asks for, with the straight edges of the small shape on whole pixels at the small
sizes (the script holds its drawing against the files at 256 pixels and stops when they differ).
`dux-light.ico` is the lightmode file, `dux-dark.ico` the darkmode file, and `DUX.ico` the
lightmode file with a thin ring in its yellow at the disc's edge, for surfaces whose colour nobody
knows (`docs/WINDOWS.md`, "The icons", says which is shown where). The files are committed.

## The inline logo (icon and word)

`DuckDB_inline-lightmode.svg` and `DuckDB_inline-darkmode.svg` are the official inline logo
(the icon followed by the word "DuckDB") for light and for dark backgrounds, unchanged, from
the same design manual:

- repository: https://github.com/duckdb/duckdb-web, path `images/designmanual/`
- as served on 26 November 2026: https://duckdb.org/images/designmanual/DuckDB_inline-lightmode.svg
  and https://duckdb.org/images/designmanual/DuckDB_inline-darkmode.svg
- SHA-256: 24f1ec624c2663322e3a3160ae66dba7d36363f64d75464e17a0092dac4687ae (lightmode), 90f3e1ad30cd83d5c0f5cf3c71883e539d28aa0e197f44a9f532e6a7b814adde (darkmode)

They are not shown anywhere at present (the app is called dux; its windows carry no word mark).

## Where the icon is shown

- The app icon (above), and on Windows the taskbar's button and the window's title bar.
- The title of the DuckDB menu in the menu bar: the icon in its own colours, the lightmode
  file on a light menu bar and the darkmode file on a dark one, 16 points high.
  `Sources/DuckDB/Window/DuckDBLogo.swift` holds the two files' texts as they are (the app
  has no resource bundle besides its icon); when the files here change, that file is to be
  given the new texts.
