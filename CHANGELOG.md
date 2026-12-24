# Changelog

All notable changes to Gullfire are documented here. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and Gullfire uses [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [2.2.0] - 2026-12-24

Gullfire 2.2.0 adds your own landmarks, shaped towers on NYC 1976 and DualSense controller support. 2.1.0 was never published, and its changes are listed under it.

### Added

- Own landmarks. L on the start screen opens a LANDMARKS list for the selected map, in Simple and in Advanced. While it is open every key goes to it. L does nothing during the start spot's heading step.
- Adding a landmark by click: click the map, type a name (it starts as "Landmark N", the lowest number not in use on that map), press Return. A second click before Return moves the point. A click off the map is refused.
- Adding a landmark by text: A opens a WHERE line for typed or pasted (⌘V) coordinates or a map link, with a preview line before Return, for example `40.75270, -73.97720 · Map centre`, or the reason it was refused.
- R renames the selected landmark. ⌫ asks DELETE "NAME"?, and Return deletes. ↑ and ↓ choose, Esc goes back one step, and L or Esc closes the list.
- What the reader accepts: decimal degrees, degrees and minutes, and degrees, minutes and seconds, with signs or N, S, E and W. A bare pair is latitude first, and is swapped when the first number cannot be a latitude or when the swapped reading is the one on the map. Links: Apple Maps, Google Maps, OpenStreetMap, Bing and `geo:`. An explicit pin wins over a view centre. A short link, or a link with only a search, an address or a name, is refused as needing a lookup, and nothing is fetched. Google directions links are refused.
- On a map with no real position, such as one converted from 3D models, typed coordinates and links are refused, and a click still adds a landmark.
- Own landmarks are kept for each map, in `~/Library/Application Support/Gullfire/Landmarks/<map file name>.json`. Names are trimmed, at most 60 characters, and never empty.
- Own labels in 3D, 50 m over the ground, in the map's landmark style, under the Landmarks switch. On the corner and full maps they are drawn as names in the views where place names show. The start screen's map shows them when the Landmarks switch is on or the list is open. They share the landmark label cap with the map's own landmarks.
- NYC 1976 tower shapes. Eight towers are built from stacked parts: the Empire State Building (11 parts) with its 1976 mast and antenna (381 m and 448.7 m), then the Chrysler Building (109), the Woolworth Building (14), the Bank of Manhattan at 40 Wall Street (31), the RCA Building (14), the Municipal Building (21), the General Electric Building (7) and the Chanin Building (29). That is 236 parts in `Tools/recipes/nyc1976/geometry/parts.geojson`, from OpenStreetMap, offered under the ODbL 1.0 with "© OpenStreetMap contributors". Each tower's label rises to the top of its parts.
- DualSense controller support, tested on a real DualSense. The left stick pitches and rolls, L1 and R1 are the rudder, and L2 and R2 are the throttle (Advanced). Cross is Space, Circle is R, Square is C (Advanced), Triangle is U, the D-pad up and down are T and V (Advanced), D-pad left is Tab, D-pad right is L, Options is Z, Create is K and a touchpad click is H. Each button acts once per press, through the key's own path, so Simple mode's limits apply.
- The DualSense's light bar takes the palette's line colour, and follows B.
- With a DualSense chosen, the key list (K) puts the controller's name after each row it maps, for example `SPACE  CRUISE / MANUAL  [CROSS]`. The names are words, not symbols. With no DualSense the rows are as before.
- With the L panel open, the controller does what the panel's keys do: D-pad left moves down, D-pad up and down move (Advanced), Cross turns the selected switch on or off, and D-pad right closes the panel.
- Help ▸ Report an Issue… opens a new issue on Gullfire's GitHub page in your browser, with the app's version and build and the macOS version filled in. You edit it and submit it there; the app sends nothing.
- Other extended gamepads use the same positions (A, B, X and Y as Cross, Circle, Square and Triangle), with no touchpad and no names in the key list. They have not been tried.

### Changed

- The stick's pitch sign. Before 2.2, the stick pushed forward raised the nose. Now forward is nose down, as W and mouse flight are. Invert pitch (Settings, under Mouse flight) flips the stick as well as the mouse. There is no separate controller setting.
- The controller turns off the system's gestures for the buttons the flight reads, so Create no longer takes a screenshot. The PS button is left to macOS.
- The controller is ignored while another app or window is in front, and while the start screen, the route picker or the save panel is open. A button held through that does nothing when it ends.
- Which controller is used: the current one if it is a DualSense, else any connected DualSense, else the current one, else the first extended gamepad. It is chosen again when one connects or goes.
- NYC 1976's package changes. It draws 20,399 solids for its 20,171 buildings. Street routes 2, 3, 4 and 6 and the street graph change. Scenic and River are unchanged.
- The NYC 1976 build's acceptance check counts buildings (the packer's solids, less the parts, plus the parents they replace), not solids, so parts do not push it over its maximum of 20,372. The limit is unchanged. The log still reads `buildings: N`, and the receipt adds `solids`.
- The 2.1.0 changes are part of this release: the start spot, its heading step, its planned first leg, and GullfireKit compiled with `-O` in Debug builds.

