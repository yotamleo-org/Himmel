"""Probe: Live._bucket names the verdict bucket <root>/<user>/<bucket>, not the bare root.

Usage: python3 -I bucket_probe.py <path to ship-loop-measure.py> <handover root>
Prints BUCKET-OK when the printed path is the root plus the user slug and a repo bucket.
"""
import importlib.util
import os
import sys

os.environ["HANDOVER_DIR"] = sys.argv[2]
os.environ["USER_SLUG"] = "probeuser"
spec = importlib.util.spec_from_file_location("slm", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
b = mod.Live("owner/repo", 30)._bucket()
rest = os.path.relpath(b, sys.argv[2]).split("/")
print("BUCKET-OK" if len(rest) == 2 and rest[0] == "probeuser" else "BUCKET-BAD %s" % b)
