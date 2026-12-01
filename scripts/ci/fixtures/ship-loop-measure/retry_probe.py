"""Probe: Live.gh retries a transient 5xx and then returns the call's output.

Usage: python3 -I retry_probe.py <path to ship-loop-measure.py>
Exit 0 and print RETRY-OK when the second gh call's output comes back.
"""
import importlib.util
import sys

spec = importlib.util.spec_from_file_location("slm", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
live = mod.Live("owner/repo", 30)
out = live.gh("api", "probe")
print("RETRY-OK" if out.strip() == "second-call-output" else "RETRY-BAD %r" % out)
