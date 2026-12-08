# Getting a city out of an old 3D game's files

This guide is a method for producing the two inputs the Gullfire map converter accepts from a game's files: an OBJ file of buildings and a GeoJSON file of roads. It describes patterns that tend to show up in the level files of older 3D games, many of them made for consoles. It is not a recipe for one game, and it will not hand you working code. For what happens after you have the files, see [GUIDE.md](GUIDE.md), section C. For every config key, see [README.md](README.md).

**Private use.** We suggest you keep what you make for your own use. Each reader makes maps from their own copy of a game's files, and that is the case this guide has in mind. We aren't lawyers, and this isn't legal advice. What you do with your own files is your business, not ours. If you are unsure where you stand, check the game's terms and the law where you live.

Which section to read:

- A: limits. Read this before you spend any time.
- B: find the city on the disc or install.
- C: read the level file's container.
- D: find the geometry.
- E: place each mesh in the world.
- F: units and axes.
- G: filter before converting.
- H: roads, water and bridges from the game's own data: traffic paths, tile grids and placed road pieces.
- I: pictures as checks.
- J: names.
- K: convert.
- L: what to expect.
- M: a checklist.

## A. Before you start

Limits first, so you can decide whether this is worth your time.

- **The converter never reads game files.** It reads OBJ and glTF, plus GeoJSON for roads and water. This guide is about producing those yourself.
- **Your decision, under the game's terms.** Whether you may use a game's data, and whether you may share a map made from it, is for you to read and decide. The converter does not check it. See [GUIDE.md](GUIDE.md), section F. This is not legal advice.
- **Protection is out of scope.** This guide does not cover breaking copy protection or encryption. If the files you need are protected, this method does not apply to them.
- **Expect days of work, possibly weeks.** Most of the work is reading bytes and testing guesses. The first picture that looks like a city is a long way in.
- **Python's standard library is enough for the extraction.** Sections B to J can be done with `python3` and no packages. Run your scripts with `python3 -I`. The converter in section K needs what [GUIDE.md](GUIDE.md) lists: the Swift toolchain and `uv`.
- **Never run anything from the game files.** Do not run an installer, an executable or an emulator on them as part of this work. Read the files as data.
- **Keep two folders.** Put extracted game files in one folder and your scripts and results in another. Keep the extracted folder out of version control. Treat it as read-only.
- **Not every game has a usable city.** Some games hold only small, separate levels. Some have no street names (section J). Some have roads only as part of the ground model.

What you get at the end is a map of buildings and, if the game has traffic, some roads. Roof shapes, terrain and textures are lost (see [GUIDE.md](GUIDE.md), "What is lost").

## B. Find the city

1. List the disc image or the install folder. Use a tool that reads the file system and prints names and sizes. You should see a folder of level files, often with a numbered or short name for each.
2. Sort the level files by size. A city level is usually one of the largest, because it holds a lot of geometry.
3. Look for text files beside each level file: object lists, class definitions or script data. Search them for names such as cars, taxis, traffic lights, street lights, phone boxes, hydrants, shop signs. A level with many of these is a street level. A level with desks, pipes or crates is an interior.
4. Pick one or two candidate levels. Write down which file you chose and why.

Two levels can be the same district dressed for different missions. They share most of their buildings and differ in props and in a few added structures. Compare the placements (section E) of the two. If most positions recur exactly, the levels are one district, and you can merge them into a fuller map (section G).

If you find no level that fits, stop here. Not every game has a city you can use.

## C. Read the container

A level file is a container with a fixed layout. You are looking for structure, not content yet.

1. Open the file in a hex viewer, or print the first 64 bytes in a script. Look for a short text tag at the start: a format name and version.
2. Look at the next few 32-bit little-endian numbers. A header often holds sizes. A common shape is a fixed-size header, then two or more sections, each with its size stored in the header.
3. Test the guess: the header size plus the section sizes must equal the file size exactly. If they do, you have the layout of the container. If they miss by a little, check for padding to a block boundary.
4. Look for tables of fixed-size records. The sign is a run of bytes that repeats with the same stride: the same constants at the same distance, and a counter that steps by one. Work out the stride by measuring the distance between repeats.
5. Look at ids. A common pattern is an id with the top bit set (for example `0x80000001`, then `0x80000002`). The top bit marks "this is a reference to a table entry, not a size or a count". Sequential ids tell you a table is nearby.
6. Look for "count, then records" blocks: a number followed by exactly that many records. Check that the next block starts where the last record ends.

