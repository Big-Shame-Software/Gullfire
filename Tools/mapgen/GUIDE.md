# Making a Gullfire map from your own data

This guide takes you through the map converter step by step. For every option and key, see [README.md](README.md).

Gullfire is built from source. There is no download and no in-app import. You make a map on the command line, copy it into a folder, and Gullfire reads it at launch. You need a Mac that can build Gullfire (see the repository README).

You need a Mac with the Swift toolchain (the scripts ask for Xcode 27) and `uv` (https://docs.astral.sh/uv/). Run every command from the repository root. The examples keep their scratch files in `/tmp`; use any folder you like.

Which section to read:

- A: try the tools on a generated town first. Nothing to download.
- B: you have map data in GeoJSON form, or can make it.
- C: you have 3D models, in OBJ or glTF form.
- D: read this before you build. It covers roads and the street graph for endless flight.
- E: something was refused.
- F: licences.
- G: a map from OpenStreetMap, start to finish. Québec is the example here and in H. The same tools were also used for New Orleans.
- H: what to do when your data is thin: no heights, no routes, no landmarks.

## A. Try it first with the generated town

The town is made-up. It has no real place and no licence worries: the data is generated and tagged `CC0-1.0`. It is a good way to check that your Mac can build a map end to end.

Make the town. This writes the data and a config, `town.json`, into `/tmp/town`.

```bash
python3 -I Tools/mapgen/examples/make_town.py /tmp/town
```

It prints how many road pieces and buildings it wrote. The same folder always gets the same town.

Convert it. This writes the map's `raw/` folder into `/tmp/town/out/Town` and checks it.

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/town/town.json --out /tmp/town/out
```

The first run fetches numpy and shapely, so it needs the network. The output ends with a validation report and `Town: raw/ written and valid in ...`. If it says `no errors`, the data is fit to pack.

Build it. The build packs the map, makes the Scenic and River routes, builds the street graph, and writes the labels. Each step prints its time and peak memory.

```bash
Tools/build_steps.sh /tmp/town/out/Town
```

On the Mac used for the 2026-11-30 test, the build took 39 s. Your time will differ.

The converter can do both in one command: add `--build` to the convert command.

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/town/town.json --out /tmp/town/out --build
```

Install it by copying the folder, without `raw/`, into the folder Gullfire reads. Make the folder first if it is not there.

```bash
mkdir -p "$HOME/Library/Application Support/Gullfire/Cities"
```

```bash
rsync -a --exclude raw /tmp/town/out/Town/ "$HOME/Library/Application Support/Gullfire/Cities/Town/"
```

Start Gullfire. Your map should appear in the map list. If it does not, check the folder name and that `manifest.json` is inside it. To remove the map later, delete that `Town` folder.

You can also try the mesh path. Add `--obj` and the generator writes the same buildings as an OBJ file and a second config, `town_obj.json`. Roads and water still come from the GeoJSON files.

```bash
python3 -I Tools/mapgen/examples/make_town.py /tmp/town --obj
```

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/town/town_obj.json --out /tmp/town/out
```

That map is named `TownMesh`, so it lands in `/tmp/town/out/TownMesh`. Its buildings carry no names, so it has no landmarks (see C, step 7 to add them). Open `/tmp/town/town.json` and `/tmp/town/town_obj.json` as worked examples of both kinds of config.

## B. A map from public GIS data in GeoJSON

### 1. Find data

You need up to four kinds of data for one area:

- building footprints (polygons), ideally with a height;
- roads (lines);
- water (polygons, and lines for rivers and canals);
- optionally, neighbourhood and town outlines and points, which give the map its area and place names.

Look in these kinds of place: national mapping agencies, city open-data portals, OpenStreetMap or Overture extracts, and national 3D building datasets. Whatever you find, read its licence yourself. Nothing in this repository says any dataset is free to use.

Building footprints with no height still work. Each such building is drawn 6 m tall. Heights are what make a city look like one.

OpenStreetMap does not come as GeoJSON you can use as it is. Section G shows how to get it there with a helper tool. Section H shows where heights can come from when your footprints have none.

### 2. Check the licence

Before you download anything big, find the data's licence on the publisher's own page. Note three things: what the licence is called, what credit it asks for, and whether it allows what you plan to do. Write them down. You will put the dataset name and licence into the config. See section F.

### 3. Check the coordinate system

The converter takes only WGS84 longitude and latitude: numbers like `-87.63, 41.88`, longitude first. Many public datasets use a projected system instead, with coordinates in metres or feet that run into the hundreds of thousands. The converter refuses those. It does not reproject. A GeoJSON file that declares another CRS is refused too.

To check, open the file in a text editor and look at the first coordinate. Longitude is within -180 to 180, latitude within -90 to 90.

If your data is projected, reproject it to WGS84 longitude and latitude first. A desktop GIS can do this; look for its export or "save as" option and choose a GeoJSON output in EPSG:4326. GDAL's `ogr2ogr` can do it from the command line, for example (needs GDAL installed; not run as part of these docs):

```bash
ogr2ogr -f GeoJSON -t_srs EPSG:4326 /tmp/mymap/data/buildings.geojson /tmp/mymap/source/buildings.shp
```

Then check the first coordinate again. If the numbers are the wrong way round (latitude first), the map will land outside its box and validation will say `outside-box`.

If your data comes as Shapefile, GeoPackage or CityGML, convert it to GeoJSON the same way. The converter has no adapter for those formats. OpenStreetMap data (an Overpass or `.osm.json` answer) is not GeoJSON either: use `Tools/mapgen/osm_to_geojson.py` (section G).

### 4. Work out the box and the origin

The `bbox` is `[minLon, minLat, maxLon, maxLat]`: the area of the map. The `origin` is a point inside it, `[lon, lat]`. Pick the middle.

Keep the box to the area your data covers. A feature wholly outside the box by more than about 10 m is an error. A feature that crosses the edge is kept whole.
If you cut your box smaller after you downloaded the data, the features that now lie wholly outside it are `outside-box` errors. Either download with the box you will use, or drop what falls outside. `osm_to_geojson.py` drops them for you. A `building_part` is judged on its own: a part of a building that crosses the edge can lie wholly outside the box and fail, even though its building is kept whole. `raster_heights.py --bbox` leaves out tower parts wholly outside the box for this reason.

Large boxes need memory and time. Steps 2 to 8 on Chicago's 6 by 8 km took about 40 s. If you have a wide area, add `--out-of-core` when you build.

### 5. Write the config

Make a folder, put your data in a `data` subfolder, and write the config next to it. The config's file name must be its `id` plus `.json`. Relative paths in it are relative to the config's own folder.

```json
{
  "format": "gullfire-city/1",
  "id": "mymap",
  "name": "MyMap",
  "bbox": [-0.05, 51.45, 0.05, 51.55],
  "origin": [0.0, 51.5],
  "river": "River Example",
  "source": {
    "adapter": "geojson",
    "attribution": "Contains data from Example Agency.",
    "layers": {
      "building": {
        "path": "data/buildings.geojson",
        "id": "BLDG_ID",
        "properties": {
          "height": { "from": "HEIGHT_FT", "scale": 0.3048 },
          "names.primary": "NAME"
        },
        "dataset": "Example Buildings",
        "license": "CC-BY-4.0"
      },
      "segment": {
        "path": "data/roads.geojson",
        "properties": {
          "subtype": { "value": "road" },
          "class": { "value": "residential" },
          "names.primary": "STREET"
        },
        "dataset": "Example Roads",
        "license": "CC0-1.0"
      },
      "water": {
        "path": "data/water.geojson",
        "properties": { "subtype": "KIND", "names.primary": "NAME" },
        "dataset": "Example Water",
        "license": "CC0-1.0"
      }
    }
  }
}
```

The names in capitals (`HEIGHT_FT`, `STREET`) are made up. Use the property names in your own files. Open a file and look at one feature's `properties`.

What each part does:

- `name` becomes the map's folder name. `river` is optional (see section D). If you give it and no river or canal line has that name, the conversion stops. Remove the key if your water has no named river line.
- `properties` maps your property names to the ones Gullfire reads. The key is the target, the value is where to read it. `names.primary` is a dot path: the street or building name.
- **Feet to metres.** Heights must be in metres. If your data is in feet, use `"height": { "from": "HEIGHT_FT", "scale": 0.3048 }`. The mapping multiplies by `scale`.
- **Floors only.** If you have a floor count and no height, map it to `num_floors`. Each floor is 3.4 m.
- **One field only.** A mapping copies one field, or sets one value. For OpenStreetMap that is enough: its `highway` values are already the class names, and `osm_to_geojson.py` writes them as `class`.
- **Text heights.** A height that is text, such as OpenStreetMap's `"12 m"` or `"40'"`, is refused. Clean it first. `osm_to_geojson.py` keeps only plain numbers of metres.
- **Bridges.** The street graph keeps its stretches out from under bridges and raised roads. A road with `road_flags` `[{"values": ["is_bridge"]}]`, or with `level_rules` of 1 or more (and no `is_tunnel`), closes any other street within 8 m of it. `osm_to_geojson.py` writes these properties from `bridge`, `tunnel` and `layer`; for other GeoJSON, add them to the roads yourself. The GeoJSON adapter passes them through when `keep` is `true` (the default).
- **Roads.** Give roads `subtype` `road` and a class such as `motorway`, `trunk`, `primary`, `secondary`, `tertiary` or `residential`. A mapping cannot translate codes. If your road column holds codes that are not those names, either set one class for all with `{"value": "residential"}` as above, or recode the column in a GIS tool first.
- **Water.** `subtype` must be one of `river`, `lake`, `water` or `canal` to be drawn. Lines count only for `river` and `canal`, and must be LineStrings. If one file holds only lakes, use `"subtype": { "value": "lake" }`.
- **Ids.** Each building and road needs an id, unique in its layer. `"id": "BLDG_ID"` names the property that holds it. If you leave `id` out and the features have none, the converter makes `<layer>-<number>` ids. If the input already has an id that clashes with a made one, the converter stops and says to name the id property.
- **Sources and licences.** `dataset` and `license` are written into every feature that has no `sources`. Every feature must end up with a dataset. If a dataset truly has no licence, leave `license` out and add the dataset's name to `"allowUnstated": ["..."]` in `source`. Otherwise validation fails with `unstated-licence`.
- **Two datasets on one feature.** A feature that already has `sources` keeps them, and each dataset in it is credited. A feature can carry two: for example OpenStreetMap for the outline and a lidar survey for the height. `raster_heights.py` writes this (section H).
- **Credit.** `attribution` opens the credit line that goes into the package. The licences found follow it automatically.
- **Layers with no data.** `water` is required but may be an empty file. `building_part` is optional.
- **Neighbourhoods and places.** Add `division_area` and `division` layers for area and place names. They are optional. See the README for the properties they need.
- **Odd heights.** A height outside 0 to 1,000 m is an error. If a few bad values are the problem, `"heightCap": 600` in `source` cuts heights above 600 m to 600 and counts them.

### 6. Convert and read the report

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/mymap/mymap.json --out /tmp/mymap/out
```

The report lists, for each layer, how many features were read and how many passed through unchanged; how many got a made-up id, a stamped source or a capped height; the heights by origin (measured, floors, default); and the licences found. Check these numbers against what you expect. If most heights say `default`, your height mapping did not match.

The converter also prints notes about the river routes. Read them (section D). One of them looks like this:

```
river path <name>: <n> points, <length> m, shift (<east>, <north>), <k> return points outside the margin
```

The length, in metres, is the stretch of river the River route flies: the longest run of the named river that lies more than 600 m inside the map's edge. The shift, in metres east and north, is how far the high return leg runs to one side of the river; the side that keeps more of the leg inside the map is chosen. `<k>` counts the points of the shifted leg that still fall outside the margin. If `<k>` is large, the return leg runs near or past the edge, and a wider box on that side gives it room.

### 7. Validate

The converter validates automatically. To check a folder again, or after fixing it by hand:

```bash
python3 -I Tools/convert_city.py --validate /tmp/mymap/out/MyMap /tmp/mymap/mymap.json
```

It prints `no errors` or one `ERROR <code>` block per problem. Section E lists what to do. This command needs only `python3`, not `uv`. That is deliberate: you can check a folder on a machine that has nothing installed.

### 8. Build and install

```bash
Tools/build_steps.sh /tmp/mymap/out/MyMap
```

Then copy it in. Leave out `raw/`.

```bash
rsync -a --exclude raw /tmp/mymap/out/MyMap/ "$HOME/Library/Application Support/Gullfire/Cities/MyMap/"
```

Start Gullfire. Your map should appear in the map list. If it does not, check the folder name and that `manifest.json` is inside it.

## C. A map from 3D models or a game's files

You can make a map from 3D models: a city model from a mapping or modelling project, or geometry exported from a game's files. Buildings come from the models. Roads and water do not: they come from GeoJSON you draw.

### 1. Get the geometry out as OBJ or glTF

The converter reads Wavefront OBJ (`.obj`) and glTF 2.0 (`.gltf` or `.glb`). If your models are in another format, open them in a 3D editor and export one of these. If the models sit inside a game's files, [EXTRACTING.md](EXTRACTING.md) describes a method for reading a game's level files yourself, and it suggests private use. We aren't lawyers, and what you do with your own files is your business, not ours. This guide does not cover breaking any protection, and the converter does not read game files itself.

When you export:

- Export the buildings only if you can. Leave out terrain, trees, props and sky.
- Keep each building a separate named object. For OBJ that means `o` lines; for glTF, a named node with a mesh. If a city arrives as a single object, use `buildings: "components"` (below).
- Triangles or polygons are both fine for OBJ. For glTF, do not use compression (Draco or meshopt): export without it, or the converter refuses the file. Keep binary data inside the `.glb`, or beside the `.gltf`.

### 2. Axes and units

Two things have to be right: which axis is up, and how big one file unit is.

- `up`: `"y"` (the default) when y is up. glTF is always y-up. `"z"` when z is up. The files are taken as right-handed. If the finished map looks like a mirror image, set `"mirror": true`.
- `scale`: metres per file unit. A file in metres: `1.0`. In centimetres: `0.01`. In feet: `0.3048`. Check with one building you know the size of, after converting: its `height` in `raw/building.geojsonl`.
- `offset`: `[east, north]` metres added after scaling. Use it to line the buildings up with roads you draw.
- `ground`: `"lowest"` makes the lowest vertex of the buildings you include the ground. If the buildings stand at a known height, give that number in metres instead.

### 3. Choose the buildings

`include` and `exclude` are lists of name patterns. `*` matches anything, `?` one character, `[abc]` one of a set. They are case-sensitive. A name is used when it matches `include` and does not match `exclude`.

To see the names: for OBJ, run `grep '^o ' path/to/file.obj`. For glTF, the names are the nodes' names in your 3D editor. After a run, every building in `raw/building.geojsonl` carries a `mesh_object` property with the name it came from, so you can see what was used. Example:

```json
"include": ["bldg_*", "house*"],
"exclude": ["*_roof_extra", "tree*"]
```

The converter prints counts: how many objects were `excluded`, `empty`, `tooSmall` (under `minArea`, 4 m² by default) or `tooLow` (under `minHeight`, 2 m). If `buildings` is `0`, look there first.

### 4. Objects or components

- `"buildings": "objects"` (the default): one building per object. The separate pieces of an object become parts of it, so a tower on a podium keeps its setback. Use `"parts": "none"` to turn that off.
- `"buildings": "components"`: one building per connected piece. Use it when a whole district is one object.

A building's footprint is what you would see looking straight down at the mesh. Its height is from the ground to the top.

### 5. The placeholder place

A game world, or a model with no map reference, has no real longitude and latitude. The converter gives it a placeholder place: a map frame in local metres about an origin of `[0, 0]`. The map then sits at longitude 0, latitude 0. It does not mean anything; it is only where the map's numbers are anchored. The package's box and origin record that spot. Do not read it as a real location.

Set `"frame": "local"` and `"origin": [0.0, 0.0]`. Then work out the `bbox` from the size of your world in metres. At latitude 0 one degree of longitude is 111,320 m and one degree of latitude is 110,574 m:

- degrees of longitude = metres / 111,320
- degrees of latitude = metres / 110,574

Take half of each size, add a margin of about 100 m, and use it both sides of 0. For a world 4,000 m by 4,000 m with 100 m of margin: 2,100 m each way, so 0.018865 degrees of longitude and 0.018992 of latitude:

```json
"bbox": [-0.018865, -0.018992, 0.018865, 0.018992],
"origin": [0.0, 0.0]
```

Round up. A building outside the box by more than about 10 m is a validation error. A box a little too big costs nothing.

### 6. The config

```json
{
  "format": "gullfire-city/1",
  "id": "mycity",
  "name": "MyCity",
  "bbox": [-0.018865, -0.018992, 0.018865, 0.018992],
  "origin": [0.0, 0.0],
  "river": "The River",
  "source": {
    "adapter": "obj",
    "frame": "local",
    "attribution": "Models by ...",
    "mesh": {
      "path": "data/city.obj",
      "up": "y",
      "scale": 1.0,
      "include": ["*"],
      "exclude": ["terrain*"],
      "buildings": "objects",
      "dataset": "My City Models",
      "license": "your own words, or the licence"
    },
    "layers": {
      "segment": {
        "path": "data/roads.geojson",
        "properties": { "subtype": { "value": "road" }, "class": "KIND", "names.primary": "NAME" },
        "dataset": "My City Roads",
        "license": "your own words, or the licence"
      },
      "water": {
        "path": "data/water.geojson",
        "properties": { "subtype": "T", "names.primary": "N" },
        "dataset": "My City Water",
        "license": "your own words, or the licence"
      }
    }
  }
}
```

For glTF use `"adapter": "gltf"` and a `.glb` or `.gltf` path. `up` stays `"y"`.

Set `mesh.dataset`. Buildings with no source fail validation. If there is no licence, leave `license` out and list the dataset in `"allowUnstated"`.

### 7. Names and landmarks

A mesh holds no names. To name buildings, add a `names` block to `mesh`. You can name buildings by their object names, by points, or both.

By object name, when the objects are already named in a useful way:

```json
"names": { "objects": { "tower_main*": "Main Tower", "hotel_*": "Grand Hotel" } }
```

By points, when you know where things are: make a GeoJSON file of Points, one per named building, in the same frame as your roads (metres about the origin with `"frame": "local"`). Put each name in a property:

```json
"names": {
  "path": "data/names.geojson",
  "properties": { "names.primary": "NAME" },
  "dataset": "My City Names",
  "license": "your own words, or the licence"
}
```

A point names the building it stands on. If it stands on no building, it names the nearest one within 25 m (`maxDistance`). The converter prints how many points matched, and lists the ones that matched nothing: move those onto their building, or raise `maxDistance`.

By default only named buildings 150 m tall or more become landmarks in the app. A lower building keeps its name in the data but shows no landmark label. If your city has none that tall, set `"landmarkMinHeight"` in the config (section H).

### 8. Roads and water

The converter does not take roads and water from meshes. Draw them as GeoJSON, in metres east and north of the origin, with `"frame": "local"`. A GIS or a vector drawing tool that writes GeoJSON can do this. Give each road `subtype` `road` and a `class`. Give each water feature a `subtype` (`river`, `lake`, `water`, `canal`) and a name if it is a river you want the River route to follow. Draw roads as separate pieces that share a point at each junction for the street graph (section D).

Without roads, the map has no street graph for endless flight or street names. Without water, it has no Scenic or River route.

If your game lays its city out on a tile grid, see [EXTRACTING.md](EXTRACTING.md), section H: it covers roads from tile grids, water from land cells, highways from placed road pieces (with bridge flags), and a river line for water that has none.

### 9. Convert, build, install

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/mycity/mycity.json --out /tmp/mycity/out
```

```bash
Tools/build_steps.sh /tmp/mycity/out/MyCity
```

```bash
rsync -a --exclude raw /tmp/mycity/out/MyCity/ "$HOME/Library/Application Support/Gullfire/Cities/MyCity/"
```

Start Gullfire. Your map should appear in the map list. If it does not, check the folder name and that `manifest.json` is inside it.

### What is lost

- **Roof shapes.** Each building, and each piece of it, is a flat-topped block. Pitched roofs, domes and spires become flat tops at their highest point.
- **Terrain.** The ground is flat. Hills are not modelled. Set `ground` to a height if the buildings stand on a slope and you want one level.
- **Names.** A mesh building carries no name of its own. Add them with `names` (step 7), or the map has no landmarks.
- **Overhangs.** The footprint is the union of every triangle seen from above, so anything that overhangs widens it.

## D. Roads for endless flight

Endless flight uses the street graph in `streets.json`. The graph needs three things, below: roads that share a point at every junction, buildings clear of the streets, and long, clear stretches. The build also still writes legacy street routes (`street-N.json`); the app does not fly them.

### 1. Roads must share a point at every junction

The street graph joins road pieces by their end points. Split roads at junctions and give the meeting pieces the same point. Lines that cross without a shared endpoint do not join. A GIS tool can split lines where they cross.

### 2. Buildings must stand clear of the centre line

The street graph checks clearance at 15 m altitude, with a 10 m vertical margin. A building taller than 5 m can block a stretch within 6 m of its centre line. The grid check can extend beyond that distance by up to one cell. Leave about 10 m clear on each side when the grid cells are 4 m wide. Crowded streets can leave few or no graph stretches.

### 3. The graph needs long, clear stretches

A graph stretch must be at least 300 m long and stay within 30 m of a straight line between its ends. Its checked points must lie more than 600 m inside the map's edge. The build prints the number of stretches written to `streets.json`, then the number that can start a loop. A stretch does not guarantee a loop.

### Scenic and River routes

- A map with no river or canal lines gets no Scenic or River route. The converter says so, and the build skips steps 3 and 4. Endless flight uses the street graph and does not need a river.
- A map with river lines but no `"river"` in the config falls back to a rule written for Chicago: a branch and a main stem meeting at a fork. If your river is not shaped like that, these routes will not build. The converter prints a note.
- To fix it, name the river in the config: `"river": "<name>"`. The name must equal the `names.primary` of the river's LineStrings in your water layer exactly. The converter joins those lines into one path and the routes follow it. The river needs a stretch more than 600 m inside the map's edge.
- If you do not want these routes, pass `--no-river-routes`.
- The River route's return leg is high on purpose: it flies back at 350 m, 600 m to one side of the river, and comes down only near the end. Nothing is wrong when the build log shows climbs on it. The log labels each climb `caused by a <n> m building`. When no building forced the climb, it prints `caused by a 0 m building`. That is wording only. Do not chase it.
- Narrow or curved streets can leave few stretches for the street graph. Include long, clear streets inside the box and check the graph and loop counts in steps 6 and 7. Section H has an example.
- The Scenic route passes the tallest landmarks (up to four) at 450 m, at a point 200 m north of each. If a taller building blocks that point (a building within 20 m of it needs more than 450 m: its height plus 30 m), the pass moves: the other sides of the landmark are tried at 200, 300 and 400 m, still at 450 m. Only if every one is blocked does the pass stay 200 m north and fly higher, at the clearance it needs rounded up to 10 m. Step 3 prints a line for each pass it moved or raised (`landmark <name>: … moved to …` or `… raised to … m`). A map whose passes are clear gets the same Scenic route as before. A map that sets `landmarkMinHeight` below 150 m flies its passes lower (section H).

## E. Troubleshooting

The converter prints `conversion stopped: <reason>` and exits 1. A bad config prints `bad city config: <file>: <reason>` and exits 2. These are the common reasons.

| What you see | What to do |
|---|---|
| `bad city config: ... unknown key(s): ...` | A key in the config is not one the format has. Check the spelling against the README. |
| `bad city config: ... "id" is 'x' but the file is named y.json` | The file name must be the id plus `.json`. |
| `bad city config: ... "origin" [...] is outside "bbox" [...]` | Put the origin inside the box. |
| `<id> is an Overture map; build it with Tools/build_city.sh or Tools/fetch_city.py` | The converter is for other sources. The six configs in `Tools/city-configs/` are Overture maps. |
| `no adapter 'x' (adapters found: ...)` | Check `source.adapter`. For a private adapter, check `GULLFIRE_PRIVATE_ADAPTERS`. |
| `<raw> holds an Overture download` or `... holds files the converter did not write. The converter will not write over it` | The folder has files that are not the converter's. Choose another `--out`, or another `name`. Delete the folder yourself if it is safe to. |
| `source: unknown key(s) ...`, `source.layers: unknown layer ...`, `source.layers.X: unknown key(s) ...` | A key is misspelt or in the wrong block. |
| `source.layers.building is required` | The GeoJSON adapter needs `building`, `segment` and `water`. |
| `source.layers.X.path: ... is not a file` | The path is wrong. It is relative to the config's folder. |
| `... coordinate x, y is outside lon/lat range. Projected data must be converted to WGS84 lon/lat first, or use "frame": "local" ...` | The data is projected. Reproject it (section B3), or if it is in metres about a point, set `"frame": "local"`. |
| `... declares a CRS other than WGS84 lon/lat` | Reproject the file to EPSG:4326. |
| `... : not JSON (...)` or `not a GeoJSON Feature` | The file is damaged, or is not GeoJSON. Check the extension matches the content. |
| `... height is 'abc', not a number` | A height value is text. Fix the data, or point the mapping at the right property. |
| `... the generated id ... Name the layer's id property in the config ("id")` | The input has ids that clash with the ones the converter makes. Set `id` on that layer. |
| `river 'X' not found in the water layer` | The `river` name matches no river or canal LineString by `names.primary`. Check spelling, and that the layer has `names.primary` mapped. |
| `river 'X' has no stretch more than 600 m inside the map's edge ...` | Enlarge the box, or leave `river` out. |
| `the shared steps failed on ... Check the water layer's geometry and every feature's "sources"` | A water polygon is invalid, or a `sources` entry is malformed. |
| `source.mesh: ...` (`up must be "y" or "z"`, `scale must be a number above 0`, `unknown key(s)`) | Fix the key named. |
| `source.mesh.path: ... is not a file` | The mesh path is wrong. |
| `<file> line N: a face needs at least three vertices` and other OBJ messages | The OBJ is malformed. Re-export it. |
| glTF: `requires the extension(s) ...` | The file is compressed or uses an extension the reader lacks. Re-export without it. |
| glTF: `... points outside the glTF file's folder`, `... is a URL or drive path`, `... is an absolute path` | Put the buffer files beside the `.gltf` or below it, and use relative paths. Or export a single `.glb`. |
| `GULLFIRE_PRIVATE_ADAPTERS names ..., which is not a folder` or `... inside the repository` | Point the variable at an existing folder outside the repository. |
| `... was written but did not pass validation (see above). Nothing was packed.` | Read the `ERROR` lines above it. Codes below. |
| `... only apply with --build` | `--no-river-routes` and `--out-of-core` go with `--build`. |
| `the build steps failed (exit N); raw/ is still valid in ...` | A build step failed. Read its output. `raw/` is fine; run `Tools/build_steps.sh` again after fixing. |
| `.../raw/source.json is missing, so there is nothing to build.` | Convert first. |

Validation errors:

| Code | What to do |
|---|---|
| `bad-json` | Fix the line the message names. |
| `missing-layer` | A layer file is missing. This is a bug in an adapter, or a folder you edited. |
| `no-geometry`, `wrong-type` | A feature has no shape, or the wrong kind: buildings need polygons, roads lines, place points points. |
| `crs` | A feature declares another coordinate system. Reproject. |
| `bad-coordinate` | A coordinate is not a finite number, or is outside longitude and latitude range. |
| `ring-open`, `ring-short` | A polygon is not closed, or has fewer than 3 distinct points. Fix or drop it in a GIS tool. |
| `outside-box` | A feature is wholly outside the `bbox` by more than about 10 m. Enlarge the box, clip the data, or check for swapped longitude and latitude. |
| `height-range` | A height is not a number, or is outside 0 to 1,000 m, or `min_height` is not below the top. Fix the mapping (feet?) or use `heightCap`. |
| `missing-id`, `bad-id`, `duplicate-id` | Buildings and roads need unique string ids. Set `id` on the layer. |
| `no-source` | A feature has no source. Add `dataset` (and `license`) to the layer, or `mesh.dataset`. |
| `unstated-licence` | A source has no licence. Add `license`, or list the dataset in `allowUnstated` on purpose. |
| `source-json`, `not-credited` | `raw/source.json` does not match the config or the data. Convert again. |

If the converter says `no errors` but the map looks wrong: check the report's `default` height count; check `mirror`, `up` and `scale` for meshes; and check `buildings` and `tooLow` counts.

## F. Licences and terms

Using other people's data is your decision and your responsibility.

- The converter writes the datasets and licences it finds into the map's `raw/source.json` and into the package's manifest. It does not check them, judge them or sign off on them. It is not legal advice.
- You choose what data to use. Read each source's own licence and terms: what credit it asks for, whether it allows copying, changing or sharing, and whether it allows what you plan to do.
- Put the credit the licence asks for in `attribution`.
- A game's files are covered by that game's terms. If you take geometry from them, whether you may, and whether you may share a map made from them, is for you to read and decide. We suggest private use. We aren't lawyers, and what you do with your own files is your business, not ours ([EXTRACTING.md](EXTRACTING.md) says more).
- A map you make is yours to handle under those terms. No map data ships with Gullfire or with this tool.

## G. A map from OpenStreetMap

This section walks through one city, Québec City, as the example. The same tools were also used for New Orleans (section H), so treat the numbers as what happened in those two cities, not as a promise. The same steps give outlines, roads, water and neighbourhood names. Heights come from section H.

### 1. Licence first

OpenStreetMap data is under the Open Database License (ODbL) and asks for the credit "© OpenStreetMap contributors". If you share a database made from it, that database must also be under the ODbL. Read https://www.openstreetmap.org/copyright. The tool does not decide for you. A map made from it can stay private.

### 2. Choose a box

Pick a box `[minLon, minLat, maxLon, maxLat]` that holds what you want to fly. The Québec box was `[-71.250, 46.775, -71.165, 46.852]`, about 6.5 by 8.6 km.

`fetch` refuses a box over 100 km² unless you add `--large`. The public Overpass server is shared, and meant for small queries. If you need more, use a smaller box, a planet extract of your own, or your own server (`--server`).

### 3. Fetch and convert

Both steps take the same folder and the same `--bbox W S E N` (west, south, east, north). They need only shapely.

```bash
uv run --with shapely python -I Tools/mapgen/osm_to_geojson.py fetch /tmp/quebec --bbox -71.250 46.775 -71.165 46.852
```

`fetch` writes four queries, `source/q_building.overpassql`, `q_road`, `q_water` and `q_area`, and downloads each answer to `source/<layer>.osm.json`. When the server is busy (HTTP 429, 502, 503 or 504) it waits 20 s, then doubles the wait, up to six tries. For Québec the download was about 20 MB, of which the buildings were 15.2 MB.

```bash
uv run --with shapely python -I Tools/mapgen/osm_to_geojson.py convert /tmp/quebec --bbox -71.250 46.775 -71.165 46.852
```

`convert` writes `data/buildings.geojson`, `roads.geojson`, `water.geojson` and `areas.geojson`, and prints counts for each. It drops features wholly outside the box. It keeps only a plain number of metres as a height, and takes `building:levels` as the floor count. Every feature gets an `osm_id` and a `sources` entry for OpenStreetMap.

At the end it prints the named river and canal lines, longest first:

```
named river and canal lines (for the config's "river"):
  river: <name>
```

Pick the river you want the Scenic and River routes to follow and put its name in `"river"`, spelt exactly as printed. If it prints `no named river or canal lines`, leave `"river"` out. For Québec it was `Fleuve Saint-Laurent`.

### 4. The config

Write the config in the same folder, `/tmp/quebec/quebec-osm.json`. Each feature already carries its OpenStreetMap credit in `sources`, so the layers need no mapping beyond the name and class. This is the Québec config, trimmed:

```json
{
  "format": "gullfire-city/1",
  "id": "quebec-osm",
  "name": "Québec (OpenStreetMap)",
  "bbox": [-71.25, 46.775, -71.165, 46.852],
  "origin": [-71.2075, 46.8135],
  "river": "Fleuve Saint-Laurent",
  "landmarkMinHeight": 55,
  "source": {
    "adapter": "geojson",
    "attribution": "© OpenStreetMap contributors. Building heights: lidar, © Gouvernement du Québec.",
    "layers": {
      "building": { "path": "data/buildings_measured.geojson", "id": "osm_id",
                    "properties": { "names.primary": "name" },
                    "dataset": "OpenStreetMap", "license": "ODbL-1.0" },
      "building_part": { "path": "data/building_parts.geojson", "id": "osm_id" },
      "segment": { "path": "data/roads.geojson", "id": "osm_id",
                   "properties": { "subtype": { "value": "road" }, "class": "class", "names.primary": "name" },
                   "dataset": "OpenStreetMap", "license": "ODbL-1.0" },
      "water": { "path": "data/water.geojson", "id": "osm_id",
                 "properties": { "subtype": "subtype", "names.primary": "name" },
                 "dataset": "OpenStreetMap", "license": "ODbL-1.0" },
      "division_area": { "path": "data/areas.geojson", "id": "osm_id",
                         "properties": { "subtype": "subtype", "names.primary": "name" },
                         "dataset": "OpenStreetMap", "license": "ODbL-1.0" }
    }
  }
}
```

Notes on it:

- `building` and `building_part` read the files from section H. If you skip H, point `building` at `data/buildings.geojson` and leave `building_part` out. Then most buildings have no height and are drawn 6 m tall. OpenStreetMap has few height tags. Floors (`building:levels`) are used where they exist, at 3.4 m each.
- The `attribution` names both datasets. Credit the height source too, if you use one.
- `landmarkMinHeight` is optional. Leave it out and only named buildings of 150 m or more become landmarks. See section H.
- `landMask` is optional: the path of a GeoJSON file of land polygons in longitude and latitude, relative to the config. Features with no `role`, or with `"role": "land"`, count as land; others are ignored. The converter keeps roads only on that land, cut at its edge, so the land beyond it (a far river bank, say) shows no roads and no street names. A road flagged as a bridge (`road_flags` with `is_bridge`) that touches the land keeps its span over the water and is cut where it reaches other land. Buildings, water and the flight box are not changed. Converter maps only.
- The `bbox` is the one you fetched with. `origin` is a point in the middle.

### 5. Convert, validate, build, look

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/quebec/quebec-osm.json --out /tmp/quebec/out
```

Read the report (section B, step 6). It should say `no errors`. If it shows `ERROR` lines instead, section E lists each one with its fix. Then build.

```bash
Tools/build_steps.sh "/tmp/quebec/out/Québec (OpenStreetMap)"
```

Draw a picture of the result. `--px` is metres per pixel.

```bash
uv run --with numpy --with shapely python -I Tools/mapgen/draw_map.py "/tmp/quebec/out/Québec (OpenStreetMap)" /tmp/quebec/top.png --px 4
```

Open the PNG. Right looks like blocks along streets, roads in the gaps, the river where you know it is, and tall buildings where you know they are. Wrong looks like a mirror image, roads through the blocks, or everything grey and low (no heights). The tool's `--help` lists the colours. Then copy the map in as in section B, step 8, leaving out `raw/`.

### 6. What to expect

- **Few heights.** In Québec only 49 of about 20,000 buildings had a height tag. Without section H, nearly everything is 6 m.
- **Heights that are estimates.** A US city may have many height tags that were imported estimates. In New Orleans 32% of buildings had one, and many carried `source:height=microsoft/BuildingFootprints`. Check them before you trust them (section H, "When two height sources disagree").
- **The street graph depends on the box.** It needs clear stretches at least 300 m long, with checked points more than 600 m inside the edge. Widen the box to include suitable streets, then check the graph and loop counts. See section H.
- **Duplicate outlines.** OpenStreetMap often draws a building twice, or draws a tower again inside its podium. Section H says what the height tool does about it.

## H. When your data is thin

Each item is a problem, then what worked for Québec or New Orleans. Every data source named here has its own licence. Read it yourself before you use the data.

### No heights

Footprints with no height are drawn 6 m tall. Look for a lidar height raster from a national or regional mapping agency: a canopy height model (CHM) or a normalised surface model (nDSM), which gives height above ground per cell. Or a surface model (DSM) and a ground model (DTM) on the same grid. `raster_heights.py` takes either.

```bash
uv run --with numpy --with shapely python -I Tools/mapgen/raster_heights.py /tmp/quebec/data/buildings.geojson --height "<raster path or URL>" --dataset "<raster dataset name>" --license CC-BY-4.0 --out-buildings /tmp/quebec/data/buildings_measured.geojson --out-parts /tmp/quebec/data/building_parts.geojson --bbox -71.250 46.775 -71.165 46.852 --cache /tmp/quebec/raster
```

The Québec lidar height rasters were CC BY 4.0, as the publisher's page said on 2026-12-01. Read the publisher's licence yourself.

For a surface and a ground model, replace `--height ...` with `--surface "<DSM>" --ground "<DTM>"`. The two must be on the same grid.

- The raster is a single-band GeoTIFF, a file or an `http(s)` URL. Over HTTP only the part under your buildings is read. For Québec the sheet is one GeoTIFF of about 1.2 GB; we fetched 536 MB, in about 11 minutes. `--cache <folder>` keeps what was read, so a second run reads nothing.
- The raster's grid must be a Transverse Mercator one (UTM, MTM, or another TM). The projection is read from the file's EPSG code when the tool knows it. Otherwise give `--proj` (`utm:18N`, `mtm:7`, `tm:<lon0>,<k0>,<fe>,<fn>`). A raster in another projection (Lambert, stereographic) must be reprojected with GDAL first. To see what a raster is before you read it: `uv run --with numpy python -I Tools/mapgen/geotiff.py "<path or URL>"`.
- A building's height is the 95th percentile of the cells inside its outline, shrunk 0.5 m. A building with too few cells, or lower than 2 m, keeps what it had.
- In surveys that do not separate buildings from trees, the canopy model includes roofs. It also includes trees: a tree overhanging a roof can raise a house's height.
- Add `--base-dataset` and `--base-license` if your outlines carry no `sources` of their own. The OpenStreetMap files from section G do.
- Credit the raster in the config's `attribution`.

What we saw in Québec: 20,040 buildings, 19,994 measured. The measured heights ran a median 3.9 m above the 49 OpenStreetMap height tags, which fits rooftop equipment. Against published heights: Édifice Price 83.2 m (82 m), Édifice Marie-Guyart 136.9 m (132 m), Château Frontenac 75.8 m (about 80 m). Check a few buildings you know before you trust yours.

### Heights in another dataset, with different outlines

No lidar raster, but another dataset has heights for the same buildings, drawn with different outlines. In the United States much public GIS data (federal agencies, states, cities) is published as an ArcGIS feature service. `arcgis_to_geojson.py` downloads one layer inside your box as GeoJSON. Its layer URL ends in `/FeatureServer/<n>` or `/MapServer/<n>`. It needs only `python3`. New Orleans used FEMA's USA Structures layer; its URL is in the tool's help.

```bash
python3 -I Tools/mapgen/arcgis_to_geojson.py https://services2.arcgis.com/FiaPA4ga0iQKduv3/ArcGIS/rest/services/USA_Structures_View/FeatureServer/0 /tmp/neworleans/source/usa_structures.geojson --bbox -90.110 29.920 -90.030 29.990 --where "HEIGHT > 0" --fields BUILD_ID,HEIGHT --dataset "USA Structures (ORNL, FEMA)" --license CC-BY-4.0
```

`--where` is an SQL filter the server applies; `--fields` keeps only the fields you name. The tool prints the layer's record limit, its copyright text, and the licence text of the ArcGIS item behind it. It asks for the matching ids and fetches them in batches, waiting 5 s and doubling on a busy server. More than 200,000 features is refused unless you add `--large`. New Orleans gave 44,692 features: 25.6 MB with six fields kept (`BUILD_ID,HEIGHT,OCC_CLS,SOURCE,IMAGE_DATE,VAL_METHOD`); two fields make a smaller file.

Then give your buildings those heights with `footprint_heights.py`. For each building it takes the reference footprint with the largest overlap, if that overlap covers at least `--min-overlap` (0.5) of the building's own area. So a large reference outline round a terrace gives its height to each house in it, and a small shed inside a big building does not lend it a height. `--scale` converts the reference's units (0.3048 for feet); USA Structures heights are already metres.

```bash
uv run --with shapely python -I Tools/mapgen/footprint_heights.py /tmp/neworleans/data/buildings.geojson /tmp/neworleans/source/usa_structures.geojson --field HEIGHT --dataset "USA Structures (ORNL, FEMA)" --license CC-BY-4.0 --mode compare
```

The modes are `compare` (the default; changes nothing and reports how the two agree), `fill` (heights only for buildings that have none) and `replace` (every matched building takes the reference height; the earlier one is kept as `osm_height`). `fill` and `replace` need `--out`. Credit the reference in the config's `attribution`: for USA Structures, "Oak Ridge National Laboratory (ORNL); Federal Emergency Management Agency (FEMA) Geospatial Response Office". The tool prints the agreement so you can choose with numbers in front of you.

### When two height sources disagree

Run `--mode compare` first. In New Orleans, on 17,871 buildings with both heights, FEMA minus OpenStreetMap had a median of -6.5 m (middle half -7.8 to -5.8 m), and only 4% were within 3 m. A steady gap like that means one source is biased, so check which. We checked three ways:

- **Floor counts.** 1,026 buildings had `building:levels`, mapped by hand. Both sources fitted them (OpenStreetMap 4.5 m a floor, FEMA 4.1 m).
- **Towers of known height.** OpenStreetMap matched published heights (Hancock Whitney Center 212 m, Place St. Charles 196 m, One Canal Place 134 m). FEMA was far too low (Place St. Charles 91.5 m, One Canal Place 57 m), as if it gave one height to a whole footprint.
- **Ordinary houses.** OpenStreetMap's median was 12 m, about twice FEMA's 5 m. 7,687 of its heights carry `source:height=microsoft/BuildingFootprints`, a machine estimate, and the untagged ones looked the same. Where people had mapped floors, FEMA's figure agreed.

So we chose `--mode replace --keep-named --unmatched clear`. FEMA's height goes to every matched building. `--keep-named` lets a named building that has a height keep it: named buildings are mostly mapped by hand from published figures. `--unmatched clear` removes the height of an unnamed building no reference footprint matches, so it is drawn from its floor count if someone mapped one, else at the 6 m default, rather than at an estimate we do not trust. It refuses to run if under a quarter of the buildings match, since that usually means the reference covers a different area. Result: 46,500 buildings matched, 46,203 took FEMA's height, 297 named ones kept theirs, 1,653 estimates cleared.

This was a judgement on one city, not a rule. Another city's sources may fail in other ways.

Neither source is right everywhere. The Superdome stayed wrong: 22 m in OpenStreetMap, about 83 m in life. The fix that helps everyone is to correct the height in OpenStreetMap itself.

### Read the publisher's licence, not the catalogue's

A data.gov catalogue record for USA Structures pointed to the US government-works page, which suggests public domain. The publisher's own ArcGIS item page said CC BY 4.0 on 2026-12-01, with the credit given above. Read the publisher's licence yourself. `arcgis_to_geojson.py` prints the item's licence text for this reason. Read the publisher's page, and write down what it says.

### Towers drawn as one outline

A tower on a podium is often one outline, so it comes out as one block. `raster_heights.py` finds towers by itself. For an outline of at least 300 m², when the top cells (99.5th percentile) are at least 12 m above the median, the cells above halfway between the two form the tower. If those are 1% to 80% of the outline, the building is written as a podium part (the whole outline, up to the median) and a tower part (from the podium's top up). Towers under 40 m² are ignored. In Québec 116 buildings were split into 259 parts.

### The same building drawn twice

`raster_heights.py` also drops an unnamed outline that lies at least 80% inside a larger one. A named outline is cut out of the larger unnamed one instead. In Québec, 17 duplicate outlines were dropped and 3 named ones cut out.

### A river along the edge

If the river runs along the edge of your box, the River route has no 600 m stretch inside it. Move the box so the river runs through it, and name it in `"river"`. For Québec, a 1.7 km stretch of the Saint-Charles became a 7.2 km stretch of the St. Lawrence.

### Few street graph stretches in a dense centre

Narrow or bending streets can leave few clear stretches for endless flight. The graph needs stretches at least 300 m long, within 30 m of a straight line between their ends, and more than 600 m inside the box. Widen the box to include suitable streets. Check the stretch count in step 6 and the loop count in step 7.

### No landmarks because nothing is 150 m

By default only a named building of at least 150 m is a landmark. Québec has none, and New Orleans has two. Set `"landmarkMinHeight"` in the config to a height in metres above 0 and at most 1000. To choose it, list your named buildings' heights (`raster_heights.py` prints the ten tallest) and pick a value just under the ones you want. For Québec, 55 gave 16 landmarks, from Édifice Marie-Guyart down to one of 55.2 m. For New Orleans, 100 gave 19 landmarks, from the Hancock Whitney Center to the American Bank Building. A map that sets the key below 150 m has its Scenic route fly each landmark pass at the landmark's height plus 120 m, at least 200 m and at most 450 m. Québec's passes ran at 210 to 260 m. Maps that leave the key out are unchanged.

### Area labels

`osm_to_geojson.py` takes administrative boundaries of `admin_level` 9 as larger areas (`macrohood`) and 10 as neighbourhoods. Cities number their levels differently. Check what your city uses on OpenStreetMap, and pass `--area-levels 8,10` (larger, then smaller; one number is allowed) to both `fetch` and `convert`. An area with less than a quarter of itself in the box is left out. Québec gave 14 labels.

Cities tag neighbourhoods differently. New Orleans gave 0 area labels with levels 9 and 10: OpenStreetMap has its city boundary (level 8) and only two neighbourhoods drawn as `place=neighbourhood` outlines, which the tool does not read. Check how your city maps its neighbourhoods on OpenStreetMap first: if they are `boundary=administrative` at some `admin_level`, pass that level with `--area-levels`.

If OpenStreetMap has none, look for the city's own neighbourhood layer. For New Orleans it is "Neighborhood Statistical Area" on the city's ArcGIS server, downloaded with `arcgis_to_geojson.py` and used directly as the `division_area` layer:

```json
"division_area": {
  "path": "source/nola_neighborhoods.geojson",
  "properties": { "subtype": { "value": "neighborhood" }, "names.primary": "GNOCDC_LAB" },
  "dataset": "Neighborhood Statistical Areas (City of New Orleans)"
}
```

The city states no licence for it, as the publisher's page said on 2026-12-01: its item page is a disclaimer ("as is", "general informational purposes"). With no licence, leave `license` out and list the dataset in `"allowUnstated"` in `source`, so the credits say so honestly. Whether you may use data with no stated licence is your decision; a private map is the safest use. Read the publisher's licence yourself. New Orleans got 31 area labels from 42 neighbourhoods (an area is labelled when its centre is inside the map).

### Bridges

The street graph keeps out from under bridges and raised roads when roads carry `road_flags` and `level_rules` (section B, step 5). `osm_to_geojson.py` writes them from `bridge`, `tunnel` and `layer`. For other GeoJSON, add the properties to the roads yourself.

### What did not work for us

- A lidar point-cloud server closed scripted connections: our download tools got an empty reply. We used the agency's derived height rasters instead, which are also much smaller.
- Wikidata building heights: of 83 OpenStreetMap buildings linked to Wikidata, 3 had a height. Too few to use.
- The city's own footprint data had no heights.
- New Orleans: a city portal listed a footprint dataset with story counts, but its data API answered "Not found". The city's own ArcGIS server had outlines only, with no stories, names, heights or stated licence.
- Overpass was busy (HTTP 502) for long stretches. The download tools back off and carry on. A one-off query of your own needs the same patience.