### Known issues

- The controller has been tried on a DualSense only. Other controllers are untested.
- The Invert pitch setting sits under Mouse flight, and its footer speaks only of the mouse, though it now flips the stick too.
- Own landmarks: on the corner map a name can lie under the aircraft marker, and the map hides it there. A landmark keeps its position in metres, so a map rebuilt with another origin moves it. Paste works only in the list's typing steps. VoiceOver is not told when a step changes.
- The Empire State's mast and antenna, the Woolworth top, the three-step cut of round, domed and pyramid roofs, and Chanin's top part are estimates. The tier heights are mapper values from OpenStreetMap, with no survey cited. No observation-deck rebuild or later penthouse could be told apart in the data, so none was removed.
- On NYC 1976, in a simulated test of 1,176 entry starts, 3 brought a banked wingtip under 15 m from the AT&T Telephone Building (141.1 m), at worst by −3.93 m (a negative wing clearance), with no nudge. The collision check looks only at the aircraft's own point. The new parts collide with nothing; they change the endless loop the entry joins. Chicago and ChicagoCity show the same in that test (−5.0 m and −10.0 m). It is a headless test, and we have not seen it in a window.
- The known issues of 2.1.0 still stand.

## [2.1.0] - 2026-12-17

Gullfire 2.1.0 adds one thing: you can choose where a flight starts. Pick a spot and a heading on the start screen's map, and every flight on that map begins there.

### Added

- A start spot, chosen on the start screen. Click a place on the map in the middle: if the map accepts it, you see a square with a cross and a dashed arrow, and a line under the map that begins HEADING. The arrow first faces the middle of the map. If the map refuses the place, no spot is kept, and the line gives the reason: OFF THE MAP, TOO NEAR THE EDGE (within 400 m of an edge) or ROOFS ABOVE THE CEILING. A spot you kept before stays.
- A heading step after the click. ← and → turn the heading 15° for each press, and every other key is ignored while the step is on. Return keeps the spot and the arrow turns solid. Esc cancels the new pick and a spot you kept before stays.
- Every flight on that map then starts at the spot, with the aircraft's nose along the heading you chose. The spot and its heading are kept for each map, in the app's preferences, across launches. X on the start screen clears the kept spot, and it does nothing with no spot kept. With no spot, every flight starts as in 2.0.
- A kept spot that the map refuses when it opens, for example after you rebuild the map, is dropped. The line under the map then begins START SPOT CLEARED: and gives the reason.
- How each kind of flight uses the spot, as the line under the map says. A route (Scenic or River): a planned leg over the roofs from the spot onto the route, then the route takes over. A saved plan: the plan is flown from the spot, and its first leg leaves along the heading. Endless flight: a planned leg to the first loop. Free pilot, or a route with Pilot set to Manual: you fly by hand from the spot, facing the heading. Point-and-loop: the full map opens, paused, with the aircraft at the spot, for your points.
- A height rule. The aircraft starts just above the roofs: the tallest roof within 250 m of the spot, plus 15 m, and never below 15 m. The line under the map shows that height, for example 32 M UP.
- A wait at the spot while the first leg is planned. A notice counts the seconds, for example START: PLANNING THE WAY TO SCENIC · 7 S, and for endless flight it can first read START: READING THE STREETS. The wait is 10 seconds at most, reading the streets included. Choosing something else during the wait (C, a route, a plan or U) ends it at once.
- If planning is not done in 10 seconds, the aircraft leaves the spot in cruise. A route joins that route as 2.0 did, climbing above the roofs first if it needs to. A saved plan joins the nearest route. Endless flight starts as U starts it. If its streets are still being read, it joins the nearest route first, and the endless loop starts once the streets are read, unless you have chosen something else by then. Each case has its own notice, starting START:.
- The start spot works in Simple and in Advanced.
- K on the start screen lists the keys of the step under START SPOT.

