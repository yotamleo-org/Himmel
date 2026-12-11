#!/usr/bin/env bash
# standalone-cli: chief — the replay gate, run before a spare mark in the routing table is cleared; run it from a worktree or outside a Claude session, as the seam guard refuses its overrides from the primary checkout
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/prim.sh
. "$HERE/../lib/prim.sh" || { echo "fable-spare-replay: cannot load prim.sh" >&2; exit 1; }
# shellcheck source=scripts/lib/usage-left.sh
. "$HERE/../lib/usage-left.sh" || { echo "fable-spare-replay: cannot load usage-left.sh" >&2; exit 1; }

usage() { echo "usage: fable-spare-replay.sh --ledger <file> --from <iso> --to <iso> [--cap <n>] [--points <n>]" >&2; exit 2; }

ledger=""; from=""; to=""; cap=2; points=5
while [ "$#" -gt 0 ]; do
    [ "$#" -ge 2 ] || usage
    case "$1" in
        --ledger) ledger="$2" ;;
        --from) from="$2" ;;
        --to) to="$2" ;;
        --cap) cap="$2" ;;
        --points) points="$2" ;;
        *) usage ;;
    esac
    shift 2
done
[ -r "$ledger" ] || usage
case "$cap" in ''|*[!0-9]*) usage ;; esac
case "$points" in ''|*[!0-9]*) usage ;; esac
from_epoch="$(jq -rn --arg t "$from" '$t | fromdateiso8601' 2>/dev/null)" || usage
to_epoch="$(jq -rn --arg t "$to" '$t | fromdateiso8601' 2>/dev/null)" || usage

export CADENCE_USAGE_MAX_AGE=600
work="$(tmpdir)" || exit 1
trap 'rm -rf "$work"' EXIT

while IFS= read -r account; do
    login_samples "$ledger" "$account" $((from_epoch - 86400)) seven_day_reset,five_hour,fable_used,fable_reset \
        > "$work/$account.samples" || { echo "fable-spare-replay: cannot read the ledger samples" >&2; exit 1; }
done < <(jq -Rr 'fromjson? | objects | .account // empty | strings | select(test("\\A[0-9a-f]{16}\\z"))' "$ledger" | sort -u)

python3 -I - "$HERE/../lib/usage-preflight.sh" "$work" "$from_epoch" "$to_epoch" "$cap" "$points" <<'PY'
import datetime
import glob
import hashlib
import json
import os
import subprocess
import sys

preflight, work = sys.argv[1], sys.argv[2]
begin, end, cap, points = (int(a) for a in sys.argv[3:7])
SPREAD, CARRY, DAY, WEEK = 21600, 7200, 86400, 604800


def iso(t):
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def epoch(s):
    return int(datetime.datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc).timestamp())


def number(s):
    return None if s == "-" else float(s)


def reading(account, cache, rows):
    paths = {k: os.path.join(work, "replay-" + k) for k in ("cache.json", "ledger.jsonl", "claude.json")}
    with open(paths["cache.json"], "w") as f:
        json.dump(cache, f)
    with open(paths["ledger.jsonl"], "w") as f:
        f.writelines(json.dumps(r) + "\n" for r in rows)
    env = dict(os.environ, CADENCE_USAGE_CACHE=paths["cache.json"], CADENCE_USAGE_LEDGER=paths["ledger.jsonl"],
               CADENCE_USAGE_NOW=str(cache["primaries_refreshed_at"]), CADENCE_USAGE_SKIP_REFRESH="1",
               CADENCE_USAGE_MAX_AGE="600", CLAUDE_ACCOUNT_CONFIG=paths["claude.json"])
    run = subprocess.run(["bash", preflight, "--fable-spare"], env=env, capture_output=True, text=True,
                         stdin=subprocess.DEVNULL)
    if run.returncode != 0 or "fable_spare=" not in run.stdout:
        sys.exit("fable-spare-replay: usage-preflight.sh --fable-spare failed (rc=%d): %s" % (run.returncode, run.stderr.strip()))
    return run.stdout.startswith("bank-preflight: fable_spare=yes ")


yes_hours = launched = failures = 0
episodes, unspent = [], []
for path in sorted(glob.glob(os.path.join(work, "*.samples"))):
    account = os.path.basename(path).split(".")[0]
    uuid = "replay-" + account
    alias = hashlib.sha256(uuid.encode()).hexdigest()[:16]
    with open(os.path.join(work, "replay-claude.json"), "w") as f:
        json.dump({"oauthAccount": {"accountUuid": uuid}}, f)
    windows = {}
    for line in open(path):
        at, used, reset, five, fable, fable_reset = line.split()
        if reset == "-" or int(at) > end:
            continue
        windows.setdefault(round(epoch(reset) / 3600) * 3600, []).append(
            (int(at), float(used), number(five), number(fable), fable_reset))
    for reset, samples in sorted(windows.items()):
        samples.sort(key=lambda s: s[0])
        launches, yes = [], []

        def added(t):
            return sum(points * min(max(t - start, 0), SPREAD) / SPREAD for start in launches)

        hour = max(begin, reset - WEEK)
        hour += -hour % 3600
        while hour < min(end, reset):
            seen = [s for s in samples if s[0] <= hour]
            if seen and hour - seen[-1][0] <= CARRY:
                _, used, five, fable, fable_reset = seen[-1]
                cache = {"account": alias, "primaries_refreshed_at": hour,
                         "five_hour": {} if five is None else {"utilization": five},
                         "seven_day": {"utilization": round(used + added(hour), 2), "resets_at": iso(reset)},
                         "model_scoped": [] if fable is None else [
                             {"display_name": "Fable", "utilization": round(fable + added(hour), 2),
                              "resets_at": fable_reset}]}
                rows = [{"ts": iso(s[0]), "account": alias, "age": "0",
                         "seven_day": "%.2f" % (s[1] + added(s[0])),
                         "fable_used": "" if s[3] is None else "%.2f" % (s[3] + added(s[0]))}
                        for s in seen if s[0] >= hour - DAY]
                if reading(account, cache, rows):
                    yes.append(hour)
                    if sum(1 for start in launches if start > hour - SPREAD) < cap:
                        launches.append(hour)
            hour += 3600
        runs = []
        for hour in yes:
            if runs and hour - runs[-1][1] == 3600:
                runs[-1][1] = hour
            else:
                runs.append([hour, hour])
        for first, last in runs:
            episodes.append(account)
            horizon = min(last + DAY, reset - DAY - 1)
            held = [s for s in samples if s[0] <= horizon]
            checks = [(s, s[0]) for s in held if s[0] >= first]
            if held and horizon >= first:
                checks.append((held[-1], horizon))
            failures += any(max(s[1], s[3] or 0) + added(t) >= 95 for s, t in checks)
        yes_hours += len(yes)
        launched += len(launches)
        last_sample = samples[-1]
        op = "=" if reset - last_sample[0] <= CARRY else "<="
        unspent.append("replay: unspent account=%s reset=%s weekly%s%.1f fable%s%s" % (
            account, iso(reset), op, max(0, 100 - last_sample[1]), op,
            "?" if last_sample[3] is None else "%.1f" % max(0, 100 - last_sample[3])))

logins = len(set(episodes))
if len(episodes) < 5 or logins < 2:
    verdict = "not enough data"
else:
    verdict = "pass" if failures <= len(episodes) // 10 else "fail"
print("replay: points=%d cap=%d yes_hours=%d episodes=%d logins=%d failures=%d launches=%d verdict=%s" % (
    points, cap, yes_hours, len(episodes), logins, failures, launched, verdict))
for line in unspent:
    print(line)
PY
