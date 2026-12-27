#!/usr/bin/env bash
# Promise: the operator can preview, install, refresh and remove facts without
# losing other text. Update and doctor only report differences.
# Layer: real commands, pseudo-terminal and disposable homes.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd) || exit 1
cd "$here/.." || exit 1
# shellcheck source=lib/fixture-tempdir.sh
. "$here/lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
(
export HOME="$TMP/home"
mkdir -p "$HOME/.himmel" || exit 1
cp policy/fixtures/station.example.json "$HOME/.himmel/station.json" || exit 1
python3 -I - <<'PY' || exit 1
import hashlib, json, os, pty, select, subprocess
from pathlib import Path

home = Path(os.environ["HOME"])
source = home / ".himmel/station.json"
fixture = source.read_bytes()
example = json.loads(fixture)["facts"][0]
paths = [home / p for p in (".codex/AGENTS.md", ".gemini/GEMINI.md", ".claude/CLAUDE.md")]
target = paths[-1]
backup = target.with_name(target.name + ".himmel-station-backup")
cli = ["bash", "scripts/station-facts.sh"]


def run(*args, ok=True):
    p = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.STDOUT, timeout=30)
    assert (p.returncode == 0) == ok, (args, p.stdout)
    return p.stdout


def install(answer=b"yes", reason=None, edit=None):
    master, slave = pty.openpty()
    out = b""
    with subprocess.Popen(cli + ["--install"], stdin=slave, stdout=slave, stderr=slave) as cmd:
        os.close(slave)
        while True:
            assert select.select([master], [], [], 10)[0], out
            try:
                chunk = os.read(master, 8192)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
            if answer and b"Type yes:" in out:
                if edit:
                    edit()
                os.write(master, answer + b"\n")
                answer = None
        os.close(master)
        assert (cmd.wait(timeout=10) == 0) == (reason is None), out
        if reason:
            assert reason in out, out
    return out.replace(b"\r\n", b"\n")


def snapshot():
    return [p.read_bytes() if p.is_file() else None for p in paths]


def doctor(expected):
    p = subprocess.run(["bash", "scripts/himmel-doctor.sh", "--only", "C123", "--no-color"],
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=40)
    notes = [line for line in p.stdout.splitlines() if b"Station facts:" in line]
    assert (len(notes) == 1 and expected in notes[0]) if expected else not notes, p.stdout
    assert b"C123-harness-sources" in p.stdout, p.stdout


def facts(*texts):
    source.write_text(json.dumps({"version": 1, "facts": [
        dict(example, id=f"f{i}", text=s) for i, s in enumerate(texts)]}))


def remove():
    return run(*cli, "--remove")


doctor(b"missing")
assert b"terminal" in run(*cli, "--install", ok=False)
install(b"no", b"cancelled")
assert snapshot() == [None] * 3
out = install()
initial = snapshot()
for path, block in zip(paths, initial):
    assert str(path).encode() in out and block in out
    assert block.splitlines()[1:3] == [
        b"Facts about this computer, for work in Himmel and the vault only.",
        b"scratch: The example workstation stores scratch files in ~/sandbox."]
doctor(None)
assert str(backup).encode() in remove()
assert snapshot() == [None] * 3
print("PASS terminal, scope, three files, missing and current doctor states")

for original in (b"", b"mine", b"mine\n\n\n", b"~~~\ncode\n~~~\n"):
    target.write_bytes(original)
    install()
    assert backup.read_bytes() == original
    remove()
    assert target.read_bytes() == original
for original in (b"mine\n", b"mine"):
    target.write_bytes(original)
    install()
    target.write_bytes(target.read_bytes() + b"later")
    remove()
    assert target.read_bytes() == b"mine\nlater"

# Construct the pre-existing block independently of the installer.
body = b"\n".join(initial[0].splitlines()[1:-1]) + b"\n"
prior = (b"mine\n<!-- BEGIN HIMMEL:station-facts " + hashlib.sha256(body).hexdigest().encode()
         + b" 1 0 -->\n" + body + b"<!-- END HIMMEL:station-facts -->\n")
target.write_bytes(prior)
stamp = target.stat().st_ino
install()
assert target.stat().st_ino == stamp and target.read_bytes() == prior
remove()
assert target.read_bytes() == b"mine"
print("PASS round trips and adoption of an existing block")

install()
target.write_bytes(prior + b"after\n")
facts("Replacement")
before = snapshot()
notice = run("bash", "scripts/lib/station-facts-block.sh", "--update")
assert b"bash scripts/station-facts.sh --install" in notice and len(notice.splitlines()) == 1
doctor(b"old")
assert snapshot() == before
install()
assert all(b"f0: Replacement\n" in p and b"scratch:" not in p for p in snapshot())
assert target.read_bytes().startswith(b"mine\n") and target.read_bytes().endswith(b"after\n")
assert backup.read_bytes() == before[-1]
target.write_bytes(target.read_bytes().replace(b"Replacement", b"edit"))
doctor(b"changed")
source.write_bytes(fixture)
print("PASS drift report, confirmed refresh, backups and edited block warning")

for value, reason in [
    (prior + prior, b"markers"), (prior.split(b"<!-- END")[0], b"markers"),
    (b"<!-- END HIMMEL:station-facts -->\n" + prior, b"markers"),
    (b"```\n" + prior + b"```\n", b"code fence"), (b"  ~~~~\n~~~\n", b"code fence"),
    (b"mine\r\n", b"Windows"), (prior.replace(b"scratch:", b"edit:"), b"checksum")]:
    target.write_bytes(value)
    before = snapshot()
    install(reason=reason)
    assert snapshot() == before
    if reason in (b"markers", b"checksum"):
        assert reason in run(*cli, "--remove", ok=False) and snapshot() == before

