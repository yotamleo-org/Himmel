#!/usr/bin/env python3
import os, runpy, sys
here = os.path.dirname(os.path.realpath(__file__))
moved = os.path.realpath(os.path.join(here, "..", "critic-findings.py"))
os.path.dirname(moved) == os.path.dirname(here) or sys.exit("critic-findings: ../critic-findings.py is not a file beside chief-kit")
runpy.run_path(moved, run_name="__main__")
