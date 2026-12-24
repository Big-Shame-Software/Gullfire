"""Adapter discovery, and the release gate: nothing in the public adapters folder may be restricted."""
import os
import tempfile
import unittest
from unittest import mock

from mapgen import discovery as d

TEMPLATE = '''ID = {id!r}
TAG = {tag!r}
SUMMARY = "test adapter"


def sources(config):
    return []


def convert(config, raw_dir):
    return {{}}
'''


def write(folder, base, text):
    with open(os.path.join(folder, base), "w", encoding="utf-8") as fh:
        fh.write(text)


class ReleaseGate(unittest.TestCase):
    """Run on the real public folder. Fails the build if a restricted or untagged adapter is ever added here."""

    def test_every_public_module_is_tagged_public(self):
        for path in d.module_files(d.PUBLIC_DIR):
            self.assertEqual(d.declared_tag(path), "public", f"{path} must say TAG = \"public\"")

    def test_the_adapters_folder_holds_only_tagged_public_modules(self):
        # Discovery skips files starting with "_", but the export copies everything under Tools/mapgen/,
        # so the gate looks at every file here: subfolders and other files are refused outright.
        for dirpath, dirnames, filenames in os.walk(d.PUBLIC_DIR):
            dirnames[:] = [n for n in dirnames if n != "__pycache__"]
            self.assertEqual(dirnames, [], f"{dirpath} must not have subfolders ({dirnames})")
            for base in filenames:
                path = os.path.join(dirpath, base)
                self.assertTrue(base.endswith(".py"), f"{path}: only Python modules belong in the adapters folder")
                if base != "__init__.py":
                    self.assertEqual(d.declared_tag(path), "public", f"{path} must say TAG = \"public\"")

    def test_discovery_without_the_variable_finds_public_adapters_only(self):
        with mock.patch.dict(os.environ, {d.ENV: ""}):
            found = d.discover()
        for adapter in found.values():
            self.assertEqual(adapter.tag, "public")
            self.assertFalse(adapter.private)
            self.assertTrue(adapter.path.startswith(d.PUBLIC_DIR + os.sep))

    def test_the_private_folder_is_not_in_the_repository(self):
        # Whatever the variable names on this machine, it must not be inside the repository.
        folder = os.environ.get(d.ENV)
        if folder:
            self.assertFalse(d._inside(folder, d.REPO_ROOT), f"{d.ENV} points inside the repository")


