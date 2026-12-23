#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+, python3, node.
# profiles.sh list|show — browse the five profile sources (install, launch, agent, route, antigravity).
#   profiles.sh list [--kind <kind>] [--json]
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd -P)"
gen="$here/../docs/gen-profiles-catalog.sh"
usage() { echo "usage: profiles.sh list [--kind <install|launch|agent|route|antigravity>] [--json] | show <name> [--kind <kind>] [--json]" >&2; exit 2; }

cmd="${1:-}"
[ $# -eq 0 ] || shift
name=''
kind=''
json=0
case "$cmd" in
    list) ;;
    show) case "${1:-}" in ''|-*) usage ;; *) name="$1"; shift ;; esac ;;
    *) usage ;;
esac
while [ $# -gt 0 ]; do
    case "$1" in
        --kind) [ $# -ge 2 ] || usage; kind="$2"; shift 2 ;;
        --json) json=1; shift ;;
        *) usage ;;
    esac
done
case "$kind" in ''|install|launch|agent|route|antigravity) ;; *) echo "profiles: unknown kind '$kind'" >&2; exit 2 ;; esac

data="$(bash "$gen" --entries-json)" || { echo "profiles: could not read the profile sources" >&2; exit 2; }
printf '%s' "$data" | python3 -I -c '
import json, sys
cmd, name, kind, as_json = sys.argv[1:5]
entries = json.load(sys.stdin)
if kind:
    entries = [e for e in entries if e["kind"] == kind]
if cmd == "show":
    entries = [e for e in entries if e["name"] == name]
    if not entries:
        print("profiles: no profile named %s%s" % (name, " of kind " + kind if kind else ""), file=sys.stderr)
        sys.exit(1)
if as_json == "1":
    print(json.dumps(entries, indent=1))
elif cmd == "list":
    for e in entries:
        print("%-12s %-28s %-12s %-14s %s" % (e["kind"], e["name"], e["model"], e["effort"], e["launch_line"]))
else:
    for k in ("install", "launch", "agent", "route", "antigravity"):
        group = [e for e in entries if e["kind"] == k]
        for e in group:
            print("== %s: %s (%s)" % (k, e["name"], e["source"]))
            for f in ("model", "effort", "tools", "mcp", "permission_mode", "launch_line"):
                print("%-16s %s" % (f.replace("_", " "), e[f]))
            print()
' "$cmd" "$name" "$kind" "$json"