How to prove a table guess:

- The offsets chain. Each record or section begins where the previous one ends.
- The sums match. The sizes add up to the file size, or the record count times the stride equals the block size.
- The same layout reproduces on a second level file from the same game, found by a signature and not by a fixed offset. If the offsets differ between levels, find each table by its signature (a constant, a marker or a run of ids), not by a number copied from the first level.

Do not trust a table's meaning until you have seen a use for it. A table of sequential ids with a stride can look like object placement and turn out to be a texture table. Check the meaning with a second source, such as a picture (section I).

### Nested archives

A big streamed city is often not one level file. It is an archive of archives: an entry's data can itself be a container.

1. For each entry, look at the first bytes of its data. If they start with the same tag as the outer container, the entry is an archive. Open it the same way, and keep walking until no entry starts with a container tag.
2. Header flag bytes may give the width of each field in the entry table: how many bytes an offset takes, how many a size takes, whether offsets are stored shifted (in units of a block, not bytes), and how wide a name is. Try each reading the flags allow.
3. Prove the reading with the sum test. The header's tags, plus the entry count times the entry size, must equal the table's size, for every archive in the file. One wrong width breaks the sum, and a right one makes it hold in all of them.
4. A second kind of archive in the same file may add a field, or drop the names. The same sum test finds the difference: the sum misses by exactly the size of the missing or added field.

How to check: print one line per archive with its entry count, entry size and whether the sum holds. Every line must say yes. Then add up the sizes of the entries of each archive: the last entry must end where the archive ends.

### Compressed entries

Entries may be compressed. The sign is a short constant signature at the start of every entry, the same bytes each time, often followed by the unpacked size.

- Plain compression schemes are well documented. Find the one that matches the signature, and write a decoder. Decoding a plain compression scheme isn't breaking protection. If an entry is encrypted, signed or tied to the disc or console, this guide doesn't cover it (section A).
- How to check: every entry must unpack to exactly the size its header states. Count the entries that do, and the count must equal the number of entries. Even one miss means the decoder is wrong, not that the entry is odd.

### Generic object files

Many games store entities, layers and lists in one generic format. It is often a binary form of XML: a string table, then node records in tree order, then name and value pairs, with every value stored as text (a number is the characters of the number).

1. Decode the format once, for the whole format, not for one file.
2. Check it on every object: every byte must be accounted for, with nothing left over after the last node. Count the files that decode with no bytes left. It must be all of them.
3. Then search the decoded trees by tag and attribute name instead of hunting for tables in raw bytes. Names that mean a list of instances, a location, an orientation, a layer, or "switched on" are the kind to try. Section E uses them.

How to check: print one tree as indented text and read it. It should look like a list of things with positions, not noise.

## D. Find the geometry

Consoles of a certain era often stored geometry as triangle strips, laid out the way their graphics hardware wanted to read them: streams of vertex data ready to hand over. With games made for such hardware it is probably possible to find the vertices and rebuild the triangles, whatever the engine. Look for the following, in this order.

1. **Vertex streams.** Look for runs of three 32-bit floats that fall in a plausible range, usually hundreds to thousands of units, followed by a fourth word. Plot or print a few. If the numbers form a box or a flat plane, you have found a mesh.
2. **Headers in front of a run.** Data meant for the graphics hardware often sits behind a small header or command word that says how many vertices follow. Test whether some field of that word equals the number of vertices in the run. If several records share the same header words, that header is a pattern you can scan for.
3. **Per-vertex flag words.** The fourth word of each vertex is often a flag. One bit might mean "start a new strip here". Compare the flag values across a mesh. Two values that differ by a single bit are a good sign.
4. **Triangle strips.** The vertices are in strip order: each new vertex makes a triangle with the previous two. The winding alternates from one triangle to the next. Where the flag marks a new strip, drop the triangle that would join two strips, and start the alternation again. If the faces appear inside-out in your viewer, the parity is off by one.
5. **UV streams.** Texture coordinates often sit just before the positions, as pairs of floats or integers, one pair per vertex. You do not need them for the converter, since textures are lost. They are a check that you have the vertex count right: the UV count must equal the position count.
6. **Mesh-start markers.** A level holds many meshes. Look for a short, repeated triple of words, with an id that counts up by one each time. Everything up to the next marker belongs to one mesh. Chunks with another header inside a mesh are usually material or texture groups. Group the batches by marker.

