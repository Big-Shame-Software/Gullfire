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


if __name__ == "__main__":
    unittest.main()
