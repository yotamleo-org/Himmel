#!/usr/bin/env python3
"""Forwarder to scripts/handover/owed-events.py until Stage 4."""
import importlib.util
import os
import runpy
import sys

_here = os.path.dirname(os.path.realpath(__file__))
_moved = os.path.realpath(os.path.join(_here, '..', 'owed-events.py'))
if os.path.dirname(_moved) != os.path.dirname(_here) or not os.path.isfile(_moved):
    sys.exit('owed-events: ../owed-events.py is not a file beside chief-kit')
if __name__ == '__main__':
    runpy.run_path(_moved, run_name='__main__')
else:
    _spec = importlib.util.spec_from_file_location(__name__, _moved)
    if _spec is None or _spec.loader is None:
        sys.exit('owed-events: cannot load ../owed-events.py')
    _mod = importlib.util.module_from_spec(_spec)
    _spec.loader.exec_module(_mod)
    globals().update({k: v for k, v in vars(_mod).items() if k != '__file__'})
