# Natural Earth

The outlines of the map that the geometry panel draws under a geometry: countries and
coasts, the lines between states and provinces, the counties of the United States, lakes,
rivers, and the names of countries, states, counties and some seven thousand places.

Nothing of Natural Earth is in this repository. `scripts/build-map-data.sh` fetches seven
archives of the 1:10m vector data from the project's download host
(https://naciscdn.org/naturalearth/10m/), checks each against a pinned SHA-256 sum, and has
`dux-map-build` make one file of them, `build/map/world.duxmap` (about 8 MB), which
the app carries in `Contents/Resources/Map` (on Windows, where `scripts/build-windows.ps1`
does the same, in `Map` beside the program). The file holds the same outlines cut into
squares at four levels of detail, reduced for each level and written as small whole numbers;
no attribute of the source other than the names and the ISO codes of countries is kept.

| Archive | Version | What is taken |
| --- | --- | --- |
| `cultural/ne_10m_admin_0_countries.zip` | 5.1.1 | the outlines of 258 countries and territories, their names and ISO codes |
| `cultural/ne_10m_admin_1_states_provinces_lines.zip` | 5.1.0 | the lines between states and provinces |
| `cultural/ne_10m_admin_1_states_provinces.zip` | 5.1.1 | the names of states and provinces and where to write them |
| `cultural/ne_10m_admin_2_counties.zip` | 5.1.1 | the outlines and names of counties (Natural Earth has them for the United States only) |
| `cultural/ne_10m_populated_places_simple.zip` | 5.1.2 | the names and positions of places |
| `physical/ne_10m_lakes.zip` | 5.0.0 | lakes |
| `physical/ne_10m_rivers_lake_centerlines.zip` | 5.0.0 | rivers |

The versions are those of the `VERSION.txt` inside each archive. The pinned sums are in the
script; `build/map/source.json` records them beside the sum of the file that was made.

## Licence

Public domain, for every one of the seven archives alike. The project's terms of use
(https://www.naturalearthdata.com/about/terms-of-use/, the same text as `LICENSE.md` of
https://github.com/nvkelso/natural-earth-vector):

> All versions of Natural Earth raster + vector map data found on this website are in the
> public domain. You may use the maps in any manner, including modifying the content and
> design, electronic dissemination, and offset printing.

> No permission is needed to use Natural Earth. Crediting the authors is unnecessary.

So the data may be changed, carried in an app and passed on, for any purpose, and nothing
has to be said. The pages of the lakes and rivers themes add that the supplementary European
rivers and lakes are "in the public domain and supplementary attribution to the European
Commission is optional".

## Credit

Not required, and given gladly: Made with Natural Earth. Free vector and raster map data
@ naturalearthdata.com.

## What the map shows

Borders are Natural Earth's default view of the world (its countries theme without a point
of view chosen); where a border is disputed, the line drawn is that theme's and says nothing
on anybody's behalf.