How to check a mesh: write a small OBJ with one mesh, open it in a 3D viewer, and look. A building should look like a box with detail. A face soup that spreads everywhere means the strip logic or the vertex count is wrong.

Rules of thumb:

- Per-batch coordinates are in the mesh's own space, around its own centre. They are not world positions yet (section E).
- Values of 1 or less, in a stream with larger values, are probably normals, not positions.
- If your walk over the data covers only about half of it, say so in your notes, and look at what the rest holds before you trust the result.

### Collision meshes as the source

Some engines keep a separate collision mesh for each building model, in a documented file layout. Layouts of that kind usually have a header, sections, and tables that fix up pointers. With a game that uses such an engine, the collision meshes are probably readable, and for Gullfire they can be a better source than the render meshes:

- they are complete, with no streams to reassemble;
- they are often already in metres;
- they are often made of simple convex pieces and boxes, and each piece becomes a building part directly.

Read the layout from the engine's documentation, not by guessing. Find each section by its header, and apply the fix-up tables to find where the vertex and index arrays start.

How to check: the file stores a bounding box for each shape. Compute the box from the vertices you read and compare it with the stored box. They must match, for every shape. Then write a few models as OBJ and look at them in a viewer: a tower should look like a tower.

## E. Place it

Meshes in these files are stored around their own centre. If you write them out as they are, every building lands on the origin, and the top-down picture (section I) is one dense blob. That is the sign you have skipped this step.

The placement lives in a separate table. Look for a **scene-graph table**: records of a fixed size, each holding:

- a position (three floats);
- a rotation, often a quaternion of four floats;
- a mesh id, with the top-bit flag from section C;
- often a bounding box at the end: a minimum and a maximum.

Steps:

1. Scan the whole geometry section for records with this shape. Find the table by its signature (a quaternion that is unit length, a mesh id in range, repeated constants), not by an offset.
2. Read each record. The mesh id says which mesh; the position and rotation say where.
3. Check the rotations. In a city they are usually a pure yaw: a turn about the vertical axis. Most records are the identity, some are 90 or 180 degrees, and a few may be other angles. A rotation that is not a pure yaw is a sign you have read the wrong table.
4. Place each mesh: rotate its vertices by the record's rotation, then add the record's position.
5. Meshes can be **instanced**: more than one record may point at the same mesh. Write one copy per record.

How to verify. Look for a **bounding-box table**, one box per placed node, kept in a separate array. Compute the box of each placed mesh and compare. For a node turned 90 degrees, the half-extents in X and Z swap. If your boxes match the table, your placement is right. If they match for the identity nodes and not for the turned ones, the rotation sign or order is wrong.

Two cautions:

- The sign of a turn for odd angles is hard to check. If a level has only multiples of 90 degrees, the question does not arise. If there is no bounding-box table to check against, use the overlap test below.
- A second table of mesh references may disagree with the nodes' own ids for some nodes. Check both against the bounding boxes before you trust a building's shape.

**Props.** Many games also keep a second list of entities: lamps, cars, signs, each with a name, a position and a mesh reference. This path is less reliable. Mesh references are sometimes misaligned (a street lamp that maps to a mesh the size of a house), and many entities are spawned at run time with no geometry in the file. For a city of buildings, use the scene-graph nodes and leave the props out. Entities are still useful for finding named things (section J).

### Instance lists and archetypes

Placement may be split in two. A layer lists groups. Each group names an archetype (which model to use) and holds an instance list: one record per instance, with a position and a rotation. A per-building file may be only an archetype (which model, which collision mesh) and carry no position at all. Then the position is in the layer's instance list, and you join the two by the archetype's name.

How to check: count the instances you placed, and compare it with the sum of the instance lists' lengths. Every archetype that an instance names must exist. Count the ones that do not: it should be zero, or you can say why.

### The yaw sign without a bounding-box table

When there is no table of boxes to compare with (see "How to verify" above), test the sign of the turn by overlap:

1. Place every instance with +yaw. Rasterise the footprints on a grid of 2 m cells, and count the cells that more than one footprint covers.
2. Do it again with -yaw.
3. Compare the shared-cell shares. The right sign leaves neighbouring buildings almost unshared.

