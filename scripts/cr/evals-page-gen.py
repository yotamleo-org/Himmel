#!/usr/bin/env python3
import os
import runpy
import sys

_here = os.path.dirname(os.path.realpath(__file__))
_expected_dir = os.path.realpath(os.path.join(_here, "..", "handover"))
_moved = os.path.realpath(os.path.join(_expected_dir, "evals-page-gen.py"))
if os.path.dirname(_moved) != _expected_dir or not os.path.isfile(_moved):
    sys.exit("evals-page-gen: ../handover/evals-page-gen.py is not a file inside scripts/handover")

if __name__ == "__main__":
    runpy.run_path(_moved, run_name="__main__")
else:
    globals().update(
        {k: v for k, v in runpy.run_path(_moved, run_name=__name__).items() if k != "__file__"}
    )
