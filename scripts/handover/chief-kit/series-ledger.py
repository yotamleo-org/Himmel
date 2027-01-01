#!/usr/bin/env python3
import os, runpy, sys

here = os.path.dirname(os.path.realpath(__file__))
moved = os.path.realpath(os.path.join(here, "..", "series-ledger.py"))
(os.path.isfile(moved) and moved == os.path.join(os.path.dirname(here), "series-ledger.py")) or sys.exit(
    "series-ledger: ../series-ledger.py is not a file beside chief-kit"
)
if __name__ == "__main__":
    runpy.run_path(moved, run_name="__main__")
else:
    globals().update(
        {k: v for k, v in runpy.run_path(moved, run_name=__name__).items()
         if k not in ("__name__", "__loader__", "__package__", "__spec__", "__cached__")}
    )