### Changed

- GullfireKit, the framework that holds the flight code, is now compiled optimised (`-O`) in the Debug configuration too, as it is in Release. Without it, planning a start leg took 6 to 65 seconds in a Debug build. Stepping through GullfireKit in the debugger now shows optimised code.
- The app's preferences now also keep the start spot and its heading for each map. `PRIVACY.md` says so.

### Known issues

- The start spot can only be chosen with the mouse. There is no keyboard or VoiceOver way to pick one yet.
- A far start spot can take many minutes to reach the route. In a simulated test (no window), we flew 216 flights on each of three maps: a fixed grid of 9 spots, 4 headings and 6 kinds of flight. The longest time from the spot to the route was 197 s on Chicago — Loop, River North & Streeterville. It was 829 s on Chicago — Citywide & Inner Suburbs, and 1,384 s (about 23 minutes) on Cook County & Surrounding Area.
- Where no way to the route can be built, the aircraft circles at the spot until you choose a route or a plan, as after a plan. That happened in 3, 7 and 30 of the 216 flights on those three maps.
- The height under the map's start line is the height the rule gives. A flight whose first leg climbs at once can start a little higher: in our Chicago runs the line showed 32 m and the flights started at 37 to 39 m.
- The known issues of 2.0.0 still stand.

## [2.0.0] - 2026-12-08

Gullfire 2.0.0 is a major version: street mode is gone, and the start screen now opens first. 1.4.5 was an in-between build that was never published, and its changes are listed here.

**Breaking:** Street mode and the I key are gone, and street routes are no longer flown: C and the route picker list Scenic and River only. For low flights along streets, endless flight (U) and flight plans are what is left. The start screen opens at launch instead of the flight, even with one map: choose what to fly and press Fly (or Return). Flight ▸ Choose Map… is now Flight ▸ Start Screen…, still ⌘O. L is now a panel of five label switches, not a step through presets, and Tab steps the corner map off, whole map, near, off, so the whole map with borders step is gone (borders are a switch now).

### Added