Mirroring a model's own local axis is a separate and weaker signal: try it too, but trust the yaw test first.

How to check: print the two shares. The right sign gives a clearly lower one, often by a large factor. If the two are close, the test tells you nothing, and you need another check (a picture, section I).

### Layers that are switched off

Layers can be switched off by default: a flag on the layer says whether it is active. Destroyed, burning and mission-only states of buildings are often layers like this. Leave them out unless you want them.

Decide which state of the city the map should show. The choice changes the building count, so write it down.

How to check: print each layer's name, its flag and its instance count. The sum of the counts of the layers you kept must equal the instances you placed.

## F. Units and axes

**Scale.** Find an object of known size and measure it in the file's units: a fire hydrant, a door, a car, a phone box. Divide the real size by the measured size. For example, if a door about 2 m tall measures 200 units, one unit is a centimetre, and `mesh.scale` is `0.01`. Check the result against a second object. A building of 3,000 units is then 30 m, which suits a mid-rise block.

**Axes.** Games do not agree on which way is up.

- Many put Y down: negative Y is up, and building bases sit at Y of about 0. Check this on a tall building. If its roof has the lower Y value, Y is down.
- The converter, with `"up": "y"`, takes east as +x, up as +y and north as -z. See [README.md](README.md), "The mesh block".
- To convert a Y-down world, write each vertex as `(x, -y, -z)`. Up becomes +y. The game's +Z then ends up as north.

Check the direction against a picture. Draw the top-down image (section I) and compare it with whatever you know of the place: a river, a park, a landmark. If the map is a mirror image, set `"mirror": true` in the config, or flip one axis in your writer. Do not guess. Change one thing and look again.

**Handedness from traffic lanes.** Overlap cannot tell whether the whole map is mirrored: a mirrored city has no more overlap than the real one. When there is no place you know to compare with, use the traffic data, if the game has it with the lanes of a road stored in the order of travel.

1. Take the straight stretches of road, each with its two lanes.
2. For each lane, work out which side of the road's centre it lies on, looking along its direction of travel, under your axes.
3. Count the lanes that keep right and the lanes that keep left.

If most keep right, your reading matches a country that drives on the right. If most keep left, it matches one that drives on the left. Then use what you know of the game's setting: if it is a right-hand-traffic country and your lanes keep left, the map is mirrored.

How to check: print the two counts. A clear majority one way means the test works. A split near half means the lanes are not in travel order, or the stretches are not straight, and the test says nothing. Set `"mirror": true` only after this or a picture of a known place agrees.

**Ground at several heights.** A city can stand on terraces or islands at different heights. Gullfire's ground is flat, with one `ground` for the whole map. You have two choices:

- lower each instance by the base height of its own district, so every building stands on the same flat ground; or
- split the districts into separate maps.

Write down which you chose. How to check: after lowering, print the lowest point of each district. They must all be about 0 (or about the `ground` value you set in section K). If one district's lowest point is far above or below, it still has its own height.

## G. Filter before converting

The converter makes a building out of every object it is given. A game level holds roads, ground plates, sky and props, and each would become a wide, flat or floating "building". Filter them out when you write the OBJ.

| Drop | Why | Rule to try |
|---|---|---|
| Props (entities) | Not buildings. | Keep the scene-graph nodes only. |
| Thin slabs | Roads and ground plates are wide and flat. | Vertical extent under 3 m, and its top near the ground (see below). |
| Floating objects | Sky cards, ships and signs hang high above the ground. | Lowest point above 100 m. |
| Sky boxes and bounds | Far larger than the city. | Extent above 400 m, in any direction. |
| Duplicates | Two levels of one district share most buildings. | Same rounded world bounding box. |

Those numbers are starting points, not rules. Another game has other sizes. Print the per-object extents, sort them, and look at what each cut removes before you settle on a number.

**Thin plates that hold things up.** The thin-slab rule on its own also removes raised decks and plaza plates that towers stand on. The towers then look as if they float, and the floating rule drops them too. Drop a thin slab only if its top is near the ground: try 5 m. A raised plate that you keep, as one object, becomes a plinth: the converter fills a one-piece object down to the ground, so it is solid from the ground up. A side effect: raised road decks that you keep become solid walls, so check for long thin walls in the picture.

