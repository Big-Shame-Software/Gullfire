#!/usr/bin/env python3
"""Make a city's raw/ folder from a source other than Overture (the Gullfire 1.6 map converter).

Usage:
  uv run --with numpy --with shapely python -I Tools/convert_city.py <config> [--out DIR] [--build [--no-river-routes] [--out-of-core]]
  uv run --with numpy --with shapely python -I Tools/convert_city.py --adapters
  python3 -I Tools/convert_city.py --validate <city-dir> <config>

<config> is an id in Tools/city-configs/ or the path of a .json config anywhere. The map is written to
<DIR>/<name>/ (default Cities/<name>/ in this project): raw/ and routes/river_chains.json, then checked.
--build then runs Tools/build_steps.sh on it (packing, routes, street graph, labels), passing on
--no-river-routes and --out-of-core. Nothing is installed: copy the folder without raw/ into
~/Library/Application Support/Gullfire/Cities/ to fly it.
Exit codes: 0 done and valid (and built), 1 conversion, validation or the build failed, 2 usage or a bad config.
Private adapters are found in the folder GULLFIRE_PRIVATE_ADAPTERS names (outside this repository).
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from mapgen import cityconfig  # noqa: E402

ROOT = os.path.dirname(HERE)


def load_config(arg):
    path = arg if arg.endswith(".json") else os.path.join(cityconfig.CITIES_DIR, arg + ".json")
    return cityconfig.load(path)


def main(argv):
    args = argv[1:]
    if args == ["--adapters"]:
        from mapgen import discovery
        try:
            found = discovery.discover()
        except discovery.AdapterError as e:
            print(e, file=sys.stderr)
            return 2
        for a in found.values():
            line = f"{a.id:12} {a.tag:10} {'private' if a.private else 'public '}  {a.summary}"
            print(line + ("" if a.kind == "city" else "  [terrain]"))
        return 0
    if len(args) == 3 and args[0] == "--validate":
        from mapgen import validate
        try:
            city = load_config(args[2])
        except cityconfig.ConfigError as e:
            print(f"bad city config: {e}", file=sys.stderr)
            return 2
        report = validate.validate(args[1], city)
        print(report.text())
        return 0 if report.ok else 1
    out_root = os.path.join(ROOT, "Cities")
    build, step_flags, rest = False, [], []
    while args:
        a = args.pop(0)
        if a == "--out" and args:
            out_root = os.path.abspath(args.pop(0))
        elif a == "--build":
            build = True
        elif a in ("--no-river-routes", "--out-of-core"):
            step_flags.append(a)
        else:
            rest.append(a)
    args = rest
    if step_flags and not build:
        print(f"{' and '.join(step_flags)} only apply with --build", file=sys.stderr)
        return 2
    if len(args) != 1 or args[0].startswith("-"):
        print(__doc__.split("\n\n")[1], file=sys.stderr)
        return 2
    try:
        city = load_config(args[0])
    except cityconfig.ConfigError as e:
        print(f"bad city config: {e}", file=sys.stderr)
        return 2
    from mapgen import convert
    city_dir = os.path.join(out_root, city["name"])
    try:
        _, checked = convert.run(city, city_dir)
    except convert.ConvertError as e:
        print(f"conversion stopped: {e}", file=sys.stderr)
        return 1
    if not checked.ok:
        print(f"{city_dir}/raw was written but did not pass validation (see above). Nothing was packed.", file=sys.stderr)
        return 1
    print(f"{city['name']}: raw/ written and valid in {city_dir}")
    if not build:
        return 0
    import subprocess
    sys.stdout.flush()                      # so the converter's report comes before the build's output
    code = subprocess.run([os.path.join(HERE, "build_steps.sh"), city_dir] + step_flags).returncode
    if code != 0:
        print(f"the build steps failed (exit {code}); raw/ is still valid in {city_dir}", file=sys.stderr)
        return 1
    print(f"{city['name']}: built in {city_dir}. To fly it, copy the folder without raw/ into "
          "~/Library/Application Support/Gullfire/Cities/")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