target.write_bytes(b"mine")
for bad in (b"{", b'{"version":1,"facts":[]}', fixture.replace(b"checked", b"unknown"),
            fixture.replace(b"scratch", b"bad id"), b" " * 65537):
    source.write_bytes(bad)
    before = snapshot()
    install(reason=b"station.json")
    assert snapshot() == before
source.unlink()
install(reason=b"station.json")
source.write_bytes(fixture)
third = home / "other"
third.write_bytes(b"untouched")
backup.unlink()
for link in ("symlink", "hardlink", "directory"):
    if link == "directory":
        backup.mkdir()
    elif link == "hardlink":
        os.link(third, backup)
    else:
        backup.symlink_to(third)
    before = snapshot()
    install(reason=b"backup")
    assert snapshot() == before and third.read_bytes() == b"untouched"
    backup.rmdir() if backup.is_dir() else backup.unlink()
target.unlink()
target.symlink_to(third)
install(reason=b"symlink")
assert third.read_bytes() == b"untouched"
target.unlink()
target.parent.rmdir()
target.parent.symlink_to(home)
install(reason=b"symlink")
target.parent.unlink()
target.parent.mkdir()
target.write_bytes(b"mine")
before = snapshot()
install(reason=b"changed since", edit=lambda: target.write_bytes(b"saved during prompt"))
assert snapshot() == before[:2] + [b"saved during prompt"]
print("PASS unsafe files, malformed facts and a save during confirmation")

remove()
facts("é" * 101)
install(reason=b"invalid")
texts = ["é" * 100] * 6 + ["a"]
facts(*texts)
install()
room = 1536 - len(paths[0].read_bytes())
texts[-1] += "a" * room
facts(*texts)
install()
assert all(len(p.read_bytes()) == 1536 for p in paths[:2])
before = snapshot()
texts[-1] += "a"
facts(*texts)
install(reason=b"1536")
assert snapshot() == before
remove()
print("PASS 200 byte facts and 1536 / 1537 byte blocks")

source.write_bytes(fixture)
for path in paths:
    path.write_bytes(b"keep me")
install()
PY

    export HIMMEL_UPDATE_VERBOSE=1 HIMMEL_UPDATE_NO_SUDO=1 HERMES_HOME="$TMP/absent"
    export HIMMEL_UPDATE_CLAUDE_BIN="$TMP/claude" npm_config_fetch_retries=0
    printf '#!/bin/sh\necho "2.1.357 (Claude Code)"\n' > "$TMP/claude"
    chmod +x "$TMP/claude"
    git init -q "$TMP/update" || exit 1
    cd "$TMP/update" || exit 1
    mkdir -p scripts/guardrails scripts/lib
    cp "$here/himmel-update.sh" scripts/
    cp "$here/guardrails/lib.sh" scripts/guardrails/
    cp "$here"/lib/{cadence-format,resolve-hermes-py,load-dotenv,resolve-bun,claude-version,update-channel,plugin-cache-drift}.sh scripts/lib/
    cat > scripts/lib/station-facts-block.sh <<'STUB'
echo "$1" >> "$HOME/calls"
STUB
    git add scripts || exit 1
    git -c user.email=fixture@example.org -c user.name=fixture commit -qm fixture || exit 1
    git clone -q --bare . "$TMP/upstream.git" || exit 1
    git remote add origin "$TMP/upstream.git" || exit 1
    git fetch -q origin || exit 1
    git branch -q -u "origin/$(git branch --show-current)" || exit 1
    bash scripts/himmel-update.sh --check > "$TMP/check.log" 2>&1 || { tail "$TMP/check.log"; exit 1; }
    test ! -f "$HOME/calls" || exit 1
    bash scripts/himmel-update.sh > "$TMP/update.log" 2>&1 || { tail "$TMP/update.log"; exit 1; }
    test "$(cat "$HOME/calls")" = "--update" || exit 1
    echo "PASS only the ordinary update checks station facts"
) || exit 1

CLI="$here/uninstall.sh"
# shellcheck source=tests/testlib-uninstall.sh
. "$here/tests/testlib-uninstall.sh" || exit 1
link_hermetic_tool python3 "$HBIN" || exit 1
for name in .codex .gemini .claude; do
    mkdir -p "$SUITE_HOME/$name"
    cp -R "$TMP/home/$name/." "$SUITE_HOME/$name/" || exit 1
done
mk_state
uninstall_fixture() {
    HOME="$SUITE_HOME" PATH="$HBIN" HIMMEL_UNINSTALL_REAL_HOME=1 TELEGRAM_CHANNEL_DIR="$CHANNEL" BRIDGE_ROOT="$BRIDGE" \
        bash "$CLI" --yes --skip-tasks --skip-plugins --skip-hooks "$@" </dev/null
}
uninstall_fixture --dry-run > "$TMP/preview" || exit 1
grep -q 'would remove station facts' "$TMP/preview" || exit 1
grep -q 'HIMMEL:station-facts' "$SUITE_HOME/.codex/AGENTS.md" || exit 1
uninstall_fixture > "$TMP/removed" || { tail "$TMP/removed"; exit 1; }
printf 'keep me' > "$TMP/expected"
for file in .codex/AGENTS.md .gemini/GEMINI.md .claude/CLAUDE.md; do
    cmp "$TMP/expected" "$SUITE_HOME/$file" || exit 1
done
echo "PASS uninstall preserves all three files outside the block"
