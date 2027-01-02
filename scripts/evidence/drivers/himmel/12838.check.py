import os
import subprocess
import sys


def main():
    env = {k: v for k, v in os.environ.items() if k != "SHELLCHECK_OPTS"}
    cmd = ["shellcheck", "-x", "-f", "gcc", "-e", "SC1091,SC2209,SC2336,SC2337", *sys.argv[1:]]
    r = subprocess.run(cmd, capture_output=True, text=True, env=env)
    if r.returncode not in (0, 1) or r.stdout.strip():
        sys.exit("shellcheck rc %d, findings: %d" % (r.returncode, len(r.stdout.splitlines())))
    print("ok: shellcheck finished, rc", r.returncode, "and no findings")


try:
    main()
except Exception as e:
    sys.exit("check error: " + type(e).__name__)
