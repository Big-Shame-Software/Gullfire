<p align="center"><img src=".github/big-shame-logo.png" alt="Big Shame Software" width="360"></p>

# Gullfire: Wireframe Flights Over Real Cities

<p><img src=".github/brand/icon-512.png" alt="" width="96" align="right"></p>

*Filed under: Aviation and Navigation*

Gullfire is a native macOS app that flies a simulated aircraft over a real city, drawn as green hidden-line wireframes on black.

In 1981 a movie imagined what a navigation computer would show a pilot coming in over a city at night: green lines on black, every building a box. We liked it enough to build it with real map data. Gullfire 2.0.0 is source only: there is no download, so you build it yourself. It needs macOS 27 on Apple silicon, Xcode 27, XcodeGen and uv. It does not do anything useful. I'm serious. It flies over Chicago and, if you build the other maps, much of Cook County or lower and midtown Manhattan as it stood in 1976, approximately, very carefully.

<p align="center"><img src=".github/screenshots/2.0-flight-scenic.png" alt="Gullfire flying the Scenic route over the Chicago map in cruise: towers drawn as green lines on black, landmark names such as 77 West Wacker and Grand Plaza Apartments in boxes, street names such as E Upper Wacker Dr on the ground, the river in blue, the mode and where-you-are line at the top left, and the flight readout in a strip along the bottom edge." width="720"></p>

## What it does

- Flies over a real city built from open map data, as green hidden-line wireframes on black.
- A start screen at launch. You choose the map, Simple or Advanced, and what to fly, then press Fly (see Use).
- Two modes. Simple has the keys a first flight needs and flies the Scenic route. Advanced has every key (see Simple and Advanced).
- You fly it yourself, or the autopilot takes it round a cruise route: Scenic, or River in Advanced, which follows the river's centreline.
- Click to fly: a click on the big or full corner map flies to the point you clicked.
- Flight plans: Shift-click up to 10 points on the big or full corner map, with Loop on or off. After a plan that is not a loop, the aircraft flies a planned way back onto a route (see Planning a flight). Save a plan (⌘S) and fly it again from the route picker (Shift-C) or the start screen.
- Endless flight (U): loops along the city's streets, built as it goes.
- Pause (Z).
- Three colour schemes, a HUD and a performance overlay.
- A corner map (Tab) in three sizes (Shift-Tab): the roads, the water, your route or plan and the aircraft, from above. It can show where suburbs meet. The full size fills the window and pauses the flight.
- A line on the HUD that says where you are: the street, a landmark if one is close, and the suburb or town if it is not Chicago.
- Five label switches: streets, landmarks, town names, neighbourhood names and borders, each on or off, kept per map. They are on the start screen, and L opens them in flight.
- A boundary globe: points on a globe around the map, which fade in as you near its edge (see The boundary globe).
- A fifth map you build yourself, NYC 1976: lower and midtown Manhattan as it stood in late 1976, approximately (see New York City, 1976).
- A map converter for data that is not an Overture download (see Maps from your own data).
- Music: a piece by Erik Satie, your own music folder, a cathedral track, or a MIDI file you choose.
- Never uses the network while it runs.

## What's new in 2.0

Gullfire 2.0.0 is a major version: street mode is gone, and the start screen replaces the flight at launch. The full list is in [CHANGELOG.md](CHANGELOG.md).

