#!/usr/bin/env python3
import os, runpy, sys

_here = os.path.dirname(os.path.realpath(__file__))
_moved = os.path.realpath(os.path.join(_here, "..", "proof-validate.py"))
if not (os.path.isfile(_moved) and _moved == os.path.join(os.path.dirname(_here), "proof-validate.py")):
    _msg = "proof-validate: ../proof-validate.py is not a file beside chief-kit"
    if __name__ == "__main__":
        sys.exit(_msg)
    raise FileNotFoundError(_msg)

if __name__ == "__main__":
    runpy.run_path(_moved, run_name="__main__")
else:
    with open(_moved, "rb") as _f:
        _src = _f.read()
    __file__ = _moved
    del _here, _f
    exec(compile(_src, _moved, "exec"), globals())
    del _moved, _src