How to check: count the objects the slab rule drops with and without the height test. Look at the ones the test now keeps, in a picture (section I). Each should be a plate under a building. Then count the floating objects the rule drops: the number should fall.

To remove duplicates when you merge two levels:

1. Compute each kept object's world bounding box (minimum and maximum on all three axes).
2. Round every value to a coarse step, for example 10 game units.
3. Use the rounded values as a key. Keep the first object with each key and drop later ones.

Take the larger level first, then add the other level's extras. Count the objects the key drops, and write the number down.

Write the result as one OBJ with one `o` line per object. Name each object so you can trace it back to its level and node. After the conversion, the name is in each building's `mesh_object` property.

## H. Roads from the game itself

The converter does not take roads from meshes. A game with car traffic often stores the cars' paths as data, and you can turn those into a road layer. These are traffic routes, not every street. A street with no traffic has no path. If the game has no traffic paths, see "Roads from a tile grid" below.

What the data looks like:

- In the script or object definitions, a traffic path is a list of node numbers, with fields named something like "node 0", "node 1" and a node count. A straight line may have only a start node and an end node.
- Those numbers are not positions. They index a table of AI or waypoint tags, usually 1-based.
- Each tag is a small fixed-size record: a position (x, y, z), a link, a script id and a radius. Many tags are not on roads. Some are spawn points or fly points.
- A spline's list may repeat its first and last node as padding. Drop the repeats.

How to find the tag table:

A note first. Steps 1 and 2 are hypothetical: they describe what someone could do, not something this guide asks you to do. Looking inside a game's program might break the game's terms. We aren't lawyers, so check your own situation. Steps 3 and 4 need only the level file, and you can start there.

1. A program of this kind might have script functions of its own, such as a "get tag position" function that scripts call. One way someone could find it is to look for the function's name as a string in the executable.
2. The code that refers to that string might lead to the function's code. That code could show how a tag number turns into an address: a base pointer plus the index times the record size.
3. Find the table in the level file by a signature: a run of records with the same stride, a 1.0 in the fourth word and a radius that is mostly the same number. Do not rely on a loader's pointer fix-ups.
4. Check it by drawing. Plot every path over the city (section I). They should run along the gaps between buildings.

Things you will meet:

- **Lane pairs.** Paths come in pairs, one for each direction. Unless you merge them, they become two parallel road lines. The converter accepts that.
- **Several heights.** Paths sit at a few distinct heights: an elevated road, the street, and below. Use the height to set a road class. For example, paths whose mean height is well above ground might become `motorway`, and the rest `primary`. Keep the Y-down rule from section F in mind when you compare.
- **Duplicates.** Two levels of one district hold the same paths. Remove a path that repeats another, forwards or backwards.
- **Not every road.** Perimeter roads and side streets may have no path. Add them by hand as GeoJSON if you want them (see [GUIDE.md](GUIDE.md), section C, step 8).

Write each path as a GeoJSON LineString in local metres: east is x divided by the scale, and north is the game's Z, divided by the same number. Give it a `class` property. The config maps that property to the road class (section K).

### Roads from a tile grid

Some games have no traffic paths to use. A city may be laid out on a tile grid instead: records of column, row and tile code, over a fixed cell size, with a grid origin and a rotation (the grid may be turned to the compass).

If you can decode the tile codes, use them. If you cannot, separate road tiles from lot tiles by a statistic: a lot tile's centre is often inside a building footprint, and a road tile's centre never is. Count, for each tile code, how many of its cells have their centre inside a footprint. Codes with a high share are lots. Codes with none are roads.

Then:

1. Rasterise the road cells.
2. Thin them to a skeleton one pixel wide.
3. Prune the short spurs the thinning leaves.
4. Turn the skeleton into a graph. Write each edge as a GeoJSON LineString. Pieces that meet must share a junction point so the street graph connects them (see [GUIDE.md](GUIDE.md), section D, step 1).

How to check: draw the lines over the buildings (section I). Count how many road-cell centres fall inside a footprint: it must be zero. Count the lines that do not meet another at either end, and look at each.

### Water from land cells

The same cells give the land outline. Water is the map's box minus the union of the land cells. Write it as a polygon in the water layer, with `subtype` `water`. A polygon like this draws as water, but it has no line to follow, so see "A river line when the water has no lines" below.

