"""Public adapters for the map converter. Each module here not starting with "_" is one adapter.

An adapter module defines:

    ID = "geojson"                   unique among all adapters, public and private
    TAG = "public"                   "public" or "restricted"; only "public" may live in this folder
    KIND = "city"   optional, and absent in this folder: adapters here are city adapters (KIND absent or "city");
                    terrain adapters live in Tools/mapgen/terrain_adapters/
    SUMMARY = "one line for people"
    def sources(config): ...         the datasets and licences it will write into features' "sources",
                                     as [{"dataset": ..., "license": ...}]
    def convert(config, raw_dir): ...  writes the layer files into raw_dir and returns a report dict

It knows nothing about gullfire-pack. Restricted adapters never live in this repository: they go in the
folder named by GULLFIRE_PRIVATE_ADAPTERS, outside it (see Tools/mapgen/discovery.py).
"""
