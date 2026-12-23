#!/usr/bin/env bash
# evidence: with one macOS guest running, two starts at the same moment bring up one more and refuse the other; a running Linux guest does not count against the two that Apple's licence allows, and a third macOS guest stays refused.
# not-shown: a real Mac, a real guest and its SSH login (a stub answers as tart, https://tart.run); the host-key pin and the launch of claude in a macOS guest, which the suite covers
# verify: fix
# mutate: scripts/lib/vmsdk.py::fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
w="$(mktemp -d "${TMPDIR:?}/ev-12659.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home"
cat > "$w/bin/tart" <<'STUB'
#!/usr/bin/env bash
d="$STUB_DIR"
case "$1" in
    list)
        printf '['
        sep=
        for f in "$d"/vm.*; do
            [ -e "$f" ] || continue
            n="${f##*/vm.}" r=false
            [ -e "$d/run.$n" ] && r=true
            printf '%s{"Name":"%s","Running":%s}' "$sep" "$n" "$r"
            sep=,
        done
        printf ']\n' ;;
    get) printf '{"OS":"%s"}\n' "$(cat "$d/vm.$2")" ;;
    clone) sleep 2; cp "$d/vm.$2" "$d/vm.$3" ;;
    set) ;;
    run) for n; do :; done; : > "$d/run.$n"; sleep 5 ;;
    *) exit 2 ;;
esac
STUB
chmod +x "$w/bin/tart"

HOME="$w/home" PATH="$w/bin:$PATH" HIMMEL_TART_PREFIX=t- PYTHONDONTWRITEBYTECODE=1 python3 - "$w" <<'EOF' || fail "the count of macOS guests is wrong"
import os, sys, threading, time
from pathlib import Path
sys.path.insert(0, "scripts/lib")
import vmsdk


def booted(vm, boot):
    for _ in range(100):
        if vm._running():
            return "stub"
        time.sleep(0.1)
    sys.exit("the stub guest never started")


vmsdk.TartVM._wait_ssh = booted
if hasattr(vmsdk.TartVM, "_assert_image_clean"):
    vmsdk.TartVM._assert_image_clean = lambda *a, **k: None
bad = 0


def case(title, running, starts, want):
    global bad
    d = Path(sys.argv[1]) / f"state{len(running)}{len(starts)}"
    d.mkdir()
    (d / "vm.golden").write_text("darwin")
    for name, system in running:
        (d / f"vm.{name}").write_text(system)
        (d / f"run.{name}").write_text("")
    os.environ["STUB_DIR"] = str(d)
    got = []

    def go(name):
        try:
            vmsdk.TartVM(name, {"os": "macos", "image": "golden"}).up()
            got.append("started")
        except vmsdk.VMError as e:
            got.append("refused by the licence rule" if "licence" in str(e) else "failed")

    threads = [threading.Thread(target=go, args=(n,)) for n in starts]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    ok = sorted(got) == want
    bad += not ok
    print(f"{title}: {', '.join(sorted(got))} ({'ok' if ok else 'wrong'})")


case("1 macOS guest runs, 2 start at once", [("m1", "darwin")], ["a", "b"], ["refused by the licence rule", "started"])
case("1 macOS and 1 Linux guest run, 1 starts", [("m1", "darwin"), ("x1", "linux")], ["a"], ["started"])
case("2 macOS and 1 Linux guest run, 1 starts", [("m1", "darwin"), ("m2", "darwin"), ("x1", "linux")], ["a"], ["refused by the licence rule"])
sys.exit(1 if bad else 0)
EOF
echo "EVIDENCE-CLAIM holds"