How to check: the area of the land plus the area of the water must equal the area of the box. Draw it: the water must be where the sea is, and nowhere inside the land.

### Smoothing a tile-grid shore

Land made of square cells on a diagonal grid has a saw-toothed shore. To smooth it:

1. Close the notches with a round buffer a little larger than half the notch width, and simplify the result.
2. Keep the raw land, shrunk by the simplify distance, as part of the land. Then the interior is never eaten by the smoothing.
3. Add every building footprint, grown by a few metres, to the land. A building at the shore then never stands in the water.

How to check: count the buildings whose parts touch the water polygon. It must be zero. Draw one stretch of shore before and after: the teeth should be gone and no building should be cut.

### Highways from placed road pieces, and bridges

A city may build its raised roads from a kit of placed pieces: straights of a fixed length, curves of a fixed radius and angle, ramps and pillars. The pieces come from the placement lists (section E). The method:

1. Find each piece's length axis and origin. For a straight piece, the far end must land on the next piece's origin. Count how many do. A reading that gets most of them is the right axis; a reading that gets few has the wrong axis or origin.
2. Measure the ends of curves the same way. Keep only the neighbours whose heading matches the curve's turn, and check the ends against an arc of the curve's radius and angle.
3. Skip the pillars. They hold the road up and are not road.
4. Snap piece ends that lie within a few metres of one another, merge the chains into lines, and split each line where it crosses the shore.
5. Give the lines the same fields Gullfire's Overture data uses. For a line over water: `road_flags` as `[{"values": ["is_bridge"]}]`. For a raised road: `level_rules` as `[{"value": 1}]`. The GeoJSON adapter keeps extra properties (the layer key `keep` is `true` by default), so write them as properties of each LineString.

Gullfire draws bridges as road lines and builds no deck. The street graph uses these fields to keep its stretches out from under a bridge or raised road: any other street within 8 m of one is closed.

How to check: draw the lines over the map. Count the lines that lie over water and the lines with `is_bridge`: the two numbers must be equal. Every line with `level_rules` should be one you can see is raised.

### A river line when the water has no lines

A sea or channel polygon gives no Scenic or River route. Those routes follow a river line (see [README.md](README.md), "River names and the River route"). If the game has water only as a shape, draw the line yourself:

1. Take points along one shore. Move each halfway to the nearest land on the other side, and cap the move in open water.
2. Smooth the line, and extend it at both ends while it is still in the water.
3. Write it as a LineString in the water layer, with `subtype` `river` (or `canal`) and a `names.primary`.
4. Set the config's `"river"` to that same name, exactly (see [GUIDE.md](GUIDE.md), section D).

The name is your choice. A name from outside the game is yours to give. The converter only needs the same text in both places.

How to check: draw the line over the water. It must run along the middle of the channel, and stay in the water. See section I for the two ways it goes wrong. After converting, the build must write the Scenic and River routes. The river needs a stretch more than 600 m inside the map's edge.

## I. Pictures as checks

Draw a top-down picture at every step. A wrong guess often shows in the first picture and would otherwise show only at the end.

Use the standard library. A PNG needs only `zlib` and a small writer:

`Tools/mapgen/draw_map.py` draws a converted map folder, and its source is a working PNG writer. For pictures before you have a map, write your own:

1. Make a grid of pixels, with one byte per colour channel.
2. For each row, write a filter byte of 0, then the row's bytes.
3. Compress all rows together with `zlib.compress`.
4. Write the 8-byte PNG signature, then the chunks `IHDR`, `IDAT` and `IEND`, each with its length, type, data and a CRC-32 (`zlib.crc32`) of the type and data.

Draw the vertices or footprints as dots, with the origin in the centre. Use different colours for different kinds, and say in your notes which colour is which. Do not rely on colour alone to tell what you see: write a short caption of what the picture should show.

What right looks like:

- Rows of building blocks along straight streets.
- Gaps between the blocks where the roads are.
- A road path that runs along those gaps.
- Walls of a size you would expect: a tower much taller than a house.

What wrong looks like:

