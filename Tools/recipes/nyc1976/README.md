# NYC 1976 recipe files

The data `Tools/build_nyc1976.py` builds the NYC 1976 map from. None of it is the publishers' map data. The exceptions are the seven outlines and the stacked parts of eight towers in `geometry/`, the mask, and one centroid and area per building in the roster. Every footprint, road and shoreline is fetched fresh on your own Mac when you build.

| File | What it holds |
|---|---|
| `recipe.json` | The map's box, origin, river and package name, the Overture release it needs at least, the Hudson trim rule, and the acceptance checks (building count range, the 42 landmark names, River's distance from the edge). |
| `roster.tsv` | The buildings that stood in late 1976, one per line: layer (`current` City footprints by `doitt_id`, or `historical` footprints by `OBJECTID`), key, output id (`=` when it is the key) and a fingerprint: the footprint's centroid and area. A row matches when the id is the same, the centroid within 2 m and the area within 2 %. `read_roster` in the builder is the one place that reads it. |
| `corrections.json` | Changes to the City's rows (`update`: height in metres, name, or a building's parts), the hand-made buildings (`add`), and buildings kept out on purpose (`remove`, with the reason). Each entry has its method, status (`sourced` or `estimate`) and sources. |
| `geometry/handmade.geojson` | Seven outlines not in today's City data: the five original World Trade Center buildings (from OpenHistoricalMap, CC0), the Pan Am Building as an estimated octagon, and one estimated block standing in for the earlier buildings on the Swiss Bank Tower's site (drawn on that tower's City footprint). |
| `geometry/parts.geojson` | Optional. Reviewed building parts (stacked extrusions), each with an id `<correction key>:part:<name>`, its `parent`, `min_height` and `height` in metres, and sources. An `update` in `corrections.json` lists its parts under `parts` (`asset` and `ids`); the builder writes them as the map's `building_part` layer and marks the parent `has_parts`. |
| `land_mask.geojson` | Manhattan's land (`"role": "land"`), where roads are kept, and the rivers and bay around it (`"role": "water"`). Water outside both is left out. Made from Overture's water (ODbL) and the City's footprints. |
| `inputs.lock.json` | What the reference build was made from: each source's address, date, row count and SHA-256, and the Overture release. A build compares its own inputs with these and reports the drift. |

## Licences and sources

- `land_mask.geojson` is made from Overture's water (ODbL 1.0) and the City's footprints. It is offered under the ODbL 1.0, with the credit "© OpenStreetMap contributors, Overture Maps Foundation" and NYC Open Data · Office of Technology and Innovation (OTI).
- `geometry/handmade.geojson`: the five World Trade Center outlines come from OpenHistoricalMap ("Map data courtesy of OpenHistoricalMap, in the public domain unless otherwise noted"; these five are CC0 1.0, <https://www.openhistoricalmap.org/copyright>). The Pan Am Building octagon is an estimate. The Swiss Bank block is drawn on the City's footprint of that site.
- `roster.tsv`: the centroids and areas come from NYC Open Data's Building Footprints and Historical Building Footprints (Terms of Use: <https://data.cityofnewyork.us/stories/s/Terms-of-Use/k9k7-3cje>, provided without warranty).
- `geometry/parts.geojson`: the stacked parts of eight towers: the Empire State, Chrysler, Woolworth, Bank of Manhattan (40 Wall Street), RCA, Municipal, General Electric and Chanin buildings. Their outlines and tier heights come from OpenStreetMap, so the file is offered under the ODbL 1.0, with the credit "© OpenStreetMap contributors" (<https://www.openstreetmap.org/copyright>). Each part names its OpenStreetMap element and version. Where a part is a period value rather than OpenStreetMap's (the Empire State's mast top and antenna tip, the Woolworth Building's 241.4 m top) or a sloped roof cut into nested tiers, it is marked `estimate` and says why; period figures cite their sources in `height_sources`. The file's `retrieval` list records each download from OpenStreetMap.
- `corrections.json` cites its sources entry by entry.

A build stops only when a roster or correction target can't be found in either City layer, or a building part fails its checks. Everything else that has changed since the lock (new City rows, a newer Overture release, a building moved to the historical layer) is reported in the drift report and the receipt written beside the map.
