# Privacy

Gullfire 1.4.0. Last updated 2026-11-29.

Gullfire does not collect, send or share any information about you. It has no account, no analytics, no crash reports, no advertising and no third-party services. It asks macOS for no special permissions of its own.

## While the app runs

- **It never uses the network.** The app makes no connections of its own.
- **It reads** the maps you built, any music folder, cathedral track or MIDI file you choose in Settings, and a glider model file if you install one. Settings ▸ Maps also reads how much memory this Mac has and how much disk space is free, to show which maps it can build. All of it is read on your Mac and none of it is sent anywhere.
- **It writes** its own settings, in the app's preferences: your colour scheme, key-list and music choices, and the paths of the music folder and files you picked.
- **It can add names to a map.** When you open a map that has no names yet and still has the `raw` folder its build kept, the app builds the names from that folder. It writes two files into the map's own folder: `map.bin` and `labels.json`. While it works, it writes them under temporary names ending in `.partial` and removes those when it finishes. If you quit in the middle, the `.partial` files can be left behind; they are safe to delete. It downloads nothing to do this.
- **It prints diagnostic lines to the console**: start-up steps, frame timing, and the names of music files it skipped. It does not save them to a file or send them anywhere.
- **Settings has a link** to a web page (IMSLP, for a Debussy score). It opens in your web browser. That connection is your browser's, not Gullfire's.

## When you build a map

`Tools/build_chicago.sh` and `Tools/build_city.sh` are scripts you run yourself, once per map. They use the network to download open map data (Overture Maps and OpenStreetMap), and uv uses it to fetch the Python packages the scripts need. The map servers and package servers see your network address, as any download does. The requests ask for the map's area, and nothing about you. Each script writes the map into a folder on your Mac, by default `~/Library/Application Support/Gullfire/Cities/<map>`.

`Tools/build_city.sh <map> --labels` adds names to a map you already built. If two of the Overture layers it needs are missing, it asks before downloading them.

## What this means

There is nothing of yours for Gullfire to keep, sell or lose. To remove everything it leaves on your Mac, delete the app, the map folders above, and its preferences (`defaults delete` for the app's bundle identifier, `io.github.big-shame-software.Gullfire`).

If this changes, the change is listed in [CHANGELOG.md](CHANGELOG.md) before it ships.

Questions: open an issue at <https://github.com/Big-Shame-Software/Gullfire/issues>.