- The start screen, at launch. The left column chooses the map, Simple or Advanced, and what to fly: a route, a saved plan (Advanced), flying by hand, endless flight, or point-and-loop. The middle shows the map with the route or plan on it. The right column sets the display (full screen or a window), the pilot at start (cruise or manual), the HUD, the key list and the map's five label switches. These settings are kept. Return or Fly starts the flight, and K shows the mode's keys.
- Flight ▸ Start Screen… (⌘O) opens the start screen over a flight, which pauses behind it, also in full screen. Esc goes back to the flight exactly as it was, with any plan you were making. Fly starts a new flight with what you chose; a plan you had not saved is gone.
- Simple and Advanced. Simple has the keys a first flight needs and flies Scenic. Advanced has every key and is the default. Keys a mode does not have do nothing, and the key list and the menus show only the keys that work. The mode is chosen on the start screen, and a flight keeps the mode it started in.
- Z pauses the flight, and Z again resumes it where it was. PAUSED shows at the top centre. Drawing and music carry on. Z does nothing with ⌘, ⌃ or ⌥.
- Shift-C opens a route picker over the flight (Advanced). Type to filter: each word you type matches the start of a word in a route name, so "riv" finds River. Use the arrow keys to choose, Return to fly the route and Esc to close. While it is open, keys and the mouse don't fly the aircraft.
- Shift-Tab steps the corner map through three sizes: small, big and full. The full map fills the window and pauses the flight. A preview of the paused flight sits in its corner; click it, or press Esc, to go back to the flight. Z on the full map chooses whether the flight stays paused after you leave it.
- Click to fly: a click on the big or full corner map flies the aircraft to that point.
- Flight plans. Shift-click on the big or full corner map adds a point, up to 10. ⌫ removes the last point, ⌘⌫ clears the plan, and O turns Loop on or off. The aircraft turns on arcs of 250 m radius through each point. A leg that cannot be flown, off the map or under a roof too tall, is marked on the map, and the plan stops at the point before it.
- A planned way back. When a plan that is not a loop ends, the aircraft flies a planned path over the roofs onto Scenic or River (Scenic only in Simple), and the route takes over. PLAN FLOWN: JOINING and the route's name shows when it starts. If no way back can be built, the aircraft circles until you choose a route or a plan.
- Saved plans. Flight ▸ Save Plan… (⌘S) names the plan on the corner map and keeps it, in `~/Library/Application Support/Gullfire/Plans/<map folder>/`, one route file per plan. Saved plans are listed under MY PLANS in the route picker and fly as planned, Loop included. ⌘⌫ on a saved plan asks, then moves its file to the Trash.
- Five label switches, each on or off and kept per map: streets, landmarks, town names, neighbourhood names and borders. They are on the start screen, and L opens them in a panel in flight; Tab or the arrows move, Space turns one on or off, and L or Esc closes it.
- Town names on the whole corner map at the big and full sizes, and, with the neighbourhood names switch on, Chicago's community areas as district names.
- A boundary globe: separate points on a globe around every map, which fade in as you near the edge. It is on by default, and it is visual only: the aircraft still turns back at the map's edge as before. Settings ▸ View has "Show the boundary globe", and View ▸ Show or Hide Boundary Globe does the same. The choice is kept.
- A map converter, `Tools/convert_city.py`, that makes a Gullfire map from data that is not an Overture download: GeoJSON files, or 3D models in OBJ or glTF form. It writes the map's `raw/` folder and validates it; `--build` then runs the usual build steps. It is code only and ships no map data.
- Helper tools in `Tools/mapgen/` for real data: OpenStreetMap through Overpass, ArcGIS layers, building heights from a raster, and GeoTIFF reading. Only these fetch anything, and only when you run them.
- `Tools/mapgen/examples/make_town.py`, a made-up town to try the converter end to end with no data and no licence.
- Three guides: `Tools/mapgen/GUIDE.md` (step by step), `Tools/mapgen/README.md` (the reference) and `Tools/mapgen/EXTRACTING.md` (getting a city out of a game you own). The main README has a short section, "Maps from your own data".
- The converter records the sources and licences it finds in the map and refuses a dataset with no stated licence unless it is allowed on purpose. Adapters marked restricted are kept outside the repository.
- NYC 1976 as a recipe: `Tools/build_city.sh nyc1976` builds lower and midtown Manhattan, approximately as it stood in late 1976, on your own Mac, from NYC Open Data's building footprints, the City's historical footprints, Overture and five OpenHistoricalMap outlines. No map data ships except the hand-made outlines and the land mask. The recipe's files are in `Tools/recipes/nyc1976/`.
- An optional `landMask` in the converter's city config: roads are kept only on the land the mask covers, cut at its edge, with bridges kept out to the far shore. It applies to converter maps only.

### Changed

- Maps are now built from Overture release 2026-11-18.0. For the same seed, endless routes may run through different streets. Scenic and River are unchanged.
- Towns whose centre point lies just outside a map's box, but whose area reaches into it, are now named and bordered on ChicagoCity and Cook County. Before, a ChicagoCity built from its recipe left out 26 of them, among them Evanston, Skokie and Des Plaines.
- Building Cook County needs about 7.5 GB of memory at its peak, up from 6.5 GB.
- The start screen replaces the map picker. Flight ▸ Choose Map… is now Flight ▸ Start Screen…, and it pauses the flight instead of ending it.
- Labels. A map you have not opened before starts with town names and borders on and the rest off, so the neighbourhood names, and the community-area names on the whole map, are off until you switch them on. The HUD level you choose on the start screen is kept between launches.
- Hand flying responds faster: the bank and pitch follow the keys in about half the time, and the aircraft coasts less after you let go.
- River's turnarounds are smoother. Where the aircraft turns at the end of the river or the map's edge, the worst roll rate we measured on Chicago, ChicagoWide and Cook County fell from between 119 and 128 degrees a second to between 29 and 58.

