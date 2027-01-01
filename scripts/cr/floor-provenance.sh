#!/usr/bin/env bash
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/git-clean.sh
. "$here/../lib/git-clean.sh" || { echo "floor-provenance: cannot load git-clean.sh" >&2; exit 2; }
git_env_scrub
git_dir="" head="" family="" stamp_line=0
while [ $# -gt 0 ]; do
    case "$1" in
        --stamp-line) stamp_line=1; shift ;;
        --git-dir|--head|--family)
            [ $# -ge 2 ] || { echo "floor-provenance: $1 needs a value" >&2; exit 2; }
            case "$1" in --git-dir) git_dir="$2" ;; --head) head="$2" ;; *) family="$2" ;; esac
            shift 2 ;;
        *) echo "floor-provenance: unknown option $1" >&2; exit 2 ;;
    esac
done
[ -n "$git_dir" ] && [ -n "$head" ] || { echo "floor-provenance: --git-dir and --head are required" >&2; exit 2; }

export GIT_DIR="$git_dir"
why() { printf '%s\n' "$1"; exit 1; }
art="$git_dir/cr-floor/$head.json"
[ -s "$art" ] || why "no floor artifact at $art"
snap=$(mktemp "$git_dir/cr-floor/.snap.XXXXXX") || why "cannot snapshot floor artifact $art"
trap 'rm -f "$snap"' EXIT
cp "$art" "$snap" || why "cannot snapshot floor artifact $art"
[ -s "$snap" ] || why "no floor artifact at $art"
fields=$(ART="$snap" node -e '
  try { const a = JSON.parse(require("fs").readFileSync(process.env.ART, "utf8"));
        const ok = typeof a.head === "string" && typeof a.base === "string" &&
                   typeof a.diff_hash === "string" && typeof a.session_id === "string" &&
                   a.session_id.trim() !== "" && Array.isArray(a.findings);
        console.log(ok ? [a.head, a.base, a.diff_hash].join(" ") : "");
  } catch (_) { console.log(""); }' 2>/dev/null)
[ -n "$fields" ] || why "floor artifact $art is malformed (needs head, base, diff_hash, session_id, findings)"
read -r a_head a_base a_hash <<<"$fields"
[ "$a_head" = "$head" ] || why "floor artifact names head $a_head, not $head"
case "$a_base" in *[!0-9a-f]*|'') why "floor artifact base '$a_base' is not a commit sha" ;; esac
# shellcheck source=scripts/lib/review-default-base.sh
if ! { [ -f "$here/../lib/review-default-base.sh" ] && . "$here/../lib/review-default-base.sh" && ref=$(cr_default_base_ref); }; then
    why "no remote default branch (origin/HEAD or origin/main) to bind the floor artifact base to"
fi
git merge-base --is-ancestor "$a_base" "$ref" 2>/dev/null ||
    why "floor artifact base ${a_base:0:8} is not on the default branch ($ref) - the review did not cover the whole branch"
got=$(git -c core.abbrev=10 diff --no-color --no-ext-diff "$a_base...$head" 2>/dev/null | git hash-object --stdin 2>/dev/null)  # swallow-ok: an empty hash fails the comparison below, which refuses
{ [ -n "$got" ] && [ "$got" = "$a_hash" ]; } ||
    why "floor artifact diff hash $a_hash does not match the diff $a_base...${head:0:8} ($got)"
[ -f "$here/../handover/claude-floor.mjs" ] || why "the stamp verifier $here/../handover/claude-floor.mjs is missing"
if ! got=$(node "$here/../handover/claude-floor.mjs" verify "$snap" 2>&1); then
    why "${got#claude-floor: }"
fi
verified_line=$got
if [ -n "$family" ]; then
    got=$(ART="$snap" node -e '
      try { const a = JSON.parse(require("fs").readFileSync(process.env.ART, "utf8"));
            console.log(String(a.model) + " " + String(a.family));
      } catch (_) { console.log(""); }' 2>/dev/null)
    [ "$got" = "$family-floor $family" ] || why "floor artifact is labelled '$got', not '$family-floor $family'"
    [ "$family" = claude ] || why "no isolated headless $family floor dispatcher is installed, so no $family floor review can have run; a $family-labelled artifact signed with the shared floor key is a forgery"
fi
[ "$stamp_line" -eq 0 ] || printf '%s\n' "$verified_line"
exit 0
