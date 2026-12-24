"""Find the map converter's adapters: the public folder in this repository, and the private folder named by
GULLFIRE_PRIVATE_ADAPTERS when it is set.

Each adapter is one .py file whose name does not start with "_" (contract: Tools/mapgen/adapters/__init__.py).
Modules are loaded by path, so the private folder needs no __init__.py. Refused, with the file named:
a module missing ID, TAG, SUMMARY, sources or convert; a TAG other than "public" or "restricted"; a KIND other
than "city" or "terrain"; a "restricted" adapter in the public folder; two adapters with one ID; a private folder
that is missing or inside this repository. A module may declare KIND; a missing KIND counts as "city".
Public city adapters live in adapters/, public terrain adapters in terrain_adapters/ (KIND = "terrain"); each
public folder takes only its own kind. Private modules may be either kind.
"""
import ast
import importlib.util
import os

ENV = "GULLFIRE_PRIVATE_ADAPTERS"
TAGS = ("public", "restricted")
KINDS = ("city", "terrain")
PUBLIC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "adapters")
TERRAIN_PUBLIC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "terrain_adapters")
REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))


class AdapterError(Exception):
    """An adapter or adapter folder that cannot be used. The message names the file."""


class Adapter:
    def __init__(self, module, path, private):
        self.module = module
        self.path = path
        self.private = private
        self.id = module.ID
        self.tag = module.TAG
        self.summary = module.SUMMARY
        self.kind = getattr(module, "KIND", "city")

    def sources(self, config):
        return self.module.sources(config)

    def convert(self, config, raw_dir):
        return self.module.convert(config, raw_dir)

    def __repr__(self):
        return f"<adapter {self.id} ({self.tag}) {self.path}>"


def module_files(folder):
    """The adapter files in a folder, in name order."""
    return [os.path.join(folder, b) for b in sorted(os.listdir(folder))
            if b.endswith(".py") and not b.startswith("_") and not b.startswith(".")]


def declared_tag(path):
    """The TAG a module assigns at top level, read from its source without running it (None when absent).

    Used by the release gate in the tests, so a public module that would not even import is still checked."""
    with open(path, encoding="utf-8") as fh:
        tree = ast.parse(fh.read(), filename=path)
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "TAG" for t in node.targets):
            return node.value.value if isinstance(node.value, ast.Constant) else "<not a plain string>"
    return None


def _inside(path, root):
    path, root = os.path.realpath(path), os.path.realpath(root)
    return path == root or path.startswith(root + os.sep)


def _load(path, private, index, public_kind="city"):
    name = f"gullfire_adapter_{'private' if private else 'public'}_{index}_{os.path.basename(path)[:-3]}"
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    try:
        spec.loader.exec_module(module)
    except Exception as e:
        raise AdapterError(f"{path}: cannot load it ({type(e).__name__}: {e})") from e
    for attr in ("ID", "TAG", "SUMMARY"):
        if not isinstance(getattr(module, attr, None), str) or not getattr(module, attr):
            raise AdapterError(f"{path}: {attr} must be a non-empty string")
    for attr in ("sources", "convert"):
        if not callable(getattr(module, attr, None)):
            raise AdapterError(f"{path}: {attr}() is missing")
    if module.TAG not in TAGS:
        raise AdapterError(f"{path}: TAG is {module.TAG!r}; it must be \"public\" or \"restricted\"")
    kind = getattr(module, "KIND", "city")
    if kind not in KINDS:
        raise AdapterError(f"{path}: KIND is {kind!r}; it must be \"city\" or \"terrain\"")
    if not private and module.TAG != "public":
        raise AdapterError(f"{path}: a restricted adapter is in the public folder. Restricted adapters live outside "
                           f"the repository, in the folder {ENV} names")
    if not private and kind != public_kind:
        if kind == "terrain":
            raise AdapterError(f"{path}: a terrain adapter is in the city adapters folder; terrain adapters live in "
                               "Tools/mapgen/terrain_adapters")
        raise AdapterError(f"{path}: the terrain adapters folder takes only KIND = \"terrain\" adapters")
    return Adapter(module, path, private)


def discover(public_dir=PUBLIC_DIR, private_dir=None, use_env=True, repo_root=REPO_ROOT, public_kind="city"):
    """All adapters, keyed by ID: the public folder first, then the private one.

    private_dir defaults to $GULLFIRE_PRIVATE_ADAPTERS when use_env is true. An empty variable counts as unset.
    public_kind is the one kind the public folder may hold. Private modules may be either kind."""
    if private_dir is None and use_env:
        private_dir = os.environ.get(ENV) or None
    folders = [(public_dir, False)]
    if private_dir is not None:
        if not os.path.isdir(private_dir):
            raise AdapterError(f"{ENV} names {private_dir}, which is not a folder")
        if _inside(private_dir, repo_root):
            raise AdapterError(f"{ENV} names {private_dir}, which is inside the repository. Private adapters must "
                               "live outside it, so the public export can never contain them")
        folders.append((private_dir, True))
    found = {}
    for folder, private in folders:
        for i, path in enumerate(module_files(folder)):
            adapter = _load(path, private, i, public_kind)
            if adapter.id in found:
                raise AdapterError(f"adapter id {adapter.id!r} is defined twice: {found[adapter.id].path} and {path}")
            found[adapter.id] = adapter
    return found


def discover_terrain(private_dir=None, use_env=True, repo_root=REPO_ROOT):
    """The terrain adapters only: the public terrain folder and the private folder (its terrain modules)."""
    found = discover(TERRAIN_PUBLIC_DIR, private_dir, use_env, repo_root, public_kind="terrain")
    return {key: a for key, a in found.items() if a.kind == "terrain"}