### Removed

- Street mode: the I key and its street hover, street click and HUD line, and the street routes on C and in the route picker. The route files and `Tools/make_street_routes.py` stay.
- The map picker at launch, replaced by the start screen.
- The L presets (off, landmarks, landmarks and streets, then areas) and the whole map with borders step on Tab, replaced by the five label switches.

### Fixed

- Two maps with the same name, such as two converted game maps, are both listed on the start screen and kept apart. Before, the second was hidden.
- A map converted from a game or a model, which sits at a made-up position, is no longer called a piece of another map or said to include one.

### Known issues

- The small corner map's whole view shows no town names, by design: it is too small for them. Names show at the big and full sizes and in the near view.
- The aircraft still jumps up over a tower in its path instead of turning past it.
- A flight plan you have not saved is lost when you press Fly on the start screen, with no warning.
- A plan that ends far from every route flies a long way back: on Cook County, up to about 45 km, or about 19 minutes. In our test of 62 flights, two (both on Cook County) found no way back and circled until a route or a plan was chosen.
- The map draws the way back as straight dashes, not the turns the aircraft flies.
- Simple or Advanced can be changed only on the start screen, and a new flight starts when you press Fly.
- The boundary globe crowds into rings when you look straight up. On the biggest maps, the buildings are drawn only within 5 km, so the lowest ring can float above the drawn city's edge.
- VoiceOver was not reworked in 2.0. The HUD is one combined VoiceOver element, and the corner map, the names in the 3D view and the start screen have not been checked with VoiceOver.
- The build times and sizes in the README were measured with Overture release 2026-10-21.0 and have not been measured again.
- The known issues of 1.4.0 that the README lists under "What it doesn't do yet" still stand.

## [1.4.1] - 2026-11-29

### Changed

- `PRIVACY.md` brought up to date for 1.4.0. It now lists the name files the app can write into a map's folder (`map.bin` and `labels.json`), the memory and free-disk check in Settings ▸ Maps, and `Tools/build_city.sh` with its `--labels` download. It describes what 1.4.0 already did; the policy should have said this when 1.3.0 and 1.4.0 shipped.

### Fixed

- Temporary name files (`map.bin.partial`, `labels.json.partial`) left in a map's folder when the app quit while adding names are now removed the next time that map opens. Before, they stayed for good once the map had its names some other way, such as `Tools/build_city.sh <id> --labels`.

## [1.4.0] - 2026-11-29

### Added

- A corner map on Tab. It steps Off, the whole map, the whole map with suburb borders, the 5 km around the aircraft, then Off. It shows the roads, the water, the route being flown and the aircraft. Tab does nothing with ⌘, ⌃ or ⌥. Clicking the map to fly somewhere is not in this release.
- Suburb borders: dotted lines on a black casing, drawn on the whole-map-with-borders step and on the near map. The near map names the places either side of a border. A border is drawn only where two places meet; none runs along the lake or the map's edge.
- A where-you-are line on the HUD: `NEAR <STREET>`, then ` / <LANDMARK>` when one is within 400 m, then ` / IN <PLACE>` when the aircraft is in a suburb or town that is not the map's home city. With no street within 150 m it reads `IN <PLACE>`.
- Names in the 3D view on L: Off, landmarks, landmarks and streets, then landmarks, streets and areas (neighbourhood names). A name is hidden whole when a building is in front of it. The kinds differ by box, plate, spacing and size, never by colour. Names on the exclusion list in `Resources/Recipes/recipes.json` are never drawn.
- Two optional files in a map's folder: `map.bin` (the roads, by class) and `labels.json` (names, places and borders). `Tools/build_city.sh` writes them as a new step 8 of 8.
- `Tools/build_city.sh <id> --labels` adds them to a map you already built, from its kept `raw` folder. If the `division_area` or `division` layer is missing it asks once, then downloads only what is missing (about 28 MB for Cook County, less for the smaller maps). `Tools/fetch_city.py` downloads both layers on a normal build, and `--division-only` downloads just them.
- A map built with 1.3 that still has its `raw` folder gets street and landmark names in the background when it opens, with no download. The HUD shows ADDING NAMES and a percentage. Settings ▸ Maps shows the `--labels` command for a map with no names and no `raw` folder.

