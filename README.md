<p align="center"><img src=".github/big-shame-logo.png" alt="Big Shame Software" width="360"></p>

# Gullfire: Wireframe Flights Over Real Cities

<p><img src=".github/brand/icon-512.png" alt="" width="96" align="right"></p>

*Filed under: Aviation and Navigation*

Gullfire is a native macOS app that flies a simulated aircraft over a real city, drawn as green hidden-line wireframes on black.

In 1981 a movie imagined what a navigation computer would show a pilot coming in over a city at night: green lines on black, every building a box. We liked it enough to build it with real map data. Gullfire 1.4.1 is source only: there is no download, so you build it yourself. It needs macOS 27 on Apple silicon, Xcode 27, XcodeGen and uv. It does not do anything useful. I'm serious. It flies over Chicago and, if you build the bigger maps, much of Cook County, very carefully.

<p align="center"><img src=".github/screenshots/c8-flight-scenic.png" alt="Gullfire flying the Scenic route over the Chicago map: tall towers drawn as green lines on black, with landmark names such as Willis Tower in boxes above them, the key list at the bottom left, the route list at the bottom and the flight readout in a strip along the bottom edge." width="720"></p>

## What it does

- Flies over a real city built from open map data, as green hidden-line wireframes on black.
- You fly it yourself, or the autopilot takes it round a cruise route: Scenic, or River, which follows the river's centreline.
- Six street routes, which fly low along the city's streets.
- Three colour schemes, a HUD and a performance overlay.
- A corner map (Tab): the roads, the water, your route and the aircraft, from above. It can show where suburbs meet.
- A line on the HUD that says where you are: the street, a landmark if one is close, and the suburb or town if it is not Chicago.
- Names in the 3D view (L): landmarks, then streets, then neighbourhoods.
- Music: a piece by Erik Satie, your own music folder, a cathedral track, or a MIDI file you choose.
- Never uses the network while it runs.

<p align="center"><img src=".github/screenshots/c8-flight-river.png" alt="Gullfire on the River route, flying along the river between rows of wireframe buildings, with landmark names in boxes and street names such as E Wacker Dr in smaller type on the ground." width="720"></p>

## What it doesn't do yet

- The only maps are four of Chicago and its surroundings. You build each one yourself (see Getting a city and Bigger maps).
- The glider is not included. Add your own model file to show it (see Adding a glider).
- The game controller is supported, but it has not been tested on real hardware.
- The River route can drop to about 33 frames a second for a few seconds during a long full-screen flight. The cause is not known yet.
- In full-screen 5K runs, memory use moves between about 630 MB and 930 MB. The cause is not known yet.
- Something outside the app can briefly hide its window during a run. We have seen it, and have not found the cause.
- VoiceOver reads Settings and the route announced when you press C. It does not yet read the route hint at launch or the key list. We did not rework VoiceOver in 1.4. The HUD is still one combined VoiceOver element, now with the where-you-are line in it. The corner map and the names in the 3D view are not read.
- With the corner map on, each start can hitch for 300 to 700 ms in the first two seconds. 1.3 does the same. The cause is not known yet.
- At the start of endless flight the autopilot can stall for a moment. 1.4 changed how it reads roof heights there, and the stall did not come back in our later runs. That does not prove it is gone.
- Suburb borders on the corner map are approximate. A border can stop up to about 20 m short at each end. Where three places meet, up to 40 m of a border can be missing. A place deep inside the near map's window has no border in it, so it gets no name there. A name the aircraft flies over stays hidden until the near map recentres.
- Neighbourhood names come from Overture and have gaps. Gage Park, Humboldt Park, Logan Square and New City are not in the data, so they have no name until a later Overture release has them. On Cook County the neighbourhood names are Chicago's, so the suburbs get none.
- A map built with 1.3 has no names. `Tools/build_city.sh <id> --labels` adds all of them (see The map and names). The app adds street and landmark names by itself only where a `raw` folder sits beside the installed map, and a normal install leaves `raw` out.
- In our test of 1,176 start positions around the Loop, flown for two minutes each, one entry circled a block and brushed a roof after about 75 seconds (62 did in 1.2.0). Seven entries took longer than two minutes to join; all joined within 2 minutes 32 seconds. Entering from too high can still make the aircraft circle before it joins.
- Downtown, where the towers rule out most joins, few or no streets can be picked, so pick mode can show nothing there.
- Picking a street, and endless flight with it, is an alpha feature. It works, and it will change. Expect streets that cannot be picked, and the odd rough join.
- The ride is not smooth everywhere yet. We smoothed street runs and endless flight in 1.2.0. They still have small vertical bumps at the tops of climbs and dips. The River route still has a few small bumps. They are smaller, and we have not found what causes them. Flying by hand is unchanged.
- Nothing here has a date.

