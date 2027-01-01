#!/usr/bin/env python3
import os, runpy, sys
here = os.path.dirname(os.path.realpath(__file__))
target = os.path.join(os.path.dirname(here), "branch-owners.py")
moved = os.path.realpath(target)
(moved == target and os.path.isfile(moved)) or sys.exit("branch-owners: ../branch-owners.py is not a file beside chief-kit")
if __name__ == "__main__":
    runpy.run_path(moved, run_name="__main__")
else:
    globals().update({k: v for k, v in runpy.run_path(moved, run_name=__name__).items() if k not in ("__name__", "__file__", "__spec__", "__package__", "__loader__")})