### Changed

- The HUD is drawn by the app's own renderer. The mode and the where-you-are line are at the top left; altitude, height, speed, heading and position are in one strip along the bottom; the key list is at the bottom left instead of the bottom right. The route list sits centred above the strip and moves up when the key list or the corner map is in its way. H still steps off, flight information, then flight information with the performance lines.
- Lines are drawn in a way that lowers the graphics driver's memory. In the same one-hour flight over ChicagoCity, run offscreen, the peak went from 922 MB to 758 MB. The picture is the same: nine test stills matched pixel for pixel.
- The hand-back that follows the start of endless flight reads roof heights from a cache filled in the background, and the obstacle file along the route is read ahead.
- `build_chicago.sh` and `build_city.sh` now run eight numbered steps, then install.

### Fixed

- Nothing we can prove. The stall at the start of endless flight may be fixed; see Known issues.

### Known issues

- VoiceOver was not reworked in 1.4. The HUD is still one combined VoiceOver element, with the where-you-are line in it. The corner map and the names in the 3D view are not read.
- With the corner map on, each start can hitch for 300 to 700 ms in the first two seconds. 1.3 builds do the same. We have not found the cause.
- The stall at the start of endless flight (see 1.3.0) did not come back in our later runs after the roof-height cache. That does not prove it is fixed.
- Suburb borders: a border can stop up to about 20 m short at each end. Where three places meet, up to 40 m of one border can be missing. A place deep inside the near map's window has no border there, so it gets no name. A name the aircraft flies over stays hidden until the near map recentres.
- Neighbourhood names come from Overture and have gaps. Gage Park, Humboldt Park, Logan Square and New City are not in the data and stay unnamed until an Overture release has them. On Cook County the neighbourhood names are Chicago's, so the suburbs get none.
- A map built with 1.3 has no suburbs, borders or neighbourhood names until you run `Tools/build_city.sh <id> --labels`. The install leaves `raw` out, so a normal install has no `raw` folder and gets no names by itself.
- The 1.3 figures for build time, download size and windowed memory in the README have not been re-measured for 1.4.
- Still true from 1.3: only one Mac, with 48 GB and 14 cores, has built and flown these maps; building ChicagoCity or Cook County takes tens of minutes and several gigabytes of memory; Scenic and River roll fast where they turn round on the bigger maps; on Cook County a street picked 50 km away is not reached in 15 minutes.

## [1.3.0] - 2026-11-25

### Added