class Discovery(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.public = os.path.join(self.tmp.name, "public")
        self.private = os.path.join(self.tmp.name, "private")
        self.repo = os.path.join(self.tmp.name, "repo")
        for f in (self.public, self.private, self.repo):
            os.mkdir(f)

    def tearDown(self):
        self.tmp.cleanup()

    def find(self, private=True):
        return d.discover(self.public, self.private if private else None, use_env=False, repo_root=self.repo)

    def refused(self, message, private=True):
        with self.assertRaises(d.AdapterError) as ctx:
            self.find(private)
        self.assertIn(message, str(ctx.exception))
        return str(ctx.exception)

    def test_public_only(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public"))
        write(self.public, "_helper.py", "raise SystemExit('helpers are not adapters')")
        write(self.public, "notes.txt", "not python")
        found = self.find(private=False)
        self.assertEqual(list(found), ["alpha"])
        self.assertFalse(found["alpha"].private)
        self.assertEqual(found["alpha"].convert({}, "x"), {})

    def test_public_and_private(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public"))
        write(self.private, "game.py", TEMPLATE.format(id="game", tag="restricted"))
        found = self.find()
        self.assertEqual(sorted(found), ["alpha", "game"])
        self.assertTrue(found["game"].private)
        self.assertEqual(found["game"].tag, "restricted")

    def test_the_variable_names_the_private_folder(self):
        write(self.private, "game.py", TEMPLATE.format(id="game", tag="restricted"))
        with mock.patch.dict(os.environ, {d.ENV: self.private}):
            found = d.discover(self.public, repo_root=self.repo)
        self.assertEqual(list(found), ["game"])
        with mock.patch.dict(os.environ, {d.ENV: ""}):
            self.assertEqual(d.discover(self.public, repo_root=self.repo), {})

    def test_duplicate_id(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="same", tag="public"))
        write(self.private, "beta.py", TEMPLATE.format(id="same", tag="restricted"))
        msg = self.refused("adapter id 'same' is defined twice")
        self.assertIn("alpha.py", msg)
        self.assertIn("beta.py", msg)

    def test_restricted_in_public_folder(self):
        write(self.public, "game.py", TEMPLATE.format(id="game", tag="restricted"))
        self.refused("a restricted adapter is in the public folder", private=False)

    def test_missing_tag(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public").replace("TAG = 'public'\n", ""))
        self.refused("TAG must be a non-empty string", private=False)
        self.assertIsNone(d.declared_tag(os.path.join(self.public, "alpha.py")))

    def test_unknown_tag(self):
        write(self.private, "alpha.py", TEMPLATE.format(id="alpha", tag="secret"))
        self.refused('it must be "public" or "restricted"')

    def test_missing_convert(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public").split("def convert")[0])
        self.refused("convert() is missing", private=False)

    def test_module_that_fails_to_load(self):
        write(self.public, "alpha.py", "import no_such_module_here\n")
        self.refused("cannot load it (ModuleNotFoundError", private=False)

    def test_private_folder_missing(self):
        with self.assertRaises(d.AdapterError) as ctx:
            d.discover(self.public, os.path.join(self.tmp.name, "none"), use_env=False, repo_root=self.repo)
        self.assertIn("which is not a folder", str(ctx.exception))

    def test_private_folder_inside_the_repository(self):
        inside = os.path.join(self.repo, "Tools", "private")
        os.makedirs(inside)
        with self.assertRaises(d.AdapterError) as ctx:
            d.discover(self.public, inside, use_env=False, repo_root=self.repo)
        self.assertIn("which is inside the repository", str(ctx.exception))

    def test_declared_tag_reads_without_running(self):
        write(self.public, "alpha.py", "raise SystemExit('never run')\nTAG = 'public'\n")
        self.assertEqual(d.declared_tag(os.path.join(self.public, "alpha.py")), "public")


TERRAIN_TEMPLATE_HERE = TEMPLATE + 'KIND = "terrain"\n'


class Kinds(unittest.TestCase):
    """KIND: a missing KIND is "city"; "terrain" is allowed; anything else is refused with the file named."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.public = os.path.join(self.tmp.name, "public")
        os.mkdir(self.public)

    def tearDown(self):
        self.tmp.cleanup()

    def find(self):
        return d.discover(self.public, None, use_env=False, repo_root=self.tmp.name)

    def test_missing_kind_is_city(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public"))
        self.assertEqual(self.find()["alpha"].kind, "city")

    def test_terrain_kind(self):
        # A terrain module belongs in the terrain folder (the city folder refuses it, see TerrainFolders).
        folder = os.path.join(self.tmp.name, "terrain")
        os.mkdir(folder)
        write(folder, "alpha.py", TERRAIN_TEMPLATE_HERE.format(id="alpha", tag="public"))
        found = d.discover(folder, None, use_env=False, repo_root=self.tmp.name, public_kind="terrain")
        self.assertEqual(found["alpha"].kind, "terrain")

    def test_city_kind_declared(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public") + 'KIND = "city"\n')
        self.assertEqual(self.find()["alpha"].kind, "city")

    def test_bad_kind_is_refused_with_the_file_named(self):
        write(self.public, "alpha.py", TEMPLATE.format(id="alpha", tag="public") + 'KIND = "mesh"\n')
        with self.assertRaises(d.AdapterError) as ctx:
            self.find()
        self.assertIn(os.path.join(self.public, "alpha.py") + ': KIND is \'mesh\'; it must be "city" or "terrain"',
                      str(ctx.exception))

    def test_real_public_folder_lists_the_same_city_adapters(self):
        found = d.discover(d.PUBLIC_DIR, None, use_env=False)
        city = sorted(a.id for a in found.values() if a.kind == "city")
        self.assertEqual(city, ["geojson", "gltf", "obj"])
        for a in found.values():
            if a.kind != "city":
                self.assertEqual(a.kind, "terrain", a.path)



TERRAIN_TEMPLATE = TEMPLATE + 'KIND = "terrain"\n'


class TerrainFolders(unittest.TestCase):
    """The terrain folder takes only terrain adapters and the city folder only city ones, each refused with the
    file named; and discover_terrain returns only the terrain kind."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.city = os.path.join(self.tmp.name, "city")
        self.terrain = os.path.join(self.tmp.name, "terrain")
        self.private = os.path.join(self.tmp.name, "private")
        self.repo = os.path.join(self.tmp.name, "repo")
        for f in (self.city, self.terrain, self.private, self.repo):
            os.mkdir(f)

    def tearDown(self):
        self.tmp.cleanup()

    def test_terrain_module_in_the_city_folder_is_refused(self):
        write(self.city, "rolling.py", TERRAIN_TEMPLATE.format(id="rolling", tag="public"))
        with self.assertRaises(d.AdapterError) as ctx:
            d.discover(self.city, None, use_env=False, repo_root=self.repo)
        self.assertIn(os.path.join(self.city, "rolling.py") + ": a terrain adapter is in the city adapters folder; "
                      "terrain adapters live in Tools/mapgen/terrain_adapters", str(ctx.exception))

    def test_city_module_in_the_terrain_folder_is_refused(self):
        write(self.terrain, "alpha.py", TEMPLATE.format(id="alpha", tag="public"))
        with self.assertRaises(d.AdapterError) as ctx:
            d.discover(self.terrain, None, use_env=False, repo_root=self.repo, public_kind="terrain")
        self.assertIn(os.path.join(self.terrain, "alpha.py") + ': the terrain adapters folder takes only '
                      'KIND = "terrain" adapters', str(ctx.exception))

    def test_explicit_city_kind_in_the_terrain_folder_is_refused(self):
        write(self.terrain, "alpha.py", TEMPLATE.format(id="alpha", tag="public") + 'KIND = "city"\n')
        with self.assertRaises(d.AdapterError) as ctx:
            d.discover(self.terrain, None, use_env=False, repo_root=self.repo, public_kind="terrain")
        self.assertIn("takes only KIND", str(ctx.exception))

    def test_private_modules_may_be_either_kind(self):
        write(self.private, "game.py", TEMPLATE.format(id="game", tag="restricted"))
        write(self.private, "hills.py", TERRAIN_TEMPLATE.format(id="hills", tag="restricted"))
        found = d.discover(self.city, self.private, use_env=False, repo_root=self.repo)
        self.assertEqual({k: a.kind for k, a in found.items()}, {"game": "city", "hills": "terrain"})

    def test_discover_terrain_returns_only_terrain_from_a_mixed_private_folder(self):
        write(self.private, "game.py", TEMPLATE.format(id="game", tag="restricted"))
        write(self.private, "hills.py", TERRAIN_TEMPLATE.format(id="hills", tag="restricted"))
        with mock.patch.object(d, "TERRAIN_PUBLIC_DIR", self.terrain):
            found = d.discover_terrain(self.private, use_env=False, repo_root=self.repo)
        self.assertEqual(list(found), ["hills"])
        self.assertEqual(found["hills"].kind, "terrain")
        self.assertTrue(found["hills"].private)

    def test_discover_terrain_with_no_terrain_adapters_is_empty(self):
        with mock.patch.object(d, "TERRAIN_PUBLIC_DIR", self.terrain):
            self.assertEqual(d.discover_terrain(None, use_env=False, repo_root=self.repo), {})


@unittest.skipUnless(os.path.isdir(d.TERRAIN_PUBLIC_DIR), "no terrain adapters in this copy (Country maps are parked)")
class TerrainReleaseGate(unittest.TestCase):
    """Runs on the real terrain folder. Fails the build if a restricted or city module is ever added there."""

    def test_the_terrain_folder_holds_only_public_terrain_modules(self):
        found = d.discover(d.TERRAIN_PUBLIC_DIR, None, use_env=False, public_kind="terrain")
        for adapter in found.values():
            self.assertEqual(adapter.tag, "public", adapter.path)
            self.assertEqual(adapter.kind, "terrain", adapter.path)
            self.assertFalse(adapter.private)
        for path in d.module_files(d.TERRAIN_PUBLIC_DIR):
            self.assertEqual(d.declared_tag(path), "public", f"{path} must say TAG = \"public\"")

    def test_the_terrain_folder_has_no_subfolders_or_other_files(self):
        for dirpath, dirnames, filenames in os.walk(d.TERRAIN_PUBLIC_DIR):
            dirnames[:] = [n for n in dirnames if n != "__pycache__"]
            self.assertEqual(dirnames, [], f"{dirpath} must not have subfolders ({dirnames})")
            for base in filenames:
                self.assertTrue(base.endswith(".py"), f"{dirpath}/{base}: only Python modules belong here")


class RealFolders(unittest.TestCase):
    """The shipped folders: the city folder's adapters are unchanged, and the terrain folder holds generated."""

    def test_discover_on_the_real_folders_is_the_city_set(self):
        found = d.discover(use_env=False)
        self.assertEqual(sorted(found), ["geojson", "gltf", "obj"])
        for a in found.values():
            self.assertEqual(a.kind, "city")

    @unittest.skipUnless(os.path.isdir(d.TERRAIN_PUBLIC_DIR), "no terrain adapters in this copy (Country maps are parked)")
    def test_discover_terrain_on_the_real_folder_lists_the_public_terrain_adapters(self):
        found = d.discover_terrain(use_env=False)
        self.assertEqual(sorted(found), ["generated", "geotiff", "heightgrid"])
        for a in found.values():
            self.assertEqual(a.kind, "terrain")


if __name__ == "__main__":
    unittest.main()