- The start screen opens at launch, with one map as with many: [Use](#use).
- Simple and Advanced, chosen on the start screen: [Simple and Advanced](#simple-and-advanced).
- Click to fly, and point-and-loop flight plans with a planned way back onto a route: [Planning a flight](#planning-a-flight).
- Saved plans (⌘S), listed under MY PLANS in the route picker (Shift-C): [Saved flight plans](#saved-flight-plans).
- Z pauses, and Shift-Tab gives the corner map a full size that pauses the flight: [The map and names](#the-map-and-names).
- Five label switches, kept per map. L opens them in flight, and Tab now steps the map off, whole, near, off: [The map and names](#the-map-and-names).
- Town names on the whole map at the big and full sizes: [The map and names](#the-map-and-names).
- A boundary globe around every map, on by default: [The boundary globe](#the-boundary-globe).
- NYC 1976, a map you build on your own Mac: [New York City, 1976](#new-york-city-1976).
- A map converter and its guides: [Maps from your own data](#maps-from-your-own-data).
- Maps are built from Overture release 2026-11-18.0: [Bigger maps](#bigger-maps).
- Gone: street mode and the I key, and street routes on C: [Street routes](#street-routes).

<p align="center"><img src=".github/screenshots/2.0-flight-river.png" alt="Gullfire on the River route, flying along the river in blue between rows of wireframe buildings, with landmark names such as Salesforce Tower and Wolf Point East in boxes, street names such as W Fulton St on the ground, and the line NEAR N CLARK ST / LASALLE - WACKER BUILDING at the top left." width="720"></p>

## What it doesn't do yet

- The only maps are four of Chicago and its surroundings, and lower and midtown Manhattan as it stood in late 1976, approximately. You build each one yourself (see Getting a city, Bigger maps and New York City, 1976).
- The glider is not included. Add your own model file to show it (see Adding a glider).
- The game controller is supported, but it has not been tested on real hardware.
- The River route can drop to about 33 frames a second for a few seconds during a long full-screen flight. The cause is not known yet.
- In full-screen 5K runs, memory use moves between about 630 MB and 930 MB. The cause is not known yet.
- Something outside the app can briefly hide its window during a run. We have seen it, and have not found the cause.
- VoiceOver reads Settings and the route announced when you press C. It does not yet read the route hint at launch or the key list. We did not rework VoiceOver for 2.0. The HUD is still one combined VoiceOver element, with the where-you-are line in it, and the label panel is read with it. The corner map and the names in the 3D view are not read. The start screen has VoiceOver labels in its code, but we have not checked it with VoiceOver.
- With the corner map on, each start can hitch for 300 to 700 ms in the first two seconds. 1.3 does the same. The cause is not known yet.
- At the start of endless flight the autopilot can stall for a moment. 1.4 changed how it reads roof heights there, and the stall did not come back in our later runs. That does not prove it is gone.
- Suburb borders on the corner map are approximate. A border can stop up to about 20 m short at each end. Where three places meet, up to 40 m of a border can be missing. A place deep inside the near map's window has no border in it, so it gets no name there. A name the aircraft flies over stays hidden until the near map recentres.
- Neighbourhood names come from Overture and have gaps. Gage Park, Humboldt Park, Logan Square and New City are not in the data, so they have no name until a later Overture release has them. On Cook County the neighbourhood names are Chicago's, so the suburbs get none.
- A map built with 1.3 has no names. `Tools/build_city.sh <id> --labels` adds all of them (see The map and names). The app adds street and landmark names by itself only where a `raw` folder sits beside the installed map, and a normal install leaves `raw` out.
- In our test of 1,176 start positions around the Loop, flown for two minutes each, one entry circled a block and brushed a roof after about 75 seconds (62 did in 1.2.0). Seven entries took longer than two minutes to join; all joined within 2 minutes 32 seconds. Entering from too high can still make the aircraft circle before it joins.
- Endless flight is an alpha feature. It works, and it will change. Expect the odd rough join.
- The aircraft still jumps up over a tower in its path instead of turning past it.
- The ride is not smooth everywhere yet. We smoothed endless flight in 1.2.0. It still has small vertical bumps at the tops of climbs and dips. The River route still has a few small bumps. They are smaller, and we have not found what causes them.
- A flight plan you have not saved (⌘S) is lost when you press Fly on the start screen. There is no warning.
- A plan that ends far from every route flies a long way back. On Cook County that can be up to about 45 km, about 19 minutes. In our test of 62 flights, two (both on Cook County) found no way back and circled until a route or a plan was chosen.
- The map draws the way back as straight dashes. The aircraft flies turns, not the dashes.
- Simple or Advanced is chosen on the start screen only. To change it, open the start screen (⌘O), choose the mode and press Fly, which starts a new flight.
- The boundary globe is a lattice that crowds into rings when you look straight up. On the biggest maps the buildings are drawn only within 5 km, so the lowest ring can float above the drawn city's edge with dark sky between.
- Nothing here has a date.

## Use

1. Build the app. See Build below. You should see the build finish with no errors.
2. Build Chicago's map with `Tools/build_chicago.sh`. See Getting a city below. You should see eight numbered steps print in turn, with each one's time.
3. Open the app: `open DerivedData/Build/Products/Release/Gullfire.app`. You should see the start screen: GULLFIRE and "Flight console" at the top, the map field and the list of things to fly on the left, the chosen map in the middle and the settings on the right. With no map built, you should see "No city package found" and the command to run.
4. Press Return, or click the Fly button in the left column. In Advanced, the default, the first row is the Scenic route and the button reads "Fly Scenic". You should see the flight over Chicago start in full screen, on the Scenic route, with the key list at the bottom left. (The start screen's Display setting chooses full screen or a window.)
5. Press ⌘O. You should see the start screen again, over the paused flight, with FLIGHT PAUSED · ESC TO RETURN above the map. Press Esc to go back to the flight as it was.

<p align="center"><img src=".github/screenshots/2.0-start-screen-advanced.png" alt="The start screen, titled Flight console, green on black. Left: the map field set to Chicago, Loop, River North and Streeterville, the flight mode with Advanced chosen, the route picker with Scenic selected and River, two saved plans, and the Fly Scenic button. Middle: the map from above with the Scenic route drawn on it. Right: the settings (full screen, cruise, HUD off, key list on) and the five label switches with town names and borders on." width="720"></p>

On the start screen's left you choose the map, Simple or Advanced, and what to fly: a route, a saved plan (Advanced), flying by hand, endless flight, or point-and-loop, which opens the flight on the full map, paused, for you to Shift-click your points. In Simple the rows are Sample route (Scenic), Free pilot, Endless spiral and Point-and-loop. In Advanced the routes, under ROUTE PICKER, and your plans, under SAVED PLANS, come before those three. A map with no routes offers only Free pilot and Endless spiral. The middle shows the chosen map with the route or plan on it. The right has the display (full screen or a window), the pilot at start (cruise or manual), the HUD and the key list, which are saved, and the chosen map's five label switches, which are kept for that map. Press Return, or click Fly. The keys: ↑ and ↓ choose, ← and → (or S and A) switch the mode, Tab moves between the map, the list and the settings, where ← and → change the setting, and K shows the mode's keys. Flight ▸ Start Screen… (⌘O) comes back to it during a flight: the flight pauses behind it, as at the full map. Esc goes back to the flight exactly as it was, with any plan you were making; a pause you made with Z, or the full map, is still there. Fly starts a new flight with what you chose, and a plan you had not saved (⌘S) is gone. Started on a route, the aircraft flies it on autopilot. In Advanced, the list of routes appears at the bottom of the window at launch, centred above the bottom strip, with the line PRESS C FOR THE NEXT ROUTE. It moves up if the key list or the corner map is in its way. Press C to change the route. Simple has no C and no list: it flies Scenic. A click on the big corner map flies to the point you clicked, in both modes.

| Key | Action | Mode |
|---|---|---|
| W / S | Pitch down / up | Both |
| A / D | Bank left / right | Both |
| Q / E | Rudder left / right | Both |
| Shift / Control | Throttle up / down | Advanced |
| Space | Cruise or manual (manual to cruise blends over 3 seconds) | Both |
| R | Level off | Both |
| Z | Pause the flight, or resume it where it was. PAUSED shows at the top centre; drawing and music carry on. On the full map, Z chooses whether the flight stays paused after you leave it. Does nothing with ⌘, ⌃ or ⌥ | Both |
| T / V | Height up / down | Advanced |
| J | Mouse flight on or off (taking the mouse leaves endless flight) | Advanced |
| ⌘O | Start Screen…: opens the start screen over the flight, which pauses behind it (also Flight ▸ Start Screen…). Esc goes back to the flight as it was; Fly starts a new one. Works in full screen. On the start screen it goes to the map field | Both |
| ⌘S | Save Plan…: name the flight plan on the corner map and keep it (also Flight ▸ Save Plan…). Does nothing without a plan | Advanced |
| U | Endless flight on or off (turning it on gives the mouse back) | Both |
| C | Next route, and show the list of routes at the bottom of the window | Advanced |
| Shift-C | The route picker: a list over the flight with the map's routes and, under MY PLANS, your saved plans. Type to filter, ↑ and ↓ choose, Return flies the choice, Esc closes it. ⌘⌫ on a saved plan asks, then moves its file to the Trash. While it is open, keys and the mouse don't fly the aircraft | Advanced |
| Click | On the big or full corner map: fly to the point you clicked. Not while mouse flight (J) has the mouse | Both |
| Shift-click | On the big or full corner map: add a point to the flight plan, up to 10, or start a plan (see Planning a flight) | Both |
| ⌫ (Backspace) | Remove the plan's last point. Does nothing with ⌃ or ⌥ | Both |
| ⌘⌫ | Clear the plan. In the route picker, on a saved plan: ask, then move it to the Trash | Both |
| O | Loop on or off for flight plans. A loop needs 2 points. Does nothing with ⌘, ⌃ or ⌥ | Both |
| B | Cycle the colour scheme (Default, Brand, Lime) | Advanced |
| P | Show or hide the performance overlay | Advanced |
| H | Cycle the readout: off by default, then the flight information, then the flight information with the performance lines. The start screen's HUD setting chooses the level a flight starts with | Both |
| K | Show or hide the key list (shown bottom left at the start). In a short window the list scrolls | Both |
| Tab | Corner map: off, whole map, the 5 km around the aircraft, off. Borders and names follow the label switches (L). Does nothing with ⌘, ⌃ or ⌥ | Both |
| Shift-Tab | Map size: small, big, full, small. Full fills the window and pauses the flight | Both |
| Esc | Gives the mouse back when mouse flight has it; otherwise leaves the full map. Never leaves full screen | Both |
| L | The label panel: five switches (streets, landmarks, town names, neighbourhood names, borders). Tab or the arrows move, Space turns one on or off, L or Esc closes it. Does nothing with ⌘, ⌃ or ⌥ | Both |
| G | Show or hide the glider (listed only when a model file is installed; see Adding a glider) | Advanced |
| F | Full screen | Both |
| N | Next music track (not in cathedral mode) | Both |
| M | Music on or off | Both |
| , (comma) | Play or pause the music | Both |

Many keys also have a menu item in the Flight, Music and View menus. Z, U, L, O, Tab, Shift-Tab, Shift-C, ⌫ and ⌘⌫ do not: they are keys only. Music plays from a folder you choose in Settings (Gullfire > Settings), in a random order with a crossfade (5 seconds unless you change it), and starts when you press M: the app is silent at launch. It pauses while the window is hidden; a Settings switch turns that off. Settings also has a cathedral button (a building icon, no text). It looks for a track of about 3 minutes 33 seconds in your music folder and your Music library, and offers the one it finds with a fade slider. Playing it loops that one track with the fade, which starts at the longest the track allows. "Back to My Music Folder" returns to the shuffle. A connected game controller uses the left stick, triggers and shoulder buttons.

With no music folder or file set, M plays the demo piece, Erik Satie's *Gymnopédie No. 1*, endlessly. Settings also offers the piece endless or as a loop, or a MIDI file you choose. The sound is our own synthesized pad and reverb, with no samples and no recordings.

### Simple and Advanced

Gullfire flies in one of two modes, chosen on the start screen and saved for next time. A flight keeps the mode it started in; to change it, open the start screen (⌘O), choose the mode, and Fly. Advanced is the default.

Simple has what a first flight needs: W A S D Q E to fly by hand, Space for cruise or manual, R to level off, Z to pause, U for endless flight, Shift-click, Backspace, ⌘Backspace and O to edit the flight plan on the big corner map, and the view and music keys (H, K, F, Tab, Shift-Tab, L, N, M and the comma). It stays on the Scenic route. It has no C, no Shift-C (so no River and no saved plans), no T or V, no J, no throttle (Shift and Control held do nothing), no B, P or G and no ⌘S. Those keys do nothing in Simple, and the key list (K) and the menus show only the keys that work: the menu items for the Advanced keys are greyed out. Advanced has all of it.

<p align="center"><img src=".github/screenshots/2.0-start-screen-simple.png" alt="The start screen in Simple: the flight mode with Simple chosen and the list Sample route (selected), Free pilot, Endless spiral and Point-and-loop, the Scenic route on the map in the middle, and the Fly Scenic button." width="720"></p>

### Planning a flight

A flight plan is a few points on the corner map that the aircraft flies in order. Making one takes about a minute.

1. Press Tab until the corner map shows, then Shift-Tab until it is big or full. You should see the map grow. The full map fills the window and pauses the flight, and the aircraft flies the plan when you leave it. Or choose Point-and-loop on the start screen, which opens the flight on the full map, paused.
2. Shift-click a point on the map. You should see a numbered ring there and a dashed leg to it from the aircraft.
3. Shift-click up to 9 more points. You should see each one numbered, with a dashed leg from the one before. While a leg is built, the HUD reads PLAN: BUILDING LEG followed by its number. A point within 20 m of the last one is refused (TOO CLOSE TO THE LAST POINT), and an 11th point is refused (PLAN FULL: 10 POINTS).
4. Press O to turn Loop on. You should see LOOP ON and a closing leg from the last point back to the first. A loop needs 2 points (LOOP: NEEDS 2 POINTS). O again turns it off. The switch stays as you left it from one plan to the next.
5. Press ⌫ to remove the last point, or ⌘⌫ to clear the plan. You should see PLAN CLEARED after ⌘⌫.

A plain click on the map, with no Shift, makes a new one-point plan: the aircraft flies to that point. A click on a point that is off the map, too close to fly to, or under a roof that is too tall is refused with a notice (CAN'T FLY THERE: OFF THE MAP or TOO TALL, CLICK: TOO CLOSE TO FLY TO). A click or Shift-click with ⌘, ⌃ or ⌥ does nothing.

**How a plan is flown.** A plan switches the aircraft to cruise. It flies straight from the aircraft to the first point and on from point to point, 30 m above the tallest roof within 30 m of its path. At each point it passes through the point and then turns on an arc of 250 m radius toward the next, so a plan takes a little longer than the straight legs suggest. The map draws the legs point to point, not the arcs. Taking the controls by hand, C, U, or choosing a route in the route picker ends the plan.

**Loop.** With Loop on and 2 or more points, the aircraft flies one open lap to the first point and then the loop, over and over, until you end the plan.

**A leg that can't be flown.** A leg that leaves the map, or whose roofs are too tall to fly over, is drawn with X marks along it and an X through its end ring. The aircraft flies the plan as far as the point before it, then flies the way back (below). The plan stays on the map, with a notice such as PLAN STOPPED AT 3: NEXT LEG TOO TALL (or OFF THE MAP), and the HUD adds · PLAN STOPPED AT 3. A bad point in the middle of a plan can only be removed by pressing ⌫ back to it. When it is gone, the plan builds again and takes over, flying back to point 3 first.

**The way back.** When a plan that is not a loop ends, the aircraft does not stop. Its path goes on, planned the same way over the roofs, to a route: it joins the route's line and heading, and the route takes over. It joins Scenic or River, whichever it can reach by the shorter planned path; in Simple, only Scenic. You should see PLAN FLOWN: JOINING and the route's name, and the HUD read FLIGHT MODE CRUISE — JOINING and the route's name. The map shows the way back as a thin dashed line with a tick where the route takes over. It is drawn as straight dashes, and the aircraft flies turns.

If no way back can be built, the aircraft circles a loop that stays on the map and shows PLAN FLOWN: CIRCLING — CHOOSE A ROUTE OR PLAN. It keeps circling until you choose a route or a plan. In the last resort the aircraft takes the nearest route and the notice says NO WAY BACK. We have not seen that last case in a run.

Clearing a plan with ⌘⌫ (or with ⌫ down to no points) does not build a way back: the aircraft takes the nearest route, as C does.

A plan ending far from every route flies a long way back; see What it doesn't do yet. Plans are lost when you press Fly on the start screen, unless you save them (next section).

<p align="center"><img src=".github/screenshots/2.0-plan-full-map.png" alt="The full map on Chicago filling the window: a four-point flight plan drawn as numbered rings joined by dashed legs, with Loop on, the notice PLAN SAVED: LOOP ROUND THE LOOP and PAUSED at the top, and at the bottom right a preview of the paused flight under the title FLIGHT PAUSED - CLICK OR ESC TO RETURN." width="720"></p>

### Saved flight plans

⌘S saves the flight plan on the corner map under a name you type (it starts as "Plan 1", the next free number). Return saves, Esc closes the panel. If the name is taken, Return asks before it replaces that plan and Esc goes back to the name. A plan with a leg that cannot be flown is not saved, and the notice names the leg. Saved plans are listed under MY PLANS in the route picker (Shift-C), with their lengths, below the map's routes. Return flies one as it was planned, Loop included, starting from wherever the aircraft is. ⌘Backspace on a saved plan asks, then moves its file to the Trash.

A saved plan is an ordinary route file in `~/Library/Application Support/Gullfire/Plans/<map folder>/`, one file per plan, kept apart for each map by the name of the map's folder. (Plans saved before 2.0 under the map's own name are still listed, and are never changed or moved.) Its waypoints are the plan's points in order, 1 to 10 of them, and `closed` is Loop. The altitude in each waypoint is only a record: the planner works the heights out again when the plan flies. A file you write by hand in that format is listed and flown the same way. A file that does not read as a route of 1 to 10 points is left out of the list. A saved plan can't be edited in place: fly it, change it, and save it again under the same name.

<p align="center"><img src=".github/screenshots/2.0-route-picker-my-plans.png" alt="The route picker open over the flight on Chicago: a filter line, the routes Scenic (selected, 11.0 km) and River (14.0 km), then MY PLANS with Loop round the Loop (15.5 km) and Over the river (4.1 km), and the keys TYPE TO FILTER, CHOOSE, RETURN FLY and ESC CLOSE. The route list is also at the bottom of the window." width="720"></p>

### Flight height and mouse flight

In cruise, T and V raise and lower the autopilot's flight height in 10 m steps, from 60 m below to 120 m above the route's own height. The HUD shows it as HGT +30 M, or HGT 0 M at the route's own height. Lowering is limited by what the aircraft can recover before the roofs and towers ahead. Where a route flies less than 30 m above the roofs, as the loops of endless flight do, the height can only be raised: the aircraft never goes below the route there. Over open ground the full setting is allowed. The height resets to 0 when you change route with C.

When you fly by hand, T and V set a target altitude 10 m above or below the aircraft, or above or below the last target. The aircraft climbs or descends to it. Touching the pitch keys or the mouse drops the target. The HUD shows it as TGT nnnn FT.

J turns mouse flight on and off. Moving the mouse right banks right, and moving it forward, away from you, puts the nose down. The scroll wheel changes throttle. The stick eases back to centre slowly when the mouse stops. Turning mouse flight on switches to manual flight by itself, so Space is not needed first. The pointer is hidden and held while it is on. Esc always gives it back, and so does switching to another window or app. The HUD says MOUSE ON / ESC TO RELEASE, or a small notice does when the HUD is off. Settings (View tab) has Mouse flight sensitivity and Invert pitch.

### Endless flight

Endless flight is an alpha feature. It works, but expect rough edges: a join that is not tidy, and a ride that is not as smooth as we want (see What it doesn't do yet).

U starts endless flight. The aircraft flies loops made from the city's streets, one after another, with no input. It starts from cruise. If you are flying by hand, it switches to cruise first, then climbs over the roofs to join. The next loop is built in the background. The swap comes about a lap after you start it, when the aircraft reaches the end of the stretch it is on. The HUD shows `ENDLESS LOOP n / <street>` and `NEXT LOOP IN m:ss`. Press U again, or C in Advanced, to stop. Choosing a route in the route picker, a flight plan that takes over, or taking the mouse (J, in Advanced) also stops it. Space still switches between manual flight and cruise, and keeps endless flight on. In cruise the height keys do not change the climb-out that follows Space. Entering endless flight is always a climb over the roofs first, then a join. For the first minute after it, the aircraft flies up to 60 m higher than the route and settles down. Since 1.2.1 the climb goes above every roof within reach of a turn before the join. In our test that was about 55 m higher than in 1.2.0, and it takes a little longer.

Without a street graph in the city package, U says so and does nothing else. See Street graph below.

### The map and names

**The corner map.** Tab steps the map in the bottom-right corner. It shows the roads, the water (dotted), the route you are flying (dashed) and the aircraft (a chevron in a ring), from above, north up. The steps are:

1. Off.
2. The whole map.
3. The 5 km around the aircraft. It recentres when the aircraft has gone more than 625 m from its centre.
4. Off again.

**Map sizes.** Shift-Tab steps the map small, big, full, then small again. The flight goes on behind the small and big maps, and you can click and plan on the big one. The full map fills the window over the dimmed flight and pauses it. A preview of the paused flight sits in its bottom-right corner. Click the preview, or press Esc, to go back to the flight with the map at the size it had before. Points you add while it is paused are flown when the flight carries on. Z on the full map chooses whether the flight stays paused after you leave it, and a notice says which. With the map off, Shift-Tab steps small and big only.

Borders are dotted lines on a black casing, so they stand out from the water by their dots and not by colour. They and the map's names follow the label switches (below). On the near map, the places either side of a border are named; on the whole map, town names show at the big and full sizes only, since the small map is too small for them. A map with no borders (`chicago` and `chicagowide` have only Chicago) looks the same with the borders switch on or off.

**The HUD.** The app draws the HUD itself now. With H on, the mode and the where-you-are line are at the top left. Altitude, height, speed, heading and position are in one strip along the bottom. The key list is at the bottom left, and the corner map at the bottom right above the strip. With H off, neither the top-left block nor the strip is shown; notices and the endless line still are.

**The where-you-are line.** It reads `NEAR <STREET>`, then ` / <LANDMARK>` when a landmark is within 400 m, then ` / IN <PLACE>` when the aircraft is in a suburb or town. The map's home city, Chicago on the Chicago maps, is left out. A street counts within 150 m. With no street in range, the line reads `IN <PLACE>`, and with nothing in range there is no line. For example: `NEAR DOBSON ST / IN EVANSTON`.

**Labels.** Five switches, each on or off on its own, kept for each map. They are on the start screen's right column, and in flight L opens the same switches in a panel at the top right (inside the big and full maps, clear of the full map's preview). Tab or the arrows move, Space turns the selected one on or off, and the map and the view change at once; L or Esc closes the panel. A notice says what changed.

<p align="center"><img src=".github/screenshots/2.0-label-panel.png" alt="The label panel open at the top right of the big corner map, in flight over Cook County: five rows, STREETS OFF, LANDMARKS OFF, TOWN NAMES ON (selected, marked with an arrow), NEIGHBOURHOOD NAMES OFF and BORDERS ON, over a map of the county with town names such as Schaumburg, Oak Park and Evanston and dotted borders." width="720"></p>

- **Streets:** street names in the 3D view.
- **Landmarks:** landmark names in the 3D view.
- **Town names:** the towns and suburbs on the map.
- **Neighbourhood names:** neighbourhood names in the 3D view, and the community areas on the Chicago maps' whole map.
- **Borders:** the borders on the map.

A map you haven't opened before starts with town names and borders on and the rest off. In the 3D view the three kinds look different by box, plate, spacing and size, and by brightness, never by colour: landmarks sit in a box on a stem, streets on a black plate in smaller type, and areas in wide-spaced, larger type with no plate. A name is hidden whole when a building is in front of it, and it fades in and out over a quarter of a second. Names on the exclusion list in `Resources/Recipes/recipes.json` are never drawn, and never shown in the where-you-are line.

**Where the names come from.** Two optional files sit in each map's folder: `map.bin` (the roads, by class, for the corner map) and `labels.json` (the names, the places and the borders). The build writes them as its last numbered step. A map without them still flies. Without `labels.json`, turning on Streets or Neighbourhood names says "LABELS: NO STREET NAMES IN THIS MAP" once.

- **Maps built with 1.3.** When such a map opens, still has its `raw` folder and lacks the two files, the app builds them in the background, with no download. The HUD shows ADDING NAMES and a percentage, then NAMES ADDED. That is street and landmark names only: the places, borders and neighbourhood names need two more Overture layers (`division_area`, and `division` for the place points) that 1.3 did not download. Without them the where-you-are line never says `IN <PLACE>`, and the near map has no borders and no names.
- **Without `raw`.** The install leaves `raw` out, so a normal install has none. Settings ▸ Maps then shows `No street names: run Tools/build_city.sh <id> --labels`.
- **The command.** From the project folder, with the id from the table in Bigger maps:

```bash
Tools/build_city.sh chicagocity --labels
```

It works on a map you built before, in `Cities/<folder>` in the project folder, and needs that folder's `raw`. With no `raw` there, it stops and tells you to build the map first, and downloads nothing. If either division layer is missing, it says how big the download is (about 28 MB for the Cook County box, less for the smaller maps) and asks before it downloads. `--yes` skips the question. It then writes `map.bin` and `labels.json` and copies just those two into the installed folder. It does not rebuild or reinstall the map. `chicago` and `chicagowide` get no suburb names or borders even so: their box holds only Chicago.

The app never downloads or builds anything for this except the background build above, which reads only files already on disk.

### The boundary globe

You will only notice the globe near the edge of a map.

It is a half globe of separate round points, with no lines between them, on a lattice every 2° of latitude and longitude, centred on the middle of the map's rectangle at ground level. A point is faint when it is about one radius of the globe from you and fully lit at about half a radius, so the points fade in as you near the edge and fade out as you back away. Buildings hide the points behind them.

The radius is the rectangle's half-diagonal, so every corner of the map is inside it at ground level, but never less than 1,875 m, so a tiny map can't be climbed out of. That gives Chicago about 4.8 km, Citywide about 27.6 km and Cook County about 49.4 km. It is the same for every map, converted maps included.

The globe is on by default and is one setting for all maps, kept between launches. Turn it off or on with Settings ▸ View, "Show the boundary globe", or View ▸ Show or Hide Boundary Globe. There is no key for it.

The globe is visual only. The aircraft still turns back at the map's rectangle, as before, and with the HUD on it still shows BOUNDARY / RETURNING, whether the globe is on or off.

Overhead, the lattice crowds into rings, and on the biggest maps the lowest ring can float above the edge of the drawn city (see What it doesn't do yet).

<p align="center"><img src=".github/screenshots/2.0-boundary-globe-chicago.png" alt="A flight near the north edge of the Chicago map, looking north: rows of separate round points of the boundary globe fill the sky above the wireframe buildings, which run to the horizon." width="720"></p>
<p align="center"><img src=".github/screenshots/2.0-settings-view-light.png" alt="Settings on the View tab in light appearance: Palette and Resolution, Show key commands on, Show the boundary globe on with the line Points on a globe around the map, shown as you near its edge. The edge itself turns you back either way, and the Mouse flight settings." width="300"> <img src=".github/screenshots/2.0-settings-view-dark.png" alt="The same View tab of Settings in dark appearance, with the same settings." width="300"></p>

### About and the credit line

**Gullfire > About Gullfire** opens the About window. It shows the version and the build number, and the map credit once a city is loaded. It follows the light or dark appearance of your Mac.

<p align="center"><img src=".github/screenshots/2.0-about-light.png" alt="The About window in light appearance: the publisher mark, the Gullfire icon, Version 2.0.0 (10), the tagline, the shelf line, the OpenStreetMap and Overture credit, the N©! line and the public-domain line." width="300"> <img src=".github/screenshots/2.0-about-dark.png" alt="The About window in dark appearance, with the same lines." width="300"></p>

### Getting a city

Run this one command from the project folder:

```bash
Tools/build_chicago.sh
```

It needs the network once, to download the map data, plus uv and Xcode 27. Later runs keep the download. It runs eight numbered steps and prints each one with its time. It fetches the Overture and OpenStreetMap data, including the `division_area` and `division` layers that the place and neighbourhood names need, and packs the city package. It writes the Scenic and River routes, then the street routes for seeds 1 to 6 (kept as files; the app does not fly them), then the street graph. Next it marks which of those streets can start a loop, then writes the names (`map.bin` and `labels.json`). Last it installs the package where Gullfire looks for it.

The next paragraph gives timings and sizes from before the names step and the two division layers were added. They are 1.3 figures. The names step took about 1 second on Chicago and 11 seconds on Cook County in our test; we have not re-measured the whole build.

On one Mac (Apple silicon, macOS 27, the earlier Overture release 2026-10-21.0), the first run from an empty `Cities` folder took about 50 seconds. The fetch step, which includes the download, took 17 seconds of that; packing took 14 seconds; the street routes took 17 seconds. Later runs, with the data already downloaded, took about 20 seconds. The package is about 41 MB. The `raw` folder beside it holds the downloaded input, 56 MB. The app does not need it, and the install leaves it out, but the street-route tool reads it, so keep it in `Cities/Chicago` if you want more routes.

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

Chicago is the small one. Three bigger maps are built the same way, by one command each, and Gullfire lists whatever you have built in the start screen's map field, which opens at launch (and from Flight ▸ Start Screen…, or ⌘O). Under the field, a line gives the map's area and says when it is a piece of a bigger one, and names the map's folder when that differs from the map's own name. Two maps with the same name, such as two converted game maps, are both listed and kept apart. A map converted from a game or a model sits at a made-up position, so it is never called a piece of another map. No map ships with the app. Each is a recipe you run once. Use the id in the first column:

```bash
Tools/build_city.sh chicagowide
```

| Id | Map | Area | Download | Disk | Memory to build | Build time (estimate) |
|---|---|---|---|---|---|---|
| `chicago` | Loop, River North & Streeterville | 45 km² | 130 MB | 0.3 GB | 8 GB | about 3 minutes (50 seconds measured) |
| `chicagowide` | Downtown & Surrounding Neighborhoods | 85 km² | 125 MB | 0.5 GB | 8 GB | about 5 minutes (1 minute 22 seconds measured, download included) |
| `chicagocity` | Citywide & Inner Suburbs | 1,499 km² | 1.4 GB | 4.4 GB | 16 GB | about 15 minutes (6 minutes 36 seconds measured, data already downloaded) |
| `cookcounty` | Cook County & Surrounding Area | 4,777 km² | 2.6 GB | 9.5 GB | 16 GB | about 40 minutes (22 minutes 47 seconds measured, data already downloaded) |

The memory and disk columns are estimates with a margin. The times were measured on one Mac, so a Mac with fewer cores will take longer, and the downloads depend on your connection.  The longest step on the big maps is marking which streets can start a loop, which uses every core, so it takes longer on a Mac with fewer. The build downloads Overture release 2026-11-18.0, the one named in `Resources/Recipes/recipes.json`. The times and sizes above were measured with the earlier release, 2026-10-21.0, and have not been measured again. Overture keeps only its last few releases, so it will drop that one in time. Then the script stops before downloading and says so; `--overture-release latest` builds from the newest release, which we have not tested. The Cook County box is its bounding rectangle, so it takes in parts of the neighbouring counties. Citywide includes inner suburbs such as Oak Park and Cicero; Evanston is just outside it.

<p align="center"><img src=".github/screenshots/2.0-flight-cook.png" alt="Gullfire over Evanston on the Cook County map, flying south at about 130 m over rows of small buildings with street names on the ground, and the line NEAR HAMILTON ST / IN EVANSTON at the top left. The corner map at the bottom right shows the 5 km around the aircraft, with the dotted border between EVANSTON and CHICAGO." width="720"></p>

**Names for these maps.** The build now also downloads two small Overture layers, `division_area` and `division`, and writes `map.bin` and `labels.json` (see The map and names). Together they add about 28 MB to the download on Cook County, less on the smaller maps; the table's Download column is the 1.3 figure and does not include them. For a map you built with 1.3, run `Tools/build_city.sh <id> --labels`: it downloads only the missing layers, after asking, and does not rebuild the map.

**Only one Mac has built these.** Every figure above comes from one 48 GB, 14-core Mac. Before it downloads anything, the script checks this Mac's memory and free disk against the map's needs and stops, with nothing downloaded, if either is short; `--force` overrides it. Settings ▸ Maps lists what you have built and the sizes this Mac can build, with the command to copy. The app never downloads anything, and builds nothing but the names (see The map and names).

**Flying them.** The three biggest maps draw only what is within 5 km of the aircraft, with a fade at the edge, so a skyline more than 5 km away is not drawn. On that same Mac the windowed footprint peaked at 525 MB on Cook County and 754 MB on Citywide over an hour of endless flight (about 90 km flown); Citywide took about 58 frames a second in a short attended run. Slower Macs have not been tried. Those are 1.3 figures. 1.4 draws lines in a way that lowers the graphics driver's memory: in the same one-hour flight over Citywide, run offscreen, the peak went from 922 MB to 758 MB. We have not repeated the windowed hour.

### New York City, 1976

One more map is built on your Mac by a recipe: lower and midtown Manhattan, drawn with the buildings that stood in late 1976. It is not the 1976 city and it is not exact. It is built from today's footprints, filtered to 1976 and corrected by hand. Gullfire lists it as "NYC 1976 (approximate)", and its folder is "New York 1976".

<p align="center"><img src=".github/screenshots/2.0-nyc1976-flight.png" alt="A flight over lower Manhattan on the NYC 1976 map, looking west at about 170 m: the two towers of the World Trade Center stand above the skyline, with landmark names such as 1 World Trade Center, One Chase Manhattan Plaza, the Woolworth Building and the Municipal Building in boxes, and the river and the dark far shore beyond." width="720"></p>

```bash
Tools/build_city.sh nyc1976
```

It takes the same steps as the other maps: the preflight, a question before anything downloads, and the install into `~/Library/Application Support/Gullfire/Cities/New York 1976`. The options are the same too, except that `--labels` and `--overture-release` do not apply. The recipe picks the Overture release itself: the newest one at or after 2026-11-18.0. The preflight says the map needs 8 GB of memory and 2 GB of free disk. Settings ▸ Maps lists it with that command to copy.

The builder can also be run on its own. It asks before it fetches, builds into `Cities/NewYork1976/build` in the project folder, never installs, and prints the copy step:

```bash
uv run --with overturemaps --with numpy --with shapely python -I Tools/build_nyc1976.py
```

`--from <folder>` builds from inputs already on disk, with no network. The folder holds `buildings.geojson`, `historical/historical_footprints.geojson`, `segment.geojsonl` and `water.geojsonl`. `--keep-inputs` keeps the fetched inputs after a good build, for `--from`. A failed build always keeps them.

**What it downloads.** On one Mac, NYC Open Data's building footprints came to about 14 MB (13,926,215 bytes). The City's historical footprints came to about 1.4 MB (1,427,444 bytes). Overture's roads and water came to about 34 MB and 2.4 MB of results. Overture moves more than that over the network, because it reads parts of larger files, and we have not measured it.

**How long, and how big.** The build after the download took about 1 minute (33 to 71 seconds in our runs). A whole fresh run took about 7 minutes. On that run the City's server answered "service unavailable" 11 times, and waiting it out took about 2 of those minutes. The builder tries each request up to 6 times, waiting 5 to 60 seconds between tries. The package is about 48 MB without `raw/` (87 MB with it). The build peaked at about 0.6 GB of memory. These figures come from one Mac.

**Why it is repeatable, and what can change.** The recipe carries a list of the buildings that stood in late 1976: City ids, each checked by its footprint's centroid and area (within 2 m and within 2 %). It also carries a corrections file and seven hand-made outlines. Today's City data changes, so each build writes a drift report and a receipt beside the map, saying what is different from the data the reference build used. A build stops only when a listed building can't be found in either City layer. It then exits with 4 and builds nothing.

The builder's exit codes: 0 built and accepted, 1 a step failed or the result was not accepted (an earlier good build is kept as "New York 1976.previous"), 2 usage, 4 as above.

**What it checks before it keeps a build.** The map has between 19,970 and 20,372 buildings (the reference build has 20,171). All 42 landmark names are there. The Scenic and River routes are built, and River stays at least 600 m inside the map's edge. A build that fails any of these stays where it was made, and nothing is moved into place.

**Limits.**

- Present-day footprints can carry an earlier recorded year, so some later buildings may remain.
- Shorter later buildings, and alterations, can pass the screen.
- Today's buildings with no recorded year are shown up to 60 ft (18 m). The taller ones were checked by hand, and those left undecided were kept or left out by an estimate from their City id.
- Some sites were redeveloped after 1976 and are empty, because the earlier buildings could not be reconstructed.
- Some roof heights are estimates, from comparable buildings, block medians and period floor counts. A footprint with no measured roof is drawn 6 m high.
- The Pan Am Building is an estimated octagon.
- One estimated block stands for the earlier buildings on the Swiss Bank Tower's site.
- The North Tower has no mast. It came later.
- 4 World Trade Center is shown as built, though it was completed in 1977.
- The streets and the water are today's. There is no 1976 West Side Highway, no piers and no rail yards. Battery Park City's shoreline is today's.
- No rail lines are drawn.
- Buildings cover Manhattan only. The land across the rivers is drawn dark, with no roads on it, and the bridges are kept to the far shore.

**Sources.** The buildings come from NYC Open Data's Building Footprints and Historical Building Footprints. The roads and the water come from Overture. The five World Trade Center outlines come from OpenHistoricalMap. See Credits and thanks. The files the recipe is made of are described in [Tools/recipes/nyc1976/README.md](Tools/recipes/nyc1976/README.md).

### Maps from your own data

The map converter, `Tools/convert_city.py`, makes a map from data that is not an Overture download: GeoJSON files, such as a city's public GIS layers or OpenStreetMap data converted with the included helper, or 3D models in OBJ or glTF form, such as a city exported from a game you own. It writes the map's `raw/` folder and checks it, and the same build steps as the maps above then make the package. It is code only: no map data comes with it, and it fetches nothing unless you run one of its helpers that download.

Try it first on the made-up town it can generate, which needs no data and no licence. This writes the town into `/tmp/town`, then converts, checks and builds it:

```bash
python3 -I Tools/mapgen/examples/make_town.py /tmp/town
```

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/town/town.json --out /tmp/town/out --build
```

Then copy `/tmp/town/out/Town`, without its `raw/` folder, into `~/Library/Application Support/Gullfire/Cities/`. It needs Xcode 27 (for its Swift toolchain) and `uv`.

- [Tools/mapgen/GUIDE.md](Tools/mapgen/GUIDE.md) walks through a map from public GIS data and a map from 3D models or a game's files, step by step.
- [Tools/mapgen/README.md](Tools/mapgen/README.md) is the reference: the commands, the city config, each adapter, validation and the limits.
- [Tools/mapgen/EXTRACTING.md](Tools/mapgen/EXTRACTING.md) covers getting a city out of a game you own.

A map you make is yours to handle under the terms of the sources you used. Whether you may use a source, and whether you may share what you make from it, is your decision. The converter records the sources and licences it finds in the map, and refuses a dataset with no stated licence unless you allow it on purpose.

### Street routes

The app no longer flies street routes: it loads Scenic and River only, so the C and Shift-C lists show those two. The files stay, and `Tools/make_street_routes.py` still writes more for anyone who wants them, each a low loop along the city's straight streets (`--help` lists the settings):

```bash
uv run --with numpy --with shapely Tools/make_street_routes.py Cities/Chicago --seeds 7 8
```

### Street graph

A city package can carry an optional file, `streets.json`. It lists the open straight street stretches already checked clear at 15 m, with their names and class. Endless flight needs it. `Tools/build_chicago.sh` writes it with the other package files. A package without it flies exactly as before. The app never reads the raw map files.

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

**Size.** The street loops of endless flight leave about 6 m either side of each street's centre line, about 12 m in all. An aircraft with a wider span still flies, but its wingtips can pass through the buildings on those loops. The example's 10 m fits.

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
- the route file format (`routes/*.json`, which saved plans in `Plans/` use too);
- the arguments of `Tools/fetch_city.py`, `gullfire-pack` and `gullfire-render`;
- the minimum system, macOS 27 on Apple silicon;
- the documented behaviour that the app never uses the network.

## Privacy

Gullfire collects and sends nothing. See [PRIVACY.md](PRIVACY.md).

## How to help

If you have a game controller, telling us whether it works would help more than anything else. Please open an issue with the controller's name and what happened. We don't take pull requests, so an issue is the way in. We'd rather know.

If a flight does something odd, an issue with the city, the route and what you saw is the most useful report.

## Credits and thanks

- Map data comes from OpenStreetMap and Overture Maps: © OpenStreetMap contributors, Overture Maps Foundation. The data is under the Open Database Licence (ODbL) 1.0, through OpenStreetMap, Microsoft ML Buildings and TomTom as Overture supplies them. Building heights include USGS Lidar data; the [USGS 3D Elevation Program page](https://www.usgs.gov/3d-elevation-program) says its products are free of charge and without use restrictions, and does not call the data public domain. A map you build is a copy of that data, so anyone who shares it must keep this credit and the ODbL terms. The map data is not in this repository, and this repository does not license it. The exceptions are the NYC 1976 recipe's files in `Tools/recipes/nyc1976/`, which keep their sources' terms (next bullet): the land mask, `land_mask.geojson`, is offered under the ODbL 1.0; the building list's centroids and areas come from NYC Open Data; and the seven outlines in `geometry/` come from OpenHistoricalMap (CC0 1.0) or are hand-made estimates. Everything else here stays under the Unlicense. The build writes the credit line into the city package, and the About window shows it.
- The NYC 1976 map adds more sources. Buildings: NYC Open Data · Office of Technology and Innovation (OTI) · Building Footprints and Historical Building Footprints, under the [NYC Open Data Terms of Use](https://data.cityofnewyork.us/stories/s/Terms-of-Use/k9k7-3cje), provided without warranty. Roads and water: © OpenStreetMap contributors, Overture Maps Foundation, with the roads also from TomTom, under the [ODbL 1.0](https://opendatacommons.org/licenses/odbl/1-0/) ([Overture's attribution page](https://docs.overturemaps.org/attribution/)). The five World Trade Center outlines: "Map data courtesy of OpenHistoricalMap, in the public domain unless otherwise noted". Those five are CC0 1.0 ([OpenHistoricalMap copyright](https://www.openhistoricalmap.org/copyright)). `Tools/recipes/nyc1976/land_mask.geojson` is made from Overture water (ODbL 1.0) and the City's footprints. The centroids and areas in the building list (`roster.tsv`) come from NYC Open Data. The per-building corrections cite their own sources in `corrections.json`.
- Inspired by the wireframe navigation-computer sequence in *Escape from New York* (1981).
- This app was written mostly with Claude, with some consulting from ChatGPT and occasional help from Gemini or an on-device Qwen model. No Grok was used.
- Erik Satie's *Gymnopédie No. 1* is a MIDI file from the [Mutopia Project](https://www.mutopiaproject.org/cgibin/piece-info.cgi?id=37). The Mutopia page says "Copyright: Public Domain" and "CC: No rights reserved".

## Licence

N©! Big Shame Software 2026. Public domain, via [the Unlicense](LICENSE).

a Big Shame Software app
