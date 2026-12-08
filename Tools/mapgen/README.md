# Gullfire map converter: reference

The map converter makes a Gullfire map from data that is not an Overture download: GeoJSON files, or 3D meshes in OBJ or glTF form. It is code only. No map data comes with it.

This file is the reference. For a step-by-step walk-through, read [GUIDE.md](GUIDE.md).

Contents: [What it does](#what-it-does) · [Requirements](#requirements) · [The commands](#the-commands) · [Helper tools](#helper-tools-for-real-data) · [The city config](#the-city-config) · [GeoJSON adapter](#the-geojson-adapter) · [OBJ adapter](#the-obj-adapter) · [glTF adapter](#the-gltf-adapter) · [Validation](#validation) · [Private adapters](#private-adapters) · [Limits](#limits) · [Rights](#rights) · [Running the tests](#running-the-tests)

## What it does

```
city config -> adapter -> raw/ and routes/river_chains.json -> validation -> build steps 2 to 8 -> package
```

The converter does the first three arrows and the check. It writes only two things into a map's folder: `raw/` and `routes/river_chains.json`. Everything after that is the same code that builds the Overture maps (`Tools/build_steps.sh`). You can run it yourself, or have the converter run it with `--build`.

The converter installs nothing. To fly a finished map, copy its folder, without `raw/`, into `~/Library/Application Support/Gullfire/Cities/`.

There is no in-app import. Maps are made on the command line.

### What it writes: the raw/ contract

`raw/` holds Overture-shaped GeoJSON Lines: one GeoJSON Feature per line, coordinates in WGS84 longitude and latitude. The adapter writes the layer files. The converter then adds `water_clipped.geojsonl` and `source.json`.

| File | Written by | Holds | Required |
|---|---|---|---|
| `building.geojsonl` | adapter | Polygon or MultiPolygon features | yes |
| `building_part.geojsonl` | adapter | Polygon or MultiPolygon features | yes, may be empty |
| `segment.geojsonl` | adapter | LineString or MultiLineString features | yes, may be empty |
| `water.geojsonl` | adapter | water features, as the source gave them | yes for the converter, may be empty |
| `water_clipped.geojsonl` | converter | water clipped to the map's box, with only `subtype` and `name` kept | yes |
| `division_area.geojsonl` | adapter | Polygon or MultiPolygon: area and place outlines | no |
| `division.geojsonl` | adapter | Point features: place points | no |
| `source.json` | converter | the map's box, origin, credit line and licences | yes |
| `.converter` | converter | marker: this folder belongs to the converter | always |

The properties the packer reads:

| Layer | Properties |
|---|---|
| building, building_part | `id` (a string; a building with no id is skipped), `height` (metres), `num_floors` (3.4 m each), `min_height` (parts, metres), `has_parts`, `is_underground`, `building_id` (parts), `names.primary`, `sources` |
| segment | `id`, `subtype` (`road`), `class`, `names.primary`, `sources`. Drawn classes: `motorway`, `trunk`, `primary`, `secondary`, `tertiary`, `residential`. The street graph also accepts `unclassified` and `living_street`. |
| water | `subtype` (`river`, `lake`, `water`, `canal`), `names.primary`, `sources`. Water lines count only for `river` and `canal`, and only as LineString |
| division_area | `subtype` (`macrohood`, `neighborhood`, or `locality` with a `division_id`), `names.primary`, `sources` |
| division | `id`, `local_type` (`city`, `town`, `village`), `sources` |

Height rule: `height` if it is a number, else `num_floors` times 3.4, else 6 m. A building with `has_parts: true` or `is_underground: true` is not drawn itself; its parts are. A building with `names.primary` and a height of 150 m or more becomes a landmark. A map can change that height with the city config's `landmarkMinHeight` (see [The city config](#the-city-config)); 150 m is the default when the key is absent.

`source.json` holds: `city`, `bbox`, `origin`, `overtureRelease`, `generatedUtc`, `layers`, `attribution`, `licences` (each with `dataset`, `license` and a `count`), `riverChains`, `converter` (`adapter` and `config`) and, only when the config sets it, `landmarkMinHeight`, and, only when the config sets a land mask, `landMask` (`file`, `sha256`, and the segment counts). `overtureRelease` is a historical field name that the package format needs. For a converted map it holds the config's `source.release`, or `none: <adapter> (<datasets>)`.

### What happens next: build steps 2 to 8

`Tools/build_steps.sh` runs steps 2 to 8 on a folder that has `raw/`:

| Step | What | Writes |
|---|---|---|
| 2 | pack the city package (`gullfire-pack`) | `manifest.json`, `solids.bin`, `lines.bin`, `obstacles.bin`, `landmarks.json` |
| 3 | Scenic route (`Tools/make_routes.py`) | `routes/scenic.json` |
| 4 | River route (`gullfire-pack routes`) | `routes/river.json` |
| 5 | legacy street routes, seeds 1 to 6 (`Tools/make_street_routes.py`) | `routes/street-N.json`, `routes/street-N.report.json`; the app does not fly these routes |
| 6 | build the street graph for endless flight (`Tools/make_street_graph.py`) | `streets.json` |
| 7 | mark streets that can start a loop for endless flight (`gullfire-pack loops`) | `streets.json`, rewritten |
| 8 | label data (`gullfire-pack labels`) | `map.bin`, `labels.json` |

Steps 3 and 4 are skipped when the map has no river or canal lines, or with `--no-river-routes`. Old `scenic.json` and `river.json` files are then deleted. The app does not fly legacy `street-N.json` routes.

`Tools/build_city.sh` (the Overture builder) now runs the same script after its download step. It also installs the package; the converter does not.

## Requirements

- A Mac with the Swift toolchain (the scripts ask for Xcode 27). Packing runs `swift run -c release gullfire-pack`.
- `uv` (https://docs.astral.sh/uv/). It supplies numpy and shapely for each run and installs nothing permanently. The first run needs the network to fetch them.
- `python3` for the commands that need only the standard library.
- `rsync`, only for the copy command in the guide. It ships with macOS.

Run every command from the repository root.

## The commands

### Tools/convert_city.py

```
uv run --with numpy --with shapely python -I Tools/convert_city.py <config> [--out DIR] [--build [--no-river-routes] [--out-of-core]]
uv run --with numpy --with shapely python -I Tools/convert_city.py --adapters
python3 -I Tools/convert_city.py --validate <city-dir> <config>
```

`<config>` is an id in `Tools/city-configs/`, or the path of a `.json` config anywhere. An argument that ends in `.json` is taken as a path.

| Option | What it does |
|---|---|
| `--out DIR` | Write the map to `DIR/<name>/`, where `<name>` is the config's `name`. Default: `Cities/<name>/` in this project (git-ignored). |
| `--build` | After a valid conversion, run `Tools/build_steps.sh` on the map's folder. |
| `--no-river-routes` | Passed to the build. Only with `--build`. |
| `--out-of-core` | Passed to the build. Only with `--build`. |
| `--adapters` | List the adapters found (public, and private if `GULLFIRE_PRIVATE_ADAPTERS` is set), one line each: id, tag, `public` or `private`, summary. Needs numpy and shapely, because the mesh adapters import them. |
| `--validate <city-dir> <config>` | Check the `raw/` folder in `<city-dir>` against the config. Changes nothing. Needs only the standard library. |

A run does this: loads and checks the config, finds the adapter, claims `raw/`, runs the adapter, clips the water, derives the river chains, scans the licences, writes `source.json`, prints notes about the river routes, validates, and then builds if you asked.

The converter owns a `raw/` folder only when it made it. The marker file `raw/.converter` says so. It refuses to write into a `raw/` that has files in it and no marker. In a folder it owns, it deletes its previous outputs first (the layers, `water_clipped`, `source.json`, `*.partial` files and `routes/river_chains.json`). If the adapter or shared conversion steps fail, the converter leaves no `source.json`. If validation fails, `source.json` remains, but the converter does not run the build. Fix the errors before building that folder. A `raw/` that an earlier run made without the marker is refused: delete it, or choose another `--out`.

An Overture config (adapter `overture`) is refused. Build those with `Tools/build_city.sh` or `Tools/fetch_city.py`.

Exit codes: `0` done and valid (and built); `1` conversion, validation or the build failed; `2` usage or a bad config.

### Tools/build_steps.sh

```
Tools/build_steps.sh <city-dir> [--out-of-core] [--no-river-routes]
```

| Option | What it does |
|---|---|
| `<city-dir>` | The folder that holds `raw/` (with `raw/source.json`) and `routes/river_chains.json`. |
| `--out-of-core` | Pack out of core. If the legacy street-route generator runs, cap it at 8 GB. Use this for wide maps. |
| `--no-river-routes` | Skip steps 3 and 4. Endless flight uses the street graph and does not need a river route. |
| `-h`, `--help` | Print the usage. |

It stops with exit 1 when `raw/source.json` or `routes/river_chains.json` is missing, when `uv` or `swift` is not found, or when a step fails. It prints the time and the peak memory of each step. Exit codes: `0` built, `1` a step failed, `2` usage.

### Tools/mapgen/examples/make_town.py

```
python3 -I Tools/mapgen/examples/make_town.py <folder> [--obj]
```

Writes a made-up town so you can try the converter without any map data. It uses only the standard library. The same folder always gets the same town.

It writes `data/buildings.geojson`, `data/roads.geojson`, `data/water.geojson` and `town.json` (a config for the GeoJSON adapter) into `<folder>`. With `--obj` it also writes `data/town.obj` (the same buildings as boxes) and `town_obj.json`, a config for the OBJ adapter that takes its roads and water from the same GeoJSON files. The town is 6 by 6 km, with a street grid every 150 m, a river and a lake. It has no real place: the configs put it at longitude 0, latitude 0. The data carries the licence `CC0-1.0`. The script prints the counts it wrote.

### Helper tools for real data

Seven tools in `Tools/mapgen/` get real data into the form the converter reads. They are not part of a conversion run; use them before it. `osm_to_geojson.py`, `raster_heights.py`, `arcgis_to_geojson.py`, `footprint_heights.py` and `draw_map.py` print their full help with `--help`. `geotiff.py` prints its help when run with no argument (it takes exactly one). `tm.py` is a module with no command line; its help is its docstring. [GUIDE.md](GUIDE.md) sections G and H walk through them. Read the licence of every source you use yourself.

| Tool | Run with | Takes | Writes |
|---|---|---|---|
| `osm_to_geojson.py` | `uv run --with shapely python -I ...` | `fetch` or `convert`, a folder, `--bbox W S E N` | `fetch`: `source/q_<layer>.overpassql` and `source/<layer>.osm.json` for building, road, water, area. `convert`: `data/buildings.geojson`, `roads.geojson`, `water.geojson`, `areas.geojson` |
| `raster_heights.py` | `uv run --with numpy --with shapely python -I ...` | a buildings GeoJSON, a height raster | measured buildings and tower-on-podium parts, as two GeoJSON files |
| `arcgis_to_geojson.py` | `python3 -I ...` | an ArcGIS layer URL (`.../FeatureServer/<n>` or `/MapServer/<n>`), an output path, `--bbox W S E N` | one GeoJSON FeatureCollection of the layer's features in the box, in WGS84 lon/lat. Prints the layer's copyright text and its ArcGIS item's licence text |
| `footprint_heights.py` | `uv run --with shapely python -I ...` | a buildings GeoJSON, a reference footprint GeoJSON, `--field` | the buildings with heights copied from the reference (`--out`; not written in `compare` mode), and a count and agreement report |
| `geotiff.py` | `uv run --with numpy python -I ...` | a GeoTIFF path or URL | prints its size, grid, projection and layout. Also a module that `raster_heights.py` uses |
| `tm.py` | a module only | | Transverse Mercator forward and inverse, for `raster_heights.py` |
| `draw_map.py` | `uv run --with numpy --with shapely python -I ...` | a map folder, a PNG path | a top-down picture of `raw/`, and of `routes/` when built |

Options that matter:

| Tool | Option | What it does |
|---|---|---|
| `osm_to_geojson.py` | `--bbox W S E N` | Required. The map's box. Features wholly outside it are dropped. |
| | `--large` | Allow a box over 100 km² (`fetch`). Without it such a box is refused. |
| | `--server URL` | Overpass endpoint (`fetch`). Default is the public server. |
| | `--area-levels A,B` | `admin_level` values for larger areas (`macrohood`) and neighbourhoods. Default `9,10`; one number is allowed. Give it to both steps. |
| | `--margin M` | Metres kept round the box when clipping water areas (`convert`). Default 500. |
| `raster_heights.py` | `--height R` | Height-above-ground raster (a CHM or nDSM): path or URL. |
| | `--surface S --ground G` | Instead of `--height`: a surface and a ground model on the same grid. Height is S minus G. |
| | `--dataset`, `--license` | Required. Credit written into each measured feature's `sources`. |
| | `--out-buildings`, `--out-parts` | Required. The two output files. |
| | `--proj P` | The raster's projection when it cannot be read from the file: `utm:18N`, `mtm:7` or `tm:<lon0>,<k0>,<fe>,<fn>`. |
| | `--bbox W S E N` | Leave out tower parts wholly outside the map's box. |
| | `--percentile P` | The percentile of the cells in an outline used as the height. 50 to 100, default 95. |
| | `--cache DIR` | Keep the raster windows read, so a second run reads nothing. |
| | `--base-dataset`, `--base-license` | The outlines' credit, for buildings that carry no `sources`. Both or neither. |
| `arcgis_to_geojson.py` | `--bbox W S E N` | Required. Features that touch the box. |
| | `--where SQL` | A filter the server applies, for example `"HEIGHT > 0"`. Default `1=1`. |
| | `--fields A,B` | Fields to keep. Default all. |
| | `--batch N` | Features per request. Default and limit: the layer's record limit. |
| | `--dataset`, `--license` | Written into each feature's `sources`. Both or neither. |
| | `--large` | Allow more than 200,000 features. |
| `footprint_heights.py` | `--field F` | Required. The reference's height property. |
| | `--dataset`, `--license` | Required. The reference's credit, written into `sources` of each building that takes a height. |
| | `--scale S` | Metres per unit of `--field`. Default 1; 0.3048 for feet. |
| | `--mode compare\|fill\|replace` | `compare` (default) changes nothing. `fill`: only buildings with no height. `replace`: every matched building; an earlier `height` is kept as `osm_height`. `--out` is required unless `compare`. |
| | `--min-overlap F` | Share of the building's own area the best reference footprint must cover. Above 0, at most 1. Default 0.5. |
| | `--keep-named` | A named building with a height keeps it. |
| | `--unmatched keep\|clear` | `clear`: an unmatched, unnamed building loses its `height` (kept as `osm_height`); a mapped `num_floors` stays. Refused when under a quarter of the buildings match. Default `keep`. |
| | `--base-dataset`, `--base-license` | The outlines' credit, for buildings that carry no `sources`. Both or neither. |
| `draw_map.py` | `--px M` | Metres per pixel, 0.5 to 100. Default 3. |

What the data tools do, in short:

- `arcgis_to_geojson.py` asks the layer for the ids of the features in the box that match `--where`, then fetches them in batches as GeoJSON in WGS84. The layer must answer in GeoJSON. It waits 5 s (or the server's `Retry-After`) and doubles on HTTP 429 or 5xx, up to six tries. It drops features lying wholly outside the box (servers that store data in another grid widen the box a little). If the server returns fewer features than it listed, it stops without writing, unless `--allow-short`. More than 200,000 features is refused without `--large`. Standard library only. It prints the item's licence text, or says why it found none; it does not decide whether you may use the data.
- `footprint_heights.py` matches each building to the reference footprint with the largest overlap, if that overlap covers at least `--min-overlap` of the building's own area. The reference height is `--field` times `--scale`, used when it is from 2 to 1000 m. A building that takes a height gets the reference's credit in `sources` (with `"property": "/properties/height"`) after its outline credit. Both inputs must be GeoJSON FeatureCollections in WGS84 lon/lat.

- `osm_to_geojson.py convert` writes Overture-style properties: `class`, `name`, `height` (only a plain number of metres), `num_floors`, `road_flags` and `level_rules` for bridges and tunnels, `subtype`, an `osm_id` and `sources` (`OpenStreetMap`, `ODbL-1.0`). `fetch` backs off on HTTP 429, 502, 503 and 504: it waits 20 s, doubles, and tries up to six times. The tool does not decide whether you may use or share what you make from OpenStreetMap.
- `raster_heights.py` projects each outline to the raster's grid. The raster's grid must be Transverse Mercator (UTM, MTM or another TM; the EPSG codes `tm.py` knows are UTM zones 1 to 60 north and south, NAD83 UTM zones 1 to 23 north, and 2949). Any other projection must be reprojected with GDAL first. The height is the 95th percentile (`--percentile`) of the cells inside the outline shrunk by 0.5 m, kept when at least 2 m. A building keeps its earlier `height` as `osm_height`. It splits tower-on-podium outlines into parts and drops or cuts overlapping outlines (see GUIDE section H for the rules). `geotiff.py` reads one band, strips or tiles, uncompressed or Deflate-compressed, with HTTP range requests; LZW, JPEG, several bands and rotated grids are refused.

## The city config

One JSON file per map. Format name: `gullfire-city/1`. The six Overture maps in `Tools/city-configs/` use the same format.

```json
{
  "format": "gullfire-city/1",
  "id": "town",
  "name": "Town",
  "bbox": [-0.027848, -0.028036, 0.027848, 0.028036],
  "origin": [0.0, 0.0],
  "river": "Test River",
  "note": "free text for people",
  "source": { "adapter": "geojson" }
}
```

| Key | Required | Meaning |
|---|---|---|
| `format` | yes | Must be `"gullfire-city/1"`. |
| `id` | yes | Must equal the file name without `.json`. |
| `name` | yes | The map's folder name and its city name in `source.json`. Not empty, no `/`, not starting with `.`. |
| `bbox` | yes | `[minLon, minLat, maxLon, maxLat]`. Longitudes within -180 to 180, latitudes within -90 to 90, min below max. |
| `origin` | yes | `[lon, lat]`, inside `bbox`. The centre of the map's local frame. |
| `river` | no | The name of the river that the Scenic and River routes follow. It must match the `names.primary` of river or canal LineStrings in the water layer. |
| `landmarkMinHeight` | no | Metres, above 0 and at most 1000. A named building at least this tall becomes a landmark. Default 150 when absent. It is written to `raw/source.json`, and `landmarks.json` records it as `minHeightM`. When it is below 150, the Scenic route flies each landmark pass at the landmark's height + 120 m (at least 200 m, at most 450 m, rounded up to 10 m) instead of 450 m. A map that leaves it out is unchanged. Also read from configs built by `Tools/fetch_city.py`. |
| `landMask` | no | A GeoJSON file of Polygon or MultiPolygon land in WGS84, as a path relative to the config's folder (an absolute path also works). Converter maps only: a config with `"adapter": "overture"` and a `landMask` is refused. A feature with no `role`, or `"role": "land"`, is land; features with any other role are ignored. Roads (`raw/segment.geojsonl`) are kept only on that land and cut at its edge. A segment flagged `is_bridge` that touches the land also keeps its run over water, out to the first land outside the mask. Buildings, water, places and the flight box are unchanged. A mask that cannot be read stops the run before `raw/` is touched. The street graph and the street names follow, because they read the roads. The mask is copied to `raw/land_mask.geojson`, and `raw/source.json` records it. |
| `note` | no | Free text. Nothing reads it. |
| `source` | yes | An object. It names its `adapter`; the rest belongs to that adapter. |

Any other key is an error. Relative input paths in `source` are resolved against the folder that holds the config file.

The local frame turns longitude and latitude into metres east and north of `origin`: east = (lon - lon0) x cos(lat0) x 111,320, north = (lat - lat0) x 110,574.

### River names and the River route

- With `"river": "<name>"`, the converter joins the river lines of that name into one path and the Scenic and River routes follow it. If no river line has that name, the conversion stops: `river '<name>' not found in the water layer`. If the river has no stretch more than 600 m inside the box's edge, it stops with a message that says to make the box larger or leave `river` out.
- With no `river`, the routes use a rule written for Chicago: a branch and a main stem that meet at a fork. If your rivers are not shaped that way, the Scenic and River routes will not build. The converter prints a note when this applies.
- With no river or canal lines in the box, there is no Scenic route and no River route. The converter prints a note. Endless flight uses the street graph and does not need a river.

## The GeoJSON adapter

Adapter id `geojson`. Reads GeoJSON or GeoJSON Lines, one input file per layer, applies a property mapping, stamps `sources`, gives ids, and writes `raw/<layer>.geojsonl`.

```json
"source": {
  "adapter": "geojson",
  "frame": "lonlat",
  "release": "2026 extract",
  "attribution": "Contains data from ...",
  "allowUnstated": [],
  "heightCap": 600,
  "layers": {
    "building": {
      "path": "data/buildings.geojson",
      "id": "BIN",
      "properties": {
        "height": { "from": "HEIGHT_FT", "scale": 0.3048 },
        "names.primary": "NAME"
      },
      "keep": true,
      "dataset": "Example Buildings",
      "license": "CC-BY-4.0"
    },
    "segment": { "path": "data/roads.geojson", "properties": { "subtype": { "value": "road" }, "class": "ROAD_CLASS" }, "dataset": "Example Roads", "license": "CC0-1.0" },
    "water":   { "path": "data/water.geojson", "properties": { "subtype": "KIND" }, "dataset": "Example Water", "license": "CC0-1.0" }
  }
}
```

### Source keys

| Key | Default | What it does |
|---|---|---|
| `adapter` | none | `"geojson"`. |
| `frame` | `"lonlat"` | `"lonlat"`: coordinates are WGS84 longitude and latitude. `"local"`: coordinates are metres east and north of the config's `origin`. |
| `release` | none | Written as `source.json`'s `overtureRelease`. When absent, it is `none: geojson (<datasets>)`. |
| `attribution` | empty | Opens the credit line. When empty, the line starts with the licences found. |
| `allowUnstated` | `[]` | Dataset names that have no licence on purpose. Without this, a source with no licence is a validation error. |
| `heightCap` | none | A number above 0 and at most 1000. `height` and `min_height` above it are cut to it, and counted. |
| `layers` | none | An object. See below. |

### Layers

Layer names: `building` (required), `building_part` (optional; an empty file is written when absent), `segment` (required), `water` (required; the input may hold no features), `division_area` (optional), `division` (optional). Any other name is refused.

An empty input is a `.geojsonl` file with no lines, or a FeatureCollection with an empty `features` list.

### Layer keys

| Key | Default | What it does |
|---|---|---|
| `path` | none, required | The input file. Relative to the config's folder, or absolute; `~` is expanded. `.geojson` and `.json` hold one FeatureCollection or one Feature. `.geojsonl`, `.geojsons`, `.geojsonseq`, `.jsonl` and `.ndjson` hold one feature per line. |
| `id` | none | The property (a dot path) that holds each feature's id. Must be a string or a whole number. Ids become strings. |
| `properties` | none | The mapping, `target: entry`. See below. |
| `keep` | `true` | Keep the input's other properties. With `false`, only `sources` and the mapped properties remain. |
| `dataset` | none | Written into `sources` for each feature that has none. |
| `license` | none | The licence written beside `dataset`. Leave it out when the dataset has none, and list the dataset in `allowUnstated`. |

Any other layer key is refused.

### The property mapping

Both sides are dot paths: `names.primary` is `{"names": {"primary": ...}}`. A mapping reads the input's properties as they came in, not as they change.

| Entry | Meaning |
|---|---|
| `"height": "HEIGHT_M"` | Copy the property `HEIGHT_M` to `height`. |
| `"height": {"from": "HEIGHT_FT", "scale": 0.3048}` | Copy it, as a number, multiplied by `scale`. Feet to metres is 0.3048. |
| `"subtype": {"value": "road"}` | Set a fixed value on every feature. |
| `{"from": "X", "default": 6}` | Use `default` when `X` is missing or null. |

`height`, `min_height` and `num_floors` are read as numbers; a numeric string such as `"12.5"` is accepted; an empty string counts as missing. Anything else that is not a number is refused, naming the file and the feature. A mapping only copies, scales or sets values. It cannot translate one value into another: if a road-type column holds codes that are not Overture class names, recode it first in a GIS tool, or set one class for the whole layer with `{"value": ...}`.

### Ids, sources and unchanged lines

- A feature with no id gets `<layer>-<line number>` (in a lines file) or `<layer>-<position>` (in a document). The same input always gives the same ids. If a generated id collides with an id in the input, the converter refuses and tells you to name the layer's `id` property. Ids must be unique within a layer.
- `sources` is `[{"dataset": ..., "license": ...}]`. A feature that already has `sources` keeps them.
- A feature that needs no change (it has an id and `sources`, no mapping alters a value, no cap applies, `frame` is `lonlat`) is written as the very same line it came in on, byte for byte. Any other feature is written as compact JSON.

### Refused

The adapter stops, naming the file and the line, for: a CRS other than WGS84 lon/lat; a coordinate outside longitude and latitude range (after the local frame, if any); a line that is not JSON or not a Feature; a feature with no geometry; a missing input file; an unknown key. The accepted CRS names are `urn:ogc:def:crs:OGC:1.3:CRS84`, `urn:ogc:def:crs:OGC::CRS84`, `EPSG:4326` and `urn:ogc:def:crs:EPSG::4326`. The tool does not reproject.

## The mesh adapters

OBJ and glTF share one block and one set of rules (`Tools/mapgen/mesh.py`). Each building is made from a mesh: its footprint is the union of the mesh's triangles seen from above, and its height runs from the ground to the mesh's top. Coordinates are metres about the config's `origin`, placed at longitude and latitude with the inverse of the local frame. Roads and water are not taken from meshes. They come from optional GeoJSON layers in the same config, or are left empty.

```json
"source": {
  "adapter": "obj",
  "frame": "local",
  "attribution": "...",
  "mesh": {
    "path": "data/town.obj",
    "up": "y",
    "scale": 1.0,
    "include": ["*"],
    "exclude": [],
    "buildings": "objects",
    "dataset": "My City",
    "license": "CC0-1.0"
  },
  "layers": {
    "segment": { "path": "data/roads.geojson", "properties": { "subtype": { "value": "road" }, "class": "KIND" } },
    "water":   { "path": "data/water.geojson", "properties": { "subtype": "T" } }
  }
}
```

### Source keys (mesh adapters)

| Key | Default | What it does |
|---|---|---|
| `adapter` | none | `"obj"` or `"gltf"`. |
| `mesh` | none, required | The mesh block, below. |
| `layers` | none | Optional GeoJSON layers: `segment`, `water`, `division_area`, `division`. Each takes the layer keys of the GeoJSON adapter. A missing `segment` or `water` is written as an empty file. |
| `frame` | `"lonlat"` | The frame of the GeoJSON layers only. `"local"`: metres east and north of `origin`. The mesh is always read as metres about `origin`. |
| `release`, `attribution`, `allowUnstated`, `heightCap` | as for the GeoJSON adapter | Same meaning. `heightCap` also cuts mesh building heights. |

Any other source key is refused. There is no `building` or `building_part` layer in `layers`: the mesh makes them.

### The mesh block

| Key | Default | What it does |
|---|---|---|
| `path` | none, required | The mesh file. Relative to the config's folder, or absolute. |
| `up` | `"y"` | `"y"`: right-handed, y up (east = x, north = -z, up = y). `"z"`: right-handed, z up (east = x, north = y, up = z). glTF files are always y-up. |
| `mirror` | `false` | `true` flips north and south. For files from a left-handed world. |
| `scale` | `1.0` | Metres per file unit. A number above 0. |
| `offset` | `[0, 0]` | `[east, north]` metres added after scaling. |
| `ground` | `"lowest"` | `"lowest"`: the lowest vertex among the included objects is ground level. Or a height in metres, on the up axis after scaling. |
| `include` | `["*"]` | Object names to use. Shell patterns, case-sensitive (`*`, `?`, `[abc]`). |
| `exclude` | `[]` | Object names to leave out. Applied after `include`. |
| `buildings` | `"objects"` | `"objects"`: one building per object. `"components"`: one building per connected piece of every object. Use `"components"` when a whole city is one object. |
| `parts` | `"components"` | With `buildings: "objects"`: the separate pieces of an object become building parts, so setbacks and stacked towers keep their shape. `"none"`: no parts. |
| `minArea` | `4` | Square metres. Smaller footprints are dropped and counted. |
| `minHeight` | `2` | Metres. Lower buildings and parts are dropped and counted. |
| `weld` | `0.001` | Metres. Vertices this close count as one when finding pieces. Above 0. |
| `groupBy` | `"object"` | OBJ only. `"object"`: names come from `o` lines. `"group"`: from `g` lines. |
| `dataset` | none | Written into every building's and part's `sources`. |
| `license` | none | The licence written beside `dataset`. |
| `names` | none | Names for buildings, from a file of points or from object names. See [Building names](#building-names). |

Any other key is refused. Set `dataset`. A building with no `sources` fails validation (`no-source`). Without a `license`, list the dataset in `allowUnstated`.

Each building carries `height`, `mesh_object` (the object's name) and `sources`, and `names.primary` when `names` gives it one. A building made of several pieces gets `has_parts: true`, and its parts carry `building_id`, `height` and `min_height`. Building ids are the object's name; with `buildings: "components"` they are `<name>-1`, `<name>-2` and so on; parts are `<id>-part-<n>`.

The converter prints one line for the mesh: `objects`, `excluded`, `empty`, `tooSmall`, `tooLow`, `buildings`, `parts`, `capped`, `triangles` and `ground`.

### Building names

A mesh holds no names. The `names` key in the mesh block gives buildings a `names.primary`, from object names, from a file of points, or both.

```json
"names": {
  "objects": { "tower_*": "Main Tower" },
  "path": "data/names.geojson",
  "properties": { "names.primary": "NAME" },
  "maxDistance": 25,
  "dataset": "My names",
  "license": "CC0-1.0"
}
```

| Key | Default | What it does |
|---|---|---|
| `objects` | none | Object-name patterns (shell patterns, as for `include`) mapped to a name. The first pattern that matches a building's `mesh_object` names it. With `buildings: "components"`, every piece of a matching object gets the name. |
| `path` | none | A GeoJSON or GeoJSON Lines file of Points, read in the source's `frame` (`local` metres, or `lonlat`). Relative to the config's folder. Any other geometry is refused. |
| `properties` | `{"names.primary": "names.primary"}` | Where each point keeps its name, as a GeoJSON property mapping. Only `names.primary` is used. |
| `maxDistance` | `25` | Metres. A point inside no footprint names the nearest building this close. `0` turns this off. |
| `dataset`, `license` | none | Added to each named building's `sources`, with `"property": "names"`, so the names' licence is credited. |

At least one of `objects` and `path` is needed. Any other key is refused.

How names are placed:

1. Object names come first.
2. Then each point, in file order. It goes to the building whose footprint holds it (on the edge counts); when several do, the tallest. Otherwise it goes to the nearest building within `maxDistance`. Otherwise it is unmatched.
3. A building has one name. A point that lands on a building that already has one is counted as a `duplicate` and not used.

The converter prints a `names:` line with `points`, `matched` (inside a footprint), `nearest`, `unmatched`, `duplicate`, `unnamed` (a point with no name) and `byObject`. A note then lists the first 10 unmatched names with their position in metres, since those are the ones to fix.

**Landmarks need 150 m by default.** A landmark is a named building whose top is at least the map's landmark height: 150 m, or the config's `landmarkMinHeight` when it sets one. A lower building keeps its name in `raw/` but shows no landmark label. The rule is applied when the package is packed, not by the converter.

## The OBJ adapter

Adapter id `obj`. It reads `v` lines and `f` lines (a face may be `v`, `v/vt`, `v//vn` or `v/vt/vn`; negative indices work; polygons are split into triangles) and `o` or `g` lines for names. It ignores everything else (`vt`, `vn`, `usemtl`, `mtllib`, `s`, `l`, `p`). Faces before the first name belong to an object named after the file. A name that returns later adds to the same object. The file is read as UTF-8.

## The glTF adapter

Adapter id `gltf`. It reads `.glb` and `.gltf` (glTF 2.0).

- It returns one mesh per node that has a `mesh`, in world space, with every node transform applied (`matrix`, or translation, rotation and scale). The default scene is used, or scene 0; with no scenes, every node that is nobody's child. A node reached twice gives two buildings.
- Names: the node's name, else the mesh's name, else `node<index>`. A repeated name gets `#2`, `#3` and so on.
- Triangle modes 4, 5 and 6 are used. Points and lines are skipped. `POSITION` must be float VEC3; indices may be unsigned byte, short or int, or absent.
- Buffers come from the GLB's binary chunk, a base64 `data:` URI, or a file in the `.gltf`'s folder or below it. An absolute path, a URL, or a path that leads out of that folder is refused. The reader never touches the network.
- It refuses, with a message that starts with the file's name: glTF other than 2.x; any `extensionsRequired` (compressed meshes need re-exporting without compression); sparse accessors; `POSITION` that is not float VEC3; a read outside its buffer; a bad GLB header; bad JSON.

## Validation

The converter validates `raw/` before anything is packed, and `--validate` runs the same check by hand. It never guesses and never changes data. Each problem has a code. Up to 10 messages per code are printed. Exit code 1 on any error.

| Code | Means |
|---|---|
| `bad-json` | A line that is not JSON, or not a GeoJSON Feature. |
| `missing-layer` | `building`, `building_part`, `segment` or `water_clipped` is missing. (It may be empty; it must be there.) |
| `no-geometry` | A feature with no geometry. |
| `wrong-type` | A geometry type the layer does not take. |
| `crs` | A feature declares a CRS other than WGS84 lon/lat. |
| `bad-coordinate` | A coordinate that is not two or three finite numbers, or outside -180..180 / -90..90. |
| `ring-open` | A polygon ring whose last point is not its first. |
| `ring-short` | A polygon ring with fewer than 3 distinct points. |
| `outside-box` | A feature wholly outside the map's box by more than 0.0001 degrees (about 8 to 11 m). Division points use the box padded by 0.1 degrees. |
| `height-range` | `height`, `num_floors` or `min_height` is not a number; or the height, `num_floors` x 3.4 or `min_height` is outside 0..1000 m; or `min_height` is not below the top. |
| `missing-id` | A building or segment with no `id`. |
| `bad-id` | An `id` that is not a string. |
| `duplicate-id` | An `id` used twice in one layer. |
| `no-source` | A feature with no `sources` entry naming a dataset. |
| `unstated-licence` | A source with no licence, and its dataset is not in `allowUnstated`. |
| `source-json` | `raw/source.json` is missing, lacks a required field, or has a `bbox` or `origin` that is not the config's. |
| `not-credited` | A dataset and licence in the data that `source.json`'s `licences` does not list. |

Counted and printed, but not errors: features that cross the box edge (kept whole, except water, which is clipped); features just outside the edge, within the slack; water subtypes and road classes the packer does not draw; water lines that are not river or canal. The report also counts buildings by height source (measured, floors, default) and lists the licences found.

## Private adapters

You can write your own adapter and keep it outside this repository. The converter finds it through an environment variable.

```bash
export GULLFIRE_PRIVATE_ADAPTERS=/path/to/my-adapters
```

- The variable names a folder. Every `.py` file in it whose name does not start with `_` is loaded as an adapter. The folder needs no `__init__.py`.
- The folder must exist and must be outside this repository. If it is not a folder, or it is inside the repository, the converter stops and says so. An empty variable counts as unset.
- Use the tag `restricted` for an adapter that is not to be published. The converter refuses a `restricted` adapter that sits in `Tools/mapgen/adapters/`; only `public` adapters live there. A test fails the release if one does.
- Two adapters with one `ID` are refused. A module that cannot be loaded, or lacks something below, is refused with its file named.
- `uv run ... Tools/convert_city.py --adapters` lists all adapters and marks the private ones.

### The adapter contract

A module defines:

| Name | Type | Meaning |
|---|---|---|
| `ID` | non-empty string | Unique among all adapters. A config's `source.adapter` names it. |
| `TAG` | `"public"` or `"restricted"` | Anything else is refused. |
| `SUMMARY` | non-empty string | One line for people. Shown by `--adapters`. |
| `sources(config)` | function | The datasets and licences it will write into `sources`, as `[{"dataset": ..., "license": ...}]`. |
| `convert(config, raw_dir)` | function | Write the layer files into `raw_dir` and return a report dict. |

`convert` must write `building.geojsonl`, `building_part.geojsonl`, `segment.geojsonl` and `water.geojsonl` (each may be empty), and may write `division_area.geojsonl` and `division.geojsonl`. Every feature needs the properties listed under [the raw/ contract](#what-it-writes-the-raw-contract), and every feature needs `sources`. Coordinates are WGS84 longitude and latitude.

The report may hold `"layers": {layer: {stat: number, ...}}`; the converter prints each as one line. `config` is the checked city config: `id`, `name`, `bbox` and `origin` as tuples, `river` if given, `source` (your block, unchecked), and `config_dir`, the folder of the config file, for resolving relative input paths. An adapter signals a refusal by raising `ValueError` or `OSError`; the converter prints the message. Any other exception is printed with its type. Nothing here gives an adapter access to `gullfire-pack`; it only writes `raw/`.

The converter puts `Tools/` on the import path, so an adapter may `from mapgen.adapters import geojson` or `from mapgen import mesh` and reuse them (they need numpy and shapely, which `uv run` supplies).

## Limits

- Input is WGS84 longitude and latitude, or local metres. The tool does not reproject.
- Adapters: GeoJSON, GeoJSON Lines, OBJ, glTF and your own private ones. There is no OpenStreetMap `.pbf` adapter, and none for Shapefile, GeoPackage or CityGML. Convert those first with a GIS tool. OpenStreetMap from the Overpass API is the exception: `osm_to_geojson.py` makes GeoJSON from it (checked on two cities).
- A footprint with no height is 6 m, unless you give it one, for example with `raster_heights.py` from a lidar height raster. That tool takes Transverse Mercator rasters only.
- Buildings from meshes are flat-topped extrusions. Roof shapes are lost. There is no terrain: the ground is flat.
- A mesh has no names of its own. Buildings get names only through `names` (object patterns or a file of points). Roads and water must come from GeoJSON.
- Heights must be within 0 to 1,000 m.
- Only `river` and `canal` lines make river chains, and only as LineString. A MultiLineString river is ignored. A river line that leaves the box and comes back is split by the clipping into a MultiLineString, which is then ignored for the river chains (from reading the code; not tested).
- A `.geojson` or `.json` document is read whole into memory. For big data use a `.geojsonl` file.
- Street names and road classes come only from the properties you supply.
- Endless flight uses the street graph. Split roads at junctions so connected pieces share a point. See [GUIDE.md](GUIDE.md), section D.
- The map's place: a map with `frame: local` and `origin` `[0, 0]` has no real place. `source.json` and the manifest carry a box that does not match anywhere.
- Timings measured so far (2026-11-29 and 2026-11-30): converting Chicago's Overture-shaped data through the GeoJSON adapter took about 4 s; steps 2 to 8 on that map took about 41 s, with a peak of 0.2 GB per step; 5,000 mesh buildings of three pieces each (180,000 triangles) converted and validated in 3.5 s; the generated example town (`make_town.py`, 6 by 6 km) built in 39 s. Not measured on files from real exporters.

## Rights

- The tool is code only. No map data ships in the repository, and none is fetched by the converter. Four helpers fetch from the network, only when you run them: `osm_to_geojson.py fetch` (from an Overpass server), `arcgis_to_geojson.py` (from an ArcGIS layer URL you give it), `raster_heights.py` (from a raster URL you give it) and `geotiff.py` (it reads a URL if you give it one).
- Every adapter carries a tag, `public` or `restricted`. Only public adapters are in the repository. Restricted ones live in the folder `GULLFIRE_PRIVATE_ADAPTERS` names, outside it.
- The tool writes the datasets and licences it finds into `raw/source.json`, and the package's manifest carries them. It does not judge them. A dataset with no stated licence is refused unless you list it in `allowUnstated` on purpose.
- The credit line is built from `source.attribution` and the sources actually present: each stated licence is named with its datasets, and each unstated source is named as "Includes X data."
- A map you make is yours to handle, under the terms of the sources you used. Whether you may use a source, and whether you may share what you make from it, is your decision and your responsibility. The tool is not legal advice.

## Running the tests

```bash
Tools/test_mapgen.sh
```

Unit tests for the converter (standard library `unittest`; numpy and shapely come from `uv`). They download nothing and need no map data. `Tools/test_mapgen.sh -k config` runs only the tests whose name matches `config`.

```bash
Tools/test_build_city.sh
```

Tests for argument handling and the preflight of `Tools/build_city.sh`, `Tools/build_chicago.sh` and `Tools/build_steps.sh`. They download and build nothing. Exit 0 when every check passes.
