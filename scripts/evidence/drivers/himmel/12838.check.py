import os
import subprocess
import sys

env = {k: v for k, v in os.environ.items() if k != "SHELLCHECK_OPTS"}
cmd = ["shellcheck", "-f", "gcc", "-e", "SC1091,SC2209,SC2336,SC2337", *sys.argv[1:]]
r = subprocess.run(cmd, capture_output=True, text=True, env=env)
assert r.returncode in (0, 1) and not r.stdout.strip(), (r.returncode, r.stdout[:2000], r.stderr[:500])
print("ok: shellcheck finished, rc", r.returncode, "and no findings")
