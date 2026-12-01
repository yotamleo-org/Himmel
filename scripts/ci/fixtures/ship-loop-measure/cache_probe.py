"""Probe: Live.jobs reads a cancelled run's job rows from the --cache dir.

Usage: python3 -I cache_probe.py <path to ship-loop-measure.py> <cache dir>
The gh on PATH exits 99, so a cache miss fails. Prints CACHE-OK on a hit.
"""
import importlib.util
import json
import os
import sys

spec = importlib.util.spec_from_file_location("slm", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
cache = sys.argv[2]
with open(os.path.join(cache, "77.json"), "w") as f:
    json.dump([{"name": "cached-job"}], f)
live = mod.Live("owner/repo", 30, cache)
rows, _ = live.jobs({"databaseId": 77, "conclusion": "cancelled"})
print("CACHE-OK" if rows and rows[0]["name"] == "cached-job" else "CACHE-BAD %r" % (rows,))
