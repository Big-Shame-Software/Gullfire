# Privacy

Gullfire 2.2.0. Last updated 2026-12-23.

Gullfire does not collect, send or share any information about you. It has no account, no analytics, no crash reports, no advertising and no third-party services. It asks macOS for no special permissions of its own.

## While the app runs

- **It never uses the network.** The app makes no connections of its own.
- **It reads** the maps you built, the flight plans you saved, any music folder, cathedral track or MIDI file you choose in Settings, and a glider model file if you install one. Settings ▸ Maps also reads how much memory this Mac has and how much disk space is free, to show which maps it can build. All of it is read on your Mac and none of it is sent anywhere.
- **It writes** its own settings, in the app's preferences: your colour scheme, resolution, mouse settings, key-list and music choices, and the paths of the music folder and files you picked. Since 2.0 it also keeps: Simple or Advanced; the start screen's settings (display, pilot, HUD level and key list); whether the boundary globe is shown; the five label switches for each map, under the map's folder name; and the folder path of the map you flew last, so the start screen can open on it. Since 2.1 it also keeps the start spot you choose for each map: its position and heading, under the map's folder name.
- **It writes the flight plans you save**, and only those, as small route files in `~/Library/Application Support/Gullfire/Plans/<map folder>/`, one folder for each map, named after the map's own folder. Nothing is written there unless you save a plan, and none of it leaves your Mac. If you ask it to delete a saved plan (⌘⌫ in the route picker, then Return), it moves that plan's file to the Trash.
- **It writes the landmarks you add**, and only those (since 2.2), as one small file for each map in `~/Library/Application Support/Gullfire/Landmarks/`, named after the map's file name. Each file holds your names and their positions. Nothing is written there unless you add a landmark, and none of it leaves your Mac. Coordinates and map links you type or paste are read on your Mac; nothing is looked up.
- **It reads a game controller** if one is connected, and sets a DualSense's light bar to the palette colour. It keeps nothing from the controller.
- **It can add names to a map.** When you open a map that has no names yet and still has the `raw` folder its build kept, the app builds the names from that folder. It writes two files into the map's own folder: `map.bin` and `labels.json`. While it works, it writes them under temporary names ending in `.partial` and removes those when it finishes. If you quit in the middle, it removes them the next time you open that map. It downloads nothing to do this.
- **It prints diagnostic lines to the console**: start-up steps, frame timing, and the names of music files it skipped. It does not save them to a file or send them anywhere.
- **Settings has a link** to a web page (IMSLP, for a Debussy score). It opens in your web browser. That connection is your browser's, not Gullfire's.

## When you build a map

`Tools/build_chicago.sh` and `Tools/build_city.sh` are scripts you run yourself, once per map. They use the network to download open map data (Overture Maps and OpenStreetMap), and uv uses it to fetch the Python packages the scripts need. The map servers and package servers see your network address, as any download does. The requests ask for the map's area, and nothing about you. Each script writes the map into a folder on your Mac, by default `~/Library/Application Support/Gullfire/Cities/<map>`.

The NYC 1976 recipe (`Tools/build_city.sh nyc1976`) contacts more servers: `data.cityofnewyork.us` (NYC Open Data), `services6.arcgis.com` (the City's historical footprints, served through ArcGIS), `stac.overturemaps.org` (Overture's release catalogue) and the public Amazon S3 bucket `overturemaps-us-west-2` (Overture's data). uv's package index is used too, if Python packages are missing. The requests ask for the map's area: a box around lower and midtown Manhattan and, for the City's layers, the range of Manhattan building ids. They say nothing about you, and the servers see your network address. This happens only when you build that map. A build with `--from` uses no network.

The map converter (`Tools/convert_city.py`) fetches nothing. Four helper tools in `Tools/mapgen/` can fetch data, only when you run them, and only from the server or address you give them (or, for `osm_to_geojson.py fetch`, the public Overpass server unless you name another): `osm_to_geojson.py`, `arcgis_to_geojson.py`, `raster_heights.py` and `geotiff.py`. The server sees your network address, as with any download. The guides in `Tools/mapgen/` describe each one.

`Tools/build_city.sh <map> --labels` adds names to a map you already built. If two of the Overture layers it needs are missing, it asks before downloading them.

## What this means

There is nothing of yours for Gullfire to keep, sell or lose. To remove everything it leaves on your Mac, delete the app, the map folders above, the Plans and Landmarks folders above, and its preferences (`defaults delete` for the app's bundle identifier, `io.github.big-shame-software.Gullfire`).

If this changes, the change is listed in [CHANGELOG.md](CHANGELOG.md) before it ships.

Questions: open an issue at <https://github.com/Big-Shame-Software/Gullfire/issues>.