- One dense blob at the origin: placement skipped (section E).
- A scatter with no street layout: the placement is read from the wrong table.
- A mirror image of a place you know: an axis flipped (section F).
- Roads that run through the blocks instead of between them: the paths and the buildings are in different frames, or one is mirrored.
- A large rectangle behind everything: a sky box or ground plate left in (section G).
- A river line that hugs one shore: it was measured to a one-cell islet. Ignore tiny land pieces when you find the nearest land.
- A channel line that wraps round the end of an island: the test for "the other side" is too loose. Use the shore's outward direction, averaged over a few hundred metres, because a tiled shore is stair-stepped and its local direction jumps from step to step.

Draw again after each change. Keep each picture next to the script that made it.

## J. Names

A mesh holds no names. Street names, if the game has any, come from other files. Look in these places:

- **Mission text.** Often stored as UTF-16LE. The keys and the values may be in two separate lists that you have to pair up yourself, or that cannot be paired at all.
- **Menu and biography text.** It may name places, even if it does not locate them.
- **Object and class names.** A named sign or landmark entity has a position (section E). The name of a shop, a hotel or a company may show up here.
- **Textures with readable signs.** Decode a texture table (a count, then records that give width, height, bit depth and a data offset). Many textures use a palette: each pixel is an index into a list of 256 colours. Look up each index in the palette to get its colour. Palettes are sometimes stored reordered, in blocks, to suit the hardware. If the colours look scrambled, try other orderings of the entries until the picture looks right. Then write the images out as PNG and look at them.
- **The executable.** A game's program might hold text strings, in ASCII or UTF-16, and one way someone could look is to search the executable for them. As in section H, that might break the game's terms. We aren't lawyers, so check your own situation. The other places in this list don't need it.

Be ready for the answer that the game has no street names. A game may have none in its text or its textures, because it never needed them. In that case the map has no street names, and inventing them is your choice, not a finding.

Two points about how the converter uses names:

