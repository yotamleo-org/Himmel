"""Emit LCOV for the Python unit tests, using the standard library tracer."""
import runpy
import sys
import trace
from pathlib import Path

root = Path.cwd()
tracer = trace.Trace(count=True, trace=False, ignoredirs=[sys.prefix])
for test in ("scripts/lib/test-status_marker.py", "scripts/colab/test-colab-mcp-stdio.py"):
    sys.argv = [test]
    try:
        tracer.runfunc(runpy.run_path, str(root / test), run_name="__main__")
    except SystemExit as exc:
        if exc.code:
            raise

counts = tracer.results().counts
for filename in sorted({name for name, line in counts}):
    path = Path(filename)
    if path.is_relative_to(root) and path.suffix == ".py":
        print(f"SF:{path.relative_to(root)}")
        for line in sorted(n for n in trace._find_executable_linenos(filename) if n):
            print(f"DA:{line},{counts.get((filename, line), 0)}")
        print("end_of_record")
