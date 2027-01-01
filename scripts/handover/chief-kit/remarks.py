#!/usr/bin/env python3
import os, runpy, sys
here = os.path.dirname(os.path.realpath(__file__))
moved = os.path.realpath(os.path.join(here, "..", "remarks.py"))
(os.path.isfile(moved) and moved == os.path.join(os.path.dirname(here), "remarks.py")) or sys.exit(
    "remarks: ../remarks.py is not a file beside chief-kit"
)
runpy.run_path(moved, run_name="__main__")