## Use

1. Build the app. See Build below. You should see the build finish with no errors.
2. Build Chicago's map with `Tools/build_chicago.sh`. See Getting a city below. You should see eight numbered steps print in turn, with each one's time.
3. Open the app: `open DerivedData/Build/Products/Release/Gullfire.app`. You should see the flight over Chicago, starting on the Scenic route, with the key list at the bottom left.

Start the app and it flies the Scenic route on autopilot. The list of routes appears at the bottom of the window at launch, centred above the bottom strip, with the line PRESS C FOR THE NEXT ROUTE. It moves up if the key list or the corner map is in its way. Press C to change the route.

| Key | Action |
|---|---|
| W / S | Pitch down / up |
| A / D | Bank left / right |
| Q / E | Rudder left / right |
| Shift / Control | Throttle up / down |
| Space | Cruise or manual (manual to cruise blends over 3 seconds) |
| R | Level off |
| T / V | Height up / down |
| J | Mouse flight on or off (taking the mouse leaves endless flight) |
| ⌘O | Choose Map…: back to the map picker (also Flight ▸ Choose Map…). Works in full screen. Listed only with two or more maps installed |
| I | Pick a street to fly, then carry on as endless flight (alpha). I or Esc cancels |
| U | Endless flight on or off (turning it on gives the mouse back) |
| C | Next route, and show the list of routes at the bottom of the window |
| B | Cycle the colour scheme (Default, Brand, Lime) |
| P | Show or hide the performance overlay |
| H | Cycle the readout: off (at launch), then the flight information, then the flight information with the performance lines |
| K | Show or hide the key list (shown bottom left at the start). In a short window the list scrolls |
| Tab | Corner map: off, whole map, whole map with suburb borders, the 5 km around the aircraft, off. Does nothing with ⌘, ⌃ or ⌥ |
| L | Names in the 3D view: off, landmarks, landmarks and streets, landmarks, streets and areas, off. Does nothing with ⌘, ⌃ or ⌥ |
| G | Show or hide the glider (listed only when a model file is installed; see Adding a glider) |
| F | Full screen |
| N | Next music track (not in cathedral mode) |
| M | Music on or off |
| , (comma) | Play or pause the music |

Most keys also have a menu item in the Flight, Music and View menus. Tab and L do not: they are keys only. Music plays from a folder you choose in Settings (Gullfire > Settings), in a random order with a crossfade (5 seconds unless you change it), and starts when you press M: the app is silent at launch. It pauses while the window is hidden; a Settings switch turns that off. Settings also has a cathedral button (a building icon, no text). It looks for a track of about 3 minutes 33 seconds in your music folder and your Music library, and offers the one it finds with a fade slider. Playing it loops that one track with the fade, which starts at the longest the track allows. "Back to My Music Folder" returns to the shuffle. A connected game controller uses the left stick, triggers and shoulder buttons.

With no music folder or file set, M plays the demo piece, Erik Satie's *Gymnopédie No. 1*, endlessly. Settings also offers the piece endless or as a loop, or a MIDI file you choose. The sound is our own synthesized pad and reverb, with no samples and no recordings.

### Flight height and mouse flight