- A mesh building takes a name from the config's `names` block: from object-name patterns, or from a GeoJSON file of points (see [README.md](README.md), "Building names", and [GUIDE.md](GUIDE.md), section C, step 7). The points are in the same frame as your roads.
- By default, Gullfire shows a landmark label only for a building that is named and at least 150 m tall (`landmarkMinHeight = 150.0` in GullfireKit's `PackageWriter`). A map can set its own height with `"landmarkMinHeight"` in its city config (see [README.md](README.md), "The city config"). A lower building keeps its name in the data and shows no label. In a game city, few named objects may be tall enough.

## K. Convert

Put the OBJ and the roads GeoJSON in a `data` folder beside the config. Work out the box from the extent of your world, as in [GUIDE.md](GUIDE.md), section C, step 5:

- Take the largest distance from the origin to a building or a road point, east and north. Say 800 m east and 900 m north.
- Add a margin of about 100 m each: 900 m and 1,000 m.
- Degrees of longitude are 900 / 111,320 = 0.0080848. Degrees of latitude are 1,000 / 110,574 = 0.0090437. Round up to six places: 0.008085 and 0.009044.

```json
{
  "format": "gullfire-city/1",
  "id": "mycity",
  "name": "GameCity",
  "bbox": [-0.008085, -0.009044, 0.008085, 0.009044],
  "origin": [0.0, 0.0],
  "source": {
    "adapter": "obj",
    "frame": "local",
    "attribution": "Geometry extracted from a game, for private use",
    "allowUnstated": ["GameCity buildings", "GameCity traffic paths"],
    "mesh": {
      "path": "data/mycity.obj",
      "up": "y",
      "scale": 0.01,
      "ground": 0,
      "include": ["*"],
      "exclude": [],
      "buildings": "objects",
      "dataset": "GameCity buildings"
    },
    "layers": {
      "segment": {
        "path": "data/roads.geojson",
        "properties": { "subtype": { "value": "road" }, "class": "KIND" },
        "dataset": "GameCity traffic paths"
      }
    }
  }
}
```

What each choice does:

- `scale: 0.01` is for a world in centimetres (section F).
- `ground: 0` makes the game's ground level the ground. The default, `"lowest"`, uses the lowest vertex of the buildings you include, which a stray low object would change.
- `allowUnstated` lists datasets with no stated licence on purpose. Without it, validation fails with `unstated-licence`. Whether that is right for your data is your decision (section A).
- `class` is read from the `KIND` property of each road. The values must be class names the converter knows, such as `motorway` and `primary` (see [README.md](README.md), "The raw/ contract").
- There is no `water` layer. It is written empty, and the map has no Scenic or River route.

The config's file name must be `mycity.json`, the `id` plus `.json`. Then convert and build, from the repository root, as in [GUIDE.md](GUIDE.md), section C, step 9:

```bash
uv run --with numpy --with shapely python -I Tools/convert_city.py /tmp/mycity/mycity.json --out /tmp/mycity/out --build
```

If you want to add names, see section J.

## L. What to expect

- **Small maps.** Roads still draw and appear in the corner map. For endless flight, connect roads at junctions (see [GUIDE.md](GUIDE.md), section D).
- **No water, no river routes.** The map gets no Scenic or River route. Endless flight uses the street graph and does not need a river. If the game's water is only a shape, section H shows how to draw a river line.
- **Few graph stretches in a dense game city.** Buildings taller than 5 m can block a stretch within 6 m of its centre line. The grid check can reach beyond that distance by up to one cell. Narrow streets may leave few clear stretches of at least 300 m for endless flight. The app does not fly legacy street routes.
- **A very tall district moves or raises the Scenic route's landmark passes.** When a taller neighbour blocks a landmark's usual pass point, the pass moves to another side, or flies higher if every side is blocked. See [GUIDE.md](GUIDE.md), section D, "Scenic and River routes".
- **Few or no labels.** The map has landmark labels only for named buildings at least the map's landmark height: 150 m by default, or the config's `landmarkMinHeight` (section J). It also has labels for any street names you supply.
- **Validation errors.** [GUIDE.md](GUIDE.md), section E, lists them with fixes. Two you may meet with game geometry:
  - `ring-short`. Very thin gaps between faces can collapse, once rounded, to a ring of fewer than three distinct points. The converter now drops holes and pieces narrower than about 2 cm before it writes (`SLIVER_M` and `_drop_slivers` in `Tools/mapgen/mesh.py`). If you meet `ring-short` anyway, a different cause is likely: check the building the message names.
  - `outside-box`. A building lies more than about 10 m outside the box. A stray object far from the city is the usual cause. Drop it (section G) or enlarge the box.
- **Counts.** The converter prints how many objects were `excluded`, `empty`, `tooSmall` or `tooLow`. Compare them with what section G removed. Check the building count and the lowest and highest heights against what you expect of the city.
- **What is lost.** Roof shapes, terrain, textures and overhangs ([GUIDE.md](GUIDE.md), "What is lost").

If a step fails, read its error or count. Check the input for that step, correct one cause, and run it again.

## M. Checklist

Each stage ends with a result you can see.

| Stage | You are done when |
|---|---|
| A. Limits | You have read the game's terms and decided. Extracted files and scripts sit in separate folders. |
| B. Find the city | You have named one or two level files, and know why you chose them. |
| C. Container | The header and section sizes add up to the file size exactly, and the same layout holds on a second level. For nested archives, tags + count x entry size = table size in every archive. Every compressed entry unpacks to the size its header states. Generic object files decode with no byte left over. |
| D. Geometry | One mesh, written as OBJ, looks like a building in a viewer. For collision meshes, the stored bounding boxes match the vertices. |
| E. Placement | The top-down picture shows blocks along streets, not a blob at the origin. Placed boxes match the bounding-box table, or the yaw-sign overlap test gives a clear winner (a clearly lower share). You know which layers are on by default and which state of the city the map shows. |
| F. Units and axes | A known object measures its real size after scaling. The picture is not a mirror image of a place you know, or the traffic lanes keep to the side your country-of-setting drives on. If the ground has several heights, you lowered each district to one level or split the maps. |
| G. Filter | No slabs, sky or floating objects remain. Thin plates under buildings are kept, and no building floats. The duplicate count is written down. |
| H. Roads and water | Paths drawn over the city run along the gaps. Each has a `class`. For a tile grid, no road-cell centre is inside a footprint, and land area plus water area equals the box. Highway pieces chain (the straight-end count is written down) and every line over water has `is_bridge`. No building part touches the water. A river line runs down the middle of the channel, and the config's `"river"` names it. |
| I. Pictures | You have a picture for each step above, next to the script that made it. |
| J. Names | You know where names come from, or that there are none. |
| K. Convert | `convert_city.py` prints `no errors` and writes the map. |
| L. Expectations | You know that the app does not fly legacy street routes, that endless flight uses the street graph, and whether the map has river routes. You have read step 3's notes on any landmark pass it moved or raised. |