- Bigger maps. `Tools/build_city.sh <id>` builds one of four maps from the open data, the same way `Tools/build_chicago.sh` builds Chicago: `chicago`, `chicagowide` (85 km²), `chicagocity` (1,499 km² box, with inner suburbs) and `cookcounty` (4,777 km², the county's bounding rectangle). No map ships with the app. Each is built once on your Mac. `build_chicago.sh` still works.
- A map picker. When more than one map is installed, Gullfire opens on a list of them, each with its area, its size on disk and a diagram that shows where it sits inside the bigger ones. Flight ▸ Choose Map… (⌘O, which also works in full screen) goes back to it, and is greyed out when there is no other map to choose. The picker's button is Fly. With one map installed, Gullfire opens straight into it, as before.
- Settings ▸ Maps lists the installed maps and the sizes this Mac can build, with the command to copy for each. The app does not download or build anything.
- Before it downloads anything, `build_city.sh` checks this Mac's memory and free disk against what the map needs. If either is short it says what is needed and stops. `--force` overrides it.
- The build pins the map data to the Overture release the maps were tested on (2026-10-21.0), named in `Resources/Recipes/recipes.json`. `--overture-release latest|<id>` chooses another. If the pinned release is no longer published, the build stops before it downloads anything. The release is recorded in the package's manifest.
- The log says what asked Gullfire to quit: the sender of a quit request from another program, or "menu or key".
- Street graphs, loops and routes for the bigger maps, made by the same build. Endless flight and picking a street work on all four.

### Changed

- Large or dense maps (over 200 km², or over 1.5 million line segments) draw only what is within 5 km of the aircraft, with a fade at the edge. A skyline farther away is not drawn. This keeps the frame rate up on ChicagoWide, ChicagoCity and Cook County. Chicago is unchanged.
- The street graph loads when the map opens, off the main thread, and is read from disk. It takes about 21 MB of memory on ChicagoCity and 53 MB on Cook County, down from about 140 and 240.
- The memory limits in the project notes are now two tiers by size: 650 MB windowed for maps of 1 million segments or fewer, 850 MB for bigger ones. Endless flight covers new ground, and the graphics driver's working memory grows with it, then gives pages back.

### Fixed

- Endless flight (U) and mouse flight (J) no longer run together. Turning endless on gives the mouse back, and taking the mouse leaves endless flight.
- Endless flight no longer stalls on its first loop. On about one Cook County start in 24, the stretch after the first loop could not start a loop, so every retry failed and the aircraft kept flying the first loop. A loop now chains only to a stretch the build marked as able to start one.

### Known issues

- Only one Mac, with 48 GB and 14 cores, has built these maps and flown them. The memory and time figures in the README come from it, and they are estimates for other Macs. Windowed memory peaked at 754 MB on ChicagoCity and 525 MB on Cook County over an hour of endless flight on that Mac.
- Once in a run, flight can stop for 0.6 to 1.2 seconds, at the start of endless flight or at one other moment. 1.2.1 does this too. We have not found the cause.
- Building ChicagoCity or Cook County takes tens of minutes and several gigabytes of memory. Most of it is the step that marks which streets can start a loop.
- On the bigger maps, Scenic and River roll fast for about a second where they turn round, at the end of the river or the edge of the map. Chicago's River does the same. There were no collision nudges in our tests, but those turns are not smooth.
- On Cook County, a street picked 50 km away is not reached in 15 minutes of flight, because the box is 4,777 km². In our test, picks on eight starts flew with no collision nudges and at least 30 m of clearance.

## [1.2.1] - 2026-11-22

### Changed

- On the Brand palette the key list's panel has the same tinted fill as the route list, instead of a black panel. The other palettes are unchanged.

### Fixed

- Pressing U (endless flight), picking a street with I, or taking over from low among tall buildings no longer brushes a roof. The aircraft now climbs above every roof within reach of a turn before it starts to join. In our test, entry climbed about 55 m higher and takes a little longer. In a test of 1,176 start positions around the Loop, flown for 30 seconds each, no start that a climb could clear brushed a roof. Before this fix, 18 did.
- An entry that arrives high above its join point now aims at a point it can glide down to. If it flies over the aim too high, it moves on to a farther one instead of circling. In our test of 1,176 start positions around the Loop, flown for two minutes each, roof brushes among the starts that a climb could clear fell from 62 in 1.2.0 to 1.
- Scenic and River no longer jolt where each lap closes. The River lap used to drop 230 m in 60 m; it now descends gradually. Scenic's first stretch no longer drops 170 m over 390 m. Scenic also climbs about 230 m over the last 1.7 km of the river stretch, before the tall towers. Both routes fly the same ground track as before. Routes you built with 1.2.0 keep their old files until you build the city again with `Tools/build_chicago.sh`.
- The key list (K) scrolls in a short window instead of running off the window.

### Known issues

- In our test of 1,176 start positions around the Loop, flown for two minutes each, one entry circled a block and brushed a roof after about 75 seconds (62 did in 1.2.0). Seven entries took longer than two minutes to join; all joined within 2 minutes 32 seconds. Entering from too high can still make the aircraft circle before it joins.
- Downtown, where the towers rule out most joins, few or no streets can be picked, so pick mode can show nothing there.
- Picking a street, and endless flight with it, is an alpha feature. Expect streets that cannot be picked and the odd rough join.
- Flight is not smooth everywhere yet. Street runs and endless flight still have small vertical bumps at the tops of climbs and dips. The River route still has a few small bumps. They are smaller, and we have not found what causes them.

## [1.2.0] - 2026-11-19

### Added

- Street graph: a city package can carry an optional `streets.json`, listing the open straight street stretches already checked clear at 15 m, with their names and class. `Tools/make_street_graph.py` writes it. A package without it flies as before.
- Endless flight: U flies loops made from the city's streets, one after another, with no input. Without a street graph, U says so and does nothing else. Press U again, or C, to stop.
- Pick a street (alpha): I, then click a street in the flight view to fly it as endless flight. While pick mode is on, the streets you can follow are drawn as yellow lines: thin for each street nearby, thick for the one under the pointer, thickest for the one picked. The mode stays on after a click, so you can pick another. Only streets that can start a loop are offered; the build marks them. If a clicked street still cannot start a loop, the nearest one that can is flown. I or Esc leaves pick mode.
- Height keys T and V work when flying by hand. They set a target altitude 10 m above or below the aircraft, or the last target, and the HUD shows it as HEIGHT TARGET.

### Changed

- Mouse flight works with a trackpad as well as a mouse. We tested both by hand; the cause of the earlier failure was never found.
- J turns mouse flight on and switches to manual flight by itself. Space is no longer needed first.
- Lowering in cruise is limited by what the aircraft can recover before the roofs and towers ahead. A street run never goes below its own height. Over open ground the full setting is allowed.
- Smoother flight on street runs and endless flight. The autopilot now follows the slope of the route ahead, and the street routes are raised and rounded in memory when they load (the route files are not changed). Scenic and River are flown as authored.
- Entering endless flight or a picked street is always a climb over the roofs first, then a join. For the first minute after it, the aircraft flies up to 60 m higher than the route and settles down.

### Known issues

- Pressing U while low, at about 80 m over the tallest towers, can brush a roof once, with about 5 m clearance, before the aircraft climbs away.
- Downtown, where the towers rule out most joins, few or no streets can be picked, so pick mode can show nothing there.
- Picking a street, and endless flight with it, is an alpha feature. Expect streets that cannot be picked and the odd rough join.
- Flight is not smooth everywhere yet. Street runs and endless flight still have small vertical bumps at the tops of climbs and dips. The Scenic route has jolts where the lap closes. The River route has bumps we have not explained.

## [1.1.0] - 2026-11-18

### Added

- Flight height: T and V raise and lower the autopilot's flight height in 10 m steps, from 60 m below to 120 m above the route's own height. The HUD shows it as HEIGHT. It resets to 0 when you change route with C.
- Mouse flight: J turns it on and off. Moving the mouse right banks right, and moving it forward puts the nose down. The scroll wheel changes throttle. Turning it on switches to manual flight, and Esc gives the pointer back. Settings (View tab) has Mouse flight sensitivity and Invert pitch.

### Known issues

- Mouse flight does not work with a trackpad yet. It works with a mouse.

## [1.0.1] - 2026-11-18

### Changed

- The route list appears at the bottom of the window when the app starts, for four seconds, with the line PRESS C FOR THE NEXT ROUTE. The line is also under the list each time you press C.
- The key list's C row reads NEXT ROUTE, not ROUTE.

### Fixed

- A second start request no longer restarts the MIDI piece while it is already playing.

## [1.0.0] - 2026-11-17

The first release. Gullfire flies a simulated aircraft over a real city, drawn as green hidden-line wireframes. Chicago is the one city this release prepares. You build its map once from public data; the app itself never uses the network.

### Added

- Chicago, flown by hand or on the cruise autopilot along the Scenic and River routes, with street routes as well.
- Manual flight with the keys listed in the README, and a readout (H) with the flight information, then the performance lines.
- A route list (C) at the bottom of the window, with the route you are flying marked.
- A key list (K), bottom right at the start, kept between launches.
- Three colour schemes, Default, Brand and Lime (B).
- Music: an endless or looping Satie piece, a folder of your own music in a random order with a crossfade, a cathedral track that loops with a fade, and a MIDI file you choose. Settings (Gullfire > Settings) holds the music choices and the view options.
- An optional glider. Install a model file as described in Adding a glider in the README, and G shows or hides it. The release contains no model; an example model is included.
- An About window with the version, and an empty state that gives the one command to prepare Chicago.

### Known issues

- On the River route the frame rate can drop to about 33 fps for a few seconds during a long full-screen flight. The cause is not known yet. GPU time stays normal while it happens.
- The game controller is supported, but it has not been tested with a real controller.
- The Settings window and the route list have not yet been checked with VoiceOver.
- Chicago is the only city the build script prepares.