In cruise, T and V raise and lower the autopilot's flight height in 10 m steps, from 60 m below to 120 m above the route's own height. The HUD shows it as HEIGHT +30 M, or HEIGHT 0 M at the route's own height. Lowering is limited by what the aircraft can recover before the roofs and towers ahead. A street run never goes below its own height. Over open ground the full setting is allowed. The height resets to 0 when you change route with C.

When you fly by hand, T and V set a target altitude 10 m above or below the aircraft, or above or below the last target. The aircraft climbs or descends to it. Touching the pitch keys or the mouse drops the target. The HUD shows it as HEIGHT TARGET nnnn FT.

J turns mouse flight on and off. Moving the mouse right banks right, and moving it forward, away from you, puts the nose down. The scroll wheel changes throttle. The stick eases back to centre slowly when the mouse stops. Turning mouse flight on switches to manual flight by itself, so Space is not needed first. The pointer is hidden and held while it is on. Esc always gives it back, and so does switching to another window or app. The HUD says MOUSE ON / ESC TO RELEASE, or a small notice does when the HUD is off. Settings (View tab) has Mouse flight sensitivity and Invert pitch.

### Endless flight and picking a street

Picking a street is an alpha feature. It works, but expect gaps and rough edges: streets that cannot be picked, a join that is not tidy, and a ride that is not as smooth as we want (see What it doesn't do yet).

U starts endless flight. The aircraft flies loops made from the city's streets, one after another, with no input. It starts from cruise. If you are flying by hand, it switches to cruise first, then climbs over the roofs to join. The next loop is built in the background. The swap comes about a lap after you start it, when the aircraft reaches the end of the stretch it is on. The HUD shows `ENDLESS LOOP n / <street>` and `NEXT LOOP IN m:ss`. Press U again, or C, to stop. Space still switches between manual flight and cruise, and keeps endless flight on. In cruise the height keys do not change the climb-out that follows Space. Entering endless flight or a picked street is always a climb over the roofs first, then a join. For the first minute after it, the aircraft flies up to 60 m higher than the route and settles down. Since 1.2.1 the climb goes above every roof within reach of a turn before the join. In our test that was about 55 m higher than in 1.2.0, and it takes a little longer.

Without a street graph in the city package, U says so and does nothing else. See Street graph below.

I lets you pick a street. The pointer is free. Move it over the flight view and the HUD names the street under it. Click to fly that street, then carry on as endless flight. Only streets that can start a loop are offered. The build marks them, and about half of Chicago's streets qualify, so none is offered where the towers rule out the joins. While pick mode is on, those streets are drawn as yellow lines over the city: thin for each one within about 4 km, thick for the one under the pointer, thickest for the one you picked. A click snaps to the nearest of them within 1.5 km. A click with none that near finds no street, and so does a click on the sky or the lake. If a street still cannot start a loop, the nearest one that can is flown and the HUD says which. Buildings in front hide them. The mode stays on after a click, so you can pick another street. I or Esc leaves it, and the lines go. Pick mode and mouse flight never run together.

### The map and names

**The corner map.** Tab steps the map in the bottom-right corner. It shows the roads, the water (dotted), the route you are flying (dashed) and the aircraft (a chevron in a ring), from above, north up. The steps are:

1. Off.
2. The whole map.
3. The whole map with suburb borders.
4. The 5 km around the aircraft. It recentres when the aircraft has gone more than 625 m from its centre.
5. Off again.

Borders are dotted lines on a black casing, so they stand out from the water by their dots and not by colour. They are on the third and fourth steps only, because on Cook County the whole map with every border was too busy. On the near map, the places either side of a border are named. A map with no borders (`chicago` and `chicagowide` have only Chicago) looks the same on the two whole-map steps. The map is not clickable: flying to a point you click on it is not in 1.4.

**The HUD.** The app draws the HUD itself now. With H on, the mode and the where-you-are line are at the top left. Altitude, height, speed, heading and position are in one strip along the bottom. The key list is at the bottom left, and the corner map at the bottom right above the strip. With H off, neither the top-left block nor the strip is shown; notices and the endless line still are.

**The where-you-are line.** It reads `NEAR <STREET>`, then ` / <LANDMARK>` when a landmark is within 400 m, then ` / IN <PLACE>` when the aircraft is in a suburb or town. The map's home city, Chicago on the Chicago maps, is left out. A street counts within 150 m. With no street in range, the line reads `IN <PLACE>`, and with nothing in range there is no line. For example: `NEAR DOBSON ST / IN EVANSTON`.

**Names in the 3D view.** L steps Off, landmarks, landmarks and streets, then landmarks, streets and areas (neighbourhood names), then Off. A notice says which. The three kinds look different by box, plate, spacing and size, and by brightness, never by colour: landmarks sit in a box on a stem, streets on a black plate in smaller type, and areas in wide-spaced, larger type with no plate. A name is hidden whole when a building is in front of it, and it fades in and out over a quarter of a second. Names on the exclusion list in `Resources/Recipes/recipes.json` are never drawn, and never shown in the where-you-are line.

**Where the names come from.** Two optional files sit in each map's folder: `map.bin` (the roads, by class, for the corner map) and `labels.json` (the names, the places and the borders). The build writes them as its last numbered step. A map without them still flies. Without `labels.json`, pressing L to streets says "LABELS: NO STREET NAMES IN THIS MAP" once.

- **Maps built with 1.3.** When such a map opens, still has its `raw` folder and lacks the two files, the app builds them in the background, with no download. The HUD shows ADDING NAMES and a percentage, then NAMES ADDED. That is street and landmark names only: the places, borders and neighbourhood names need two more Overture layers (`division_area`, and `division` for the place points) that 1.3 did not download. Without them the where-you-are line never says `IN <PLACE>`, and the near map has no borders and no names.
- **Without `raw`.** The install leaves `raw` out, so a normal install has none. Settings ▸ Maps then shows `No street names: run Tools/build_city.sh <id> --labels`.
- **The command.** From the project folder, with the id from the table in Bigger maps:

```bash
Tools/build_city.sh chicagocity --labels
```

It works on a map you built before, in `Cities/<folder>` in the project folder, and needs that folder's `raw`. With no `raw` there, it stops and tells you to build the map first, and downloads nothing. If either division layer is missing, it says how big the download is (about 28 MB for the Cook County box, less for the smaller maps) and asks before it downloads. `--yes` skips the question. It then writes `map.bin` and `labels.json` and copies just those two into the installed folder. It does not rebuild or reinstall the map. `chicago` and `chicagowide` get no suburb names or borders even so: their box holds only Chicago.

The app never downloads or builds anything for this except the background build above, which reads only files already on disk.

### About and the credit line

**Gullfire > About Gullfire** opens the About window. It shows the version and the build number, and the map credit once a city is loaded. It follows the light or dark appearance of your Mac.

<p align="center"><img src=".github/screenshots/c6-about-light.png" alt="The About window in light appearance: the publisher mark, the Gullfire icon, Version 1.4.1 (8), the tagline, the shelf line, the OpenStreetMap and Overture credit, the N©! line and the public-domain line." width="300"> <img src=".github/screenshots/c6-about-dark.png" alt="The About window in dark appearance, with the same lines." width="300"></p>

### Getting a city

Run this one command from the project folder:

```bash
Tools/build_chicago.sh
```

It needs the network once, to download the map data, plus uv and Xcode 27. Later runs keep the download. It runs eight numbered steps and prints each one with its time. It fetches the Overture and OpenStreetMap data, including the `division_area` and `division` layers that the place and neighbourhood names need, and packs the city package. It writes the Scenic and River routes, then the street routes for seeds 1 to 6, then the street graph. Next it marks which of those streets can start a loop, then writes the names (`map.bin` and `labels.json`). Last it installs the package where Gullfire looks for it.

The next paragraph gives timings and sizes from before the names step and the two division layers were added. They are 1.3 figures. The names step took about 1 second on Chicago and 11 seconds on Cook County in our test; we have not re-measured the whole build.

On one Mac (Apple silicon, macOS 27, Overture release 2026-10-21.0), the first run from an empty `Cities` folder took about 50 seconds. The fetch step, which includes the download, took 17 seconds of that; packing took 14 seconds; the street routes took 17 seconds. Later runs, with the data already downloaded, took about 20 seconds. The package is about 41 MB. The `raw` folder beside it holds the downloaded input, 56 MB. The app does not need it, and the install leaves it out, but the street-route tool reads it, so keep it in `Cities/Chicago` if you want more routes.

**Install.** The last step copies the package to `~/Library/Application Support/Gullfire/Cities/Chicago`, which is where Gullfire looks when you open it from the Dock or Finder. It prints the folder it wrote to. The install is safe to repeat: it replaces only a folder that an earlier run of the script created. It never writes through a symbolic link. If the folder already exists and the script did not create it, the script stops and changes nothing. Options:

- `--dest DIR` (or the `GULLFIRE_INSTALL_DIR` variable) installs into another folder instead.
- `--no-install` builds only, and leaves the package in `Cities/Chicago`.
- `--force` replaces an existing folder that the script did not create. The old folder is moved aside, named `...before-build-<time>`, and not deleted. It never replaces a symbolic link.

Gullfire also finds a package in the folder named by `GULLFIRE_CITY`, or in `Cities/Chicago` inside the project folder when you run it from there.

**If you built Chicago with 1.2.0.** You do not need to run the whole script again. Only the Scenic and River routes changed. From the project folder:

```bash
python3 Tools/make_routes.py Cities/Chicago
swift run -c release gullfire-pack routes Cities/Chicago
cp Cities/Chicago/routes/scenic.json Cities/Chicago/routes/river.json "$HOME/Library/Application Support/Gullfire/Cities/Chicago/routes/"
```

The first two lines rewrite the two route files in your build folder, and the last copies them to where Gullfire looks. The other routes and the map are not touched.

<p align="center"><img src=".github/screenshots/c6-empty-light.png" alt="The empty state in light appearance: the app icon, the message 'No city package found', and the command Tools/build_chicago.sh." width="420"> <img src=".github/screenshots/c6-empty-dark.png" alt="The empty state in dark appearance, with the same message and command." width="420"></p>

### Bigger maps

Chicago is the small one. Three bigger maps are built the same way, by one command each, and Gullfire lists whatever you have built in a picker that opens at launch (and from Flight ▸ Choose Map…, or ⌘O). No map ships with the app. Each is a recipe you run once. Use the id in the first column:

```bash
Tools/build_city.sh chicagowide
```

| Id | Map | Area | Download | Disk | Memory to build | Build time (estimate) |
|---|---|---|---|---|---|---|
| `chicago` | Loop, River North & Streeterville | 45 km² | 130 MB | 0.3 GB | 8 GB | about 3 minutes (50 seconds measured) |
| `chicagowide` | Downtown & Surrounding Neighborhoods | 85 km² | 125 MB | 0.5 GB | 8 GB | about 5 minutes (1 minute 22 seconds measured, download included) |
| `chicagocity` | Citywide & Inner Suburbs | 1,499 km² | 1.4 GB | 4.4 GB | 16 GB | about 15 minutes (6 minutes 36 seconds measured, data already downloaded) |
| `cookcounty` | Cook County & Surrounding Area | 4,777 km² | 2.6 GB | 9.5 GB | 16 GB | about 40 minutes (22 minutes 47 seconds measured, data already downloaded) |

<p align="center"><img src=".github/screenshots/c7-picker-light.png" alt="The map picker in light appearance, listing four maps with their areas and sizes on disk, and a diagram showing Chicago inside the larger maps." width="420"> <img src=".github/screenshots/c7-picker-dark.png" alt="The map picker in dark appearance, with the same four maps and the same diagram." width="420"></p>

The memory and disk columns are estimates with a margin. The times were measured on one Mac, so a Mac with fewer cores will take longer, and the downloads depend on your connection.  The longest step on the big maps is marking which streets can start a loop, which uses every core, so it takes longer on a Mac with fewer. The build downloads Overture release 2026-10-21.0, the one these maps were tested on. Overture keeps only its last few releases, so it will drop that one in time. Then the script stops before downloading and says so; `--overture-release latest` builds from the newest release, which we have not tested. The Cook County box is its bounding rectangle, so it takes in parts of the neighbouring counties. Citywide includes inner suburbs such as Oak Park and Cicero; Evanston is just outside it.

<p align="center"><img src=".github/screenshots/c8-flight-cook.png" alt="Gullfire over Evanston on the Cook County map, with street names on the ground and the line NEAR HARVARD TER / IN EVANSTON at the top left. The corner map at the bottom right shows the 5 km around the aircraft, with the dotted Howard Street border between EVANSTON and CHICAGO and the names SKOKIE and LINCOLNWOOD." width="720"></p>

**Names for these maps.** The build now also downloads two small Overture layers, `division_area` and `division`, and writes `map.bin` and `labels.json` (see The map and names). Together they add about 28 MB to the download on Cook County, less on the smaller maps; the table's Download column is the 1.3 figure and does not include them. For a map you built with 1.3, run `Tools/build_city.sh <id> --labels`: it downloads only the missing layers, after asking, and does not rebuild the map.

**Only one Mac has built these.** Every figure above comes from one 48 GB, 14-core Mac. Before it downloads anything, the script checks this Mac's memory and free disk against the map's needs and stops, with nothing downloaded, if either is short; `--force` overrides it. Settings ▸ Maps lists what you have built and the sizes this Mac can build, with the command to copy. The app never downloads anything, and builds nothing but the names (see The map and names).

**Flying them.** The three biggest maps draw only what is within 5 km of the aircraft, with a fade at the edge, so a skyline more than 5 km away is not drawn. On that same Mac the windowed footprint peaked at 525 MB on Cook County and 754 MB on Citywide over an hour of endless flight (about 90 km flown); Citywide took about 58 frames a second in a short attended run. Slower Macs have not been tried. Those are 1.3 figures. 1.4 draws lines in a way that lowers the graphics driver's memory: in the same one-hour flight over Citywide, run offscreen, the peak went from 922 MB to 758 MB. We have not repeated the windowed hour.

### Street routes

The script writes six street routes, `street-1` to `street-6`: low flights along the city's straight streets, each a loop, the same every time for its seed. Each route climbs over the roofs between streets and flies each street at 15 m, and the tool checks every route before it writes it, so a route that fails the check is not written. To make more, run the route maker with other seeds (`--help` lists the settings):

```bash
uv run --with numpy --with shapely Tools/make_street_routes.py Cities/Chicago --seeds 7 8
```

<p align="center"><img src=".github/screenshots/c8-flight-street1.png" alt="Gullfire flying low along a street on the street-1 route, with landmark and street names, the line NEAR E CHICAGO AVE at the top left, and the corner map at the bottom right showing the dashed route and the aircraft." width="720"></p>

### Street graph

A city package can carry an optional file, `streets.json`. It lists the open straight street stretches already checked clear at 15 m, with their names and class. Endless flight and picking a street need it. `Tools/build_chicago.sh` writes it with the other package files. A package without it flies exactly as before. The app never reads the raw map files.

`Tools/make_street_graph.py` writes the file. Run it on the city folder, the one that holds the package and its `raw` folder:

```bash
uv run --offline --with numpy --with shapely python -I Tools/make_street_graph.py <city folder>
```

The script reads the `raw` folder, so keep it in place, as the street routes do.

### Adding a glider

G shows or hides a wireframe aircraft that you fly behind, from a close chase view. Gullfire does not include one of its own. Without a model file, G does not appear in the key list, and the View menu has no glider item. To add an aircraft, put a model file where Gullfire looks for it.

**Where the file goes.** `~/Library/Application Support/Gullfire/Models/gullfire.json`. To use another file, set `GULLFIRE_MODEL` to its path before you start Gullfire.

**The format.** The file is JSON, with five fields:

| Field | Meaning |
|---|---|
| `name` | Text, written to the run log when the model loads. |
| `spanM` | Wingspan, in metres. |
| `lengthM` | Length, in metres. |
| `triangles` | Nine numbers per triangle: the x, y and z of each of its three corners. Triangles are not drawn. They only hide the lines behind them. |
| `lines` | Six numbers per line: the x, y and z of each end. These are the lines you see. |

The axes are: x forward, y up, z to the right. The origin is the wing root. All distances are in metres.

**Size.** The street routes leave about 6 m either side of each street's centre line, about 12 m in all. An aircraft with a wider span still flies, but its wingtips can pass through the buildings on the street routes. The example's 10 m fits.

**Try the example.** The repository has `Examples/example-glider.json`, a generic sailplane made for this purpose. To try it, copy it to the place above, then start Gullfire and press G:

```bash
mkdir -p ~/Library/Application\ Support/Gullfire/Models
cp -n Examples/example-glider.json ~/Library/Application\ Support/Gullfire/Models/gullfire.json
```

`cp -n` will not replace a model that is already there.

To remove it, delete the file. G leaves the key list the next time Gullfire starts.

**If the file is wrong.** A file that is missing, cannot be read, or is not a valid model is ignored. Gullfire starts as normal with no aircraft, and G is not shown. Gullfire does not change or write the file.

## Requirements

- macOS 27 or later, on Apple silicon
- Xcode 27
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)
- [uv](https://docs.astral.sh/uv/), to fetch the map data

## Build

```bash
xcodegen generate
xcodebuild -project Gullfire.xcodeproj -scheme Gullfire -configuration Release -derivedDataPath DerivedData build
```

The app is then at `DerivedData/Build/Products/Release/Gullfire.app`. Open it with Finder, or run `open DerivedData/Build/Products/Release/Gullfire.app` from the project folder.

No prebuilt binaries are published.

## Versioning

Gullfire uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

The public interface, which the version numbers promise to keep, is:

- the city package format (`manifest.json` with `"formatVersion": 1`, and the binary files beside it);
- the route file format (`routes/*.json`);
- the arguments of `Tools/fetch_city.py`, `gullfire-pack` and `gullfire-render`;
- the minimum system, macOS 27 on Apple silicon;
- the documented behaviour that the app never uses the network.

## Privacy

Gullfire collects and sends nothing. See [PRIVACY.md](PRIVACY.md).

## How to help

If you have a game controller, telling us whether it works would help more than anything else. Please open an issue with the controller's name and what happened. We don't take pull requests, so an issue is the way in. We'd rather know.

If a flight does something odd, an issue with the city, the route and what you saw is the most useful report.

## Credits and thanks

- Map data comes from OpenStreetMap and Overture Maps: © OpenStreetMap contributors, Overture Maps Foundation. The data is under the Open Database Licence (ODbL) 1.0, through OpenStreetMap, Microsoft ML Buildings and TomTom as Overture supplies them. Building heights include USGS Lidar data; the [USGS 3D Elevation Program page](https://www.usgs.gov/3d-elevation-program) says its products are free of charge and without use restrictions, and does not call the data public domain. A map you build is a copy of that data, so anyone who shares it must keep this credit and the ODbL terms. The map data is not in this repository, and this repository does not license it. The build writes the credit line into the city package, and the About window shows it.
- Inspired by the wireframe navigation-computer sequence in *Escape from New York* (1981).
- This app was written mostly with Claude, with some consulting from ChatGPT and occasional help from Gemini or an on-device Qwen model. No Grok was used.
- Erik Satie's *Gymnopédie No. 1* is a MIDI file from the [Mutopia Project](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=37). The Mutopia page says "Copyright: Public Domain" and "CC: No rights reserved".

## Licence

N©! Big Shame Software 2026. Public domain, via [the Unlicense](LICENSE).

a Big Shame Software app
