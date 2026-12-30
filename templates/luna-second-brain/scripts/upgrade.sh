#!/usr/bin/env bash
# upgrade.sh — content-preserving vault/template upgrade: refreshes template-owned files from a fresh himmel template without touching user content.
# Usage: bash scripts/upgrade.sh [--template-dir DIR] [--vault-dir DIR] [--check] [--dry-run] [--yes] [--backup-dir DIR] [--keep REL] [--take REL] [--take-all] [--with-github-sync]
# Exit: 0 applied/current/dry-run/aborted; 1 partial (stamp NOT written); 2 env/usage; 3 NEEDS-RECONCILE (withheld local edits, stamp NOT written).
set -uo pipefail

TEMPLATE_DIR=""
VAULT_DIR=""
DRY_RUN=0
PLAN_PATHS_OUT=0
ASSUME_YES=0
CHECK_ONLY=0
BACKUP_DIR=""
declare -a KEEP_LIST=()
declare -a TAKE_LIST=()
TAKE_ALL=0
case "${LUNA_WITH_GITHUB_SYNC:-}" in
    ""|0) WITH_GITHUB_SYNC=0 ;;
    *)    WITH_GITHUB_SYNC=1 ;;
esac
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

while [ $# -gt 0 ]; do
    case "$1" in
        --template-dir)     TEMPLATE_DIR="${2:-}"; shift 2 ;;
        --vault-dir)        VAULT_DIR="${2:-}"; shift 2 ;;
        --backup-dir)       BACKUP_DIR="${2:-}"; shift 2 ;;
        --keep)             [ $# -ge 2 ] || { echo "upgrade: --keep requires a value" >&2; exit 2; }
                             KEEP_LIST+=("$2"); shift 2 ;;
        --take)             [ $# -ge 2 ] || { echo "upgrade: --take requires a value" >&2; exit 2; }
                             TAKE_LIST+=("$2"); shift 2 ;;
        --take-all|--take-template) TAKE_ALL=1; shift ;;
        --dry-run)          DRY_RUN=1; shift ;;
        --check)            CHECK_ONLY=1; shift ;;
        --plan-paths)       PLAN_PATHS_OUT=1; shift ;;
        --with-github-sync) WITH_GITHUB_SYNC=1; shift ;;
        --yes|-y)           ASSUME_YES=1; shift ;;
        -h|--help)
            cat <<'USAGE'
upgrade.sh — content-preserving vault/template upgrade

  bash scripts/upgrade.sh [--template-dir DIR] [--vault-dir DIR] [--check] [--dry-run] [--yes]

  --template-dir DIR  fresh himmel template root (default: --template-dir >
                      $HIMMEL_DIR/templates/luna-second-brain > $HOME-relative
                      candidate paths (github/{himmel,Himmel}) > sibling scan).
  --vault-dir DIR     the vault to upgrade (default: scripts/.. — run from a vault).
  --check             print a one-line nudge of whether an upgrade is available
                      (no banner, no plan, no changes), then exit 0.
  --dry-run           print the plan, make zero filesystem changes.
  --plan-paths        after the plan, print one PLAN-PATH<TAB><action><TAB><path>
                      row per plan entry (annotation-free; for scripts).
  --yes, -y           skip the confirm prompt.
  --backup-dir DIR    (optional) pre-computed backup dest, named in the
                      local-edit-withheld message.
  --keep REL          (repeatable) keep the vault's content for a
                      local-edit-withheld file <rel> over the template's;
                      records the decision so the stamp advances.
  --take REL          (repeatable) write the template's copy over the vault's
                      <rel>, even a kept one, even on a current vault.
  --take-all          (alias --take-template) take the template's copy of every
                      withheld file. A still-valid --keep decision and your own
                      root CLAUDE.md stay; name them with --take.

Your own overrides survive every upgrade: CLAUDE.local.md, any *.local or
*.local.* file under scripts/, and any file the template does not ship.
  --with-github-sync  install the optional github-sync plugin (env twin:
                      LUNA_WITH_GITHUB_SYNC=1). Mutually exclusive with
                      vault-autosync.sh; a vault that already has it
                      ENABLED keeps it with no flag needed, but only files
                      missing from the install get written (skip-if-present).

Refreshes template-owned files (scripts, .obsidian config, plugin assets, docs)
WITHOUT touching user content (journal, notes, clips). Version source = the
template's marketplace.json metadata.version vs the vault's .vault-template.json.
USAGE
            exit 0 ;;
        *) echo "upgrade: unknown argument: $1" >&2; exit 2 ;;
    esac
done

pick_template_root() {
    local rel="$1" root tdir key first_dir="" first_key=""
    while IFS= read -r root; do
        [ -n "$root" ] || continue
        tdir="$root/$rel"
        [ -f "$tdir/marketplace/.claude-plugin/marketplace.json" ] || continue
        key="$(stat -c '%d:%i' "$tdir" 2>/dev/null || stat -f '%d:%i' "$tdir" 2>/dev/null)"
        [ -n "$key" ] || key="$(printf '%s' "$tdir" | tr '[:upper:]' '[:lower:]')"
        if [ -z "$first_dir" ]; then
            first_dir="$tdir"; first_key="$key"
        elif [ "$key" != "$first_key" ]; then
            echo "upgrade: WARNING — multiple himmel checkouts found; using $first_dir. Pass --template-dir or set HIMMEL_DIR to disambiguate." >&2
            break
        fi
    done
    [ -n "$first_dir" ] || return 1
    printf '%s' "$first_dir"
}

resolve_template() {
    local rel="templates/luna-second-brain" got
    if [ -n "$TEMPLATE_DIR" ]; then printf '%s' "$TEMPLATE_DIR"; return; fi
    if [ -n "${HIMMEL_DIR:-}" ] && [ -d "$HIMMEL_DIR/$rel" ]; then printf '%s' "$HIMMEL_DIR/$rel"; return; fi
    if [ -n "${HOME:-}" ]; then
        if got="$(printf '%s\n' \
                "$HOME/github/himmel" "$HOME/github/Himmel" \
                "$HOME/Documents/github/himmel" "$HOME/Documents/github/Himmel" \
                | pick_template_root "$rel")"; then
            printf '%s' "$got"; return
        fi
    fi
    local base; base="$(cd "$VAULT_DIR/.." 2>/dev/null && pwd)"
    if [ -n "$base" ]; then
        local c
        if got="$( { for c in "$base"/himmel "$base"/Himmel "$base"/*/; do printf '%s\n' "${c%/}"; done; } | pick_template_root "$rel")"; then
            printf '%s' "$got"; return
        fi
    fi
    return 1
}

if [ -z "$VAULT_DIR" ]; then VAULT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"; fi
if [ ! -d "$VAULT_DIR" ]; then echo "upgrade: vault dir does not exist: $VAULT_DIR" >&2; exit 2; fi
VAULT_DIR="$(cd "$VAULT_DIR" && pwd)"

if ! TEMPLATE_DIR="$(resolve_template)"; then
    echo "upgrade: could not locate the himmel template. Pass --template-dir DIR or set HIMMEL_DIR." >&2
    exit 2
fi
if [ ! -d "$TEMPLATE_DIR" ]; then echo "upgrade: template dir does not exist: $TEMPLATE_DIR" >&2; exit 2; fi
TEMPLATE_DIR="$(cd "$TEMPLATE_DIR" && pwd)"

MARKETPLACE_JSON="$TEMPLATE_DIR/marketplace/.claude-plugin/marketplace.json"
if [ ! -f "$MARKETPLACE_JSON" ]; then
    echo "upgrade: template marketplace.json not found at $MARKETPLACE_JSON — not a luna-second-brain template?" >&2
    exit 2
fi

_resolve_python() {
    for c in python3 python; do
        if command -v "$c" >/dev/null 2>&1 \
           && [ "$("$c" -c 'print(1)' 2>/dev/null)" = "1" ]; then
            printf '%s\n' "$c"; return 0
        fi
    done
    return 1
}
PYTHON="$(_resolve_python || true)"
[ -n "$PYTHON" ] || { echo "upgrade: required tool not on PATH: a working python (tried python3/python)" >&2; exit 2; }

for _t in git sha256sum; do
    command -v "$_t" >/dev/null 2>&1 || { echo "upgrade: required tool not on PATH: $_t" >&2; exit 2; }
done

TEMPLATE_VERSION="$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1]))["metadata"]["version"])' "$MARKETPLACE_JSON" 2>/dev/null)"
if [ -z "$TEMPLATE_VERSION" ]; then echo "upgrade: could not read metadata.version from $MARKETPLACE_JSON" >&2; exit 2; fi

STAMP="$VAULT_DIR/.vault-template.json"
if [ -f "$STAMP" ]; then
    if ! VAULT_VERSION="$("$PYTHON" -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version",""))' "$STAMP" 2>/dev/null)" || [ -z "$VAULT_VERSION" ]; then
        echo "upgrade: WARNING — $STAMP is unreadable or has no version; treating vault as un-stamped (full pass)." >&2
        VAULT_VERSION="0.0.0"
    fi
else
    VAULT_VERSION="0.0.0"
fi

BASELINE_ERROR=0
BASELINE_ERROR_REASON=""
SNAPSHOT_MAP=""
if [ -f "$STAMP" ]; then
    if ! SNAPSHOT_MAP="$("$PYTHON" - "$STAMP" 2>/dev/null <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
if not isinstance(d, dict):
    sys.exit(1)
if "files" not in d:
    sys.exit(0)  # legacy stamp, no files key at all — fall back to git.
files = d.get("files")
if not isinstance(files, dict):
    sys.exit(1)  # present but unusable (e.g. explicit "files": null) — an error, not legacy.
for rel in sorted(files):
    sha = files[rel]
    # A rel with a tab/newline in it would corrupt the row format; such a path
    # cannot come from the writer in this script, so skip rather than trust it.
    if isinstance(sha, str) and isinstance(rel, str) and not (set("\t\n\r") & set(rel)):
        print("%s\t%s" % (rel, sha))
PY
)"; then
        SNAPSHOT_MAP=""
        BASELINE_ERROR=1
        BASELINE_ERROR_REASON="snapshot unreadable"
    fi
fi

KEPT_MAP=""
if [ -f "$STAMP" ]; then
    KEPT_MAP="$("$PYTHON" - "$STAMP" 2>/dev/null <<'PY'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(0)
kept = d.get("kept") if isinstance(d, dict) else None
if not isinstance(kept, dict):
    sys.exit(0)
for rel in sorted(kept):
    sha = kept[rel]
    if isinstance(sha, str) and isinstance(rel, str) and not (set("\t\n\r") & set(rel)):
        print("%s\t%s" % (rel, sha))
PY
)"
fi

kept_sha() {
    local want="$1" rel sha
    [ -n "$KEPT_MAP" ] || return 1
    while IFS="$(printf '\t')" read -r rel sha; do
        if [ "$rel" = "$want" ] && [ -n "$sha" ]; then
            printf '%s' "$sha"
            return 0
        fi
    done <<EOF
$KEPT_MAP
EOF
    return 1
}

is_take_requested() {
    local want="$1" k
    [ "${#TAKE_LIST[@]}" -gt 0 ] || return 1
    for k in "${TAKE_LIST[@]}"; do
        [ "$k" = "$want" ] && return 0
    done
    return 1
}

is_keep_requested() {
    local want="$1" k
    [ "${#KEEP_LIST[@]}" -gt 0 ] || return 1
    for k in "${KEEP_LIST[@]}"; do
        [ "$k" = "$want" ] && return 0
    done
    return 1
}

snapshot_sha() {
    local want="$1" rel sha
    [ -n "$SNAPSHOT_MAP" ] || return 1
    while IFS="$(printf '\t')" read -r rel sha; do
        if [ "$rel" = "$want" ] && [ -n "$sha" ]; then
            printf '%s' "$sha"
            return 0
        fi
    done <<EOF
$SNAPSHOT_MAP
EOF
    return 1
}

ver_lt() {
    [ "$1" = "$2" ] && return 1
    local lo; lo="$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)"
    [ "$lo" = "$1" ]
}

if [ "$CHECK_ONLY" = 1 ]; then
    if ver_lt "$VAULT_VERSION" "$TEMPLATE_VERSION"; then
        echo "luna-second-brain: template v$TEMPLATE_VERSION available (vault is v$VAULT_VERSION). Run: bash scripts/upgrade.sh (or /luna-upgrade)."
    else
        echo "luna-second-brain: vault is current (v$VAULT_VERSION)."
    fi
    exit 0
fi

echo "==> luna-second-brain upgrade"
echo "    template : $TEMPLATE_DIR (v$TEMPLATE_VERSION)"
echo "    vault    : $VAULT_DIR (v$VAULT_VERSION)"
echo ""

if { [ "$VAULT_VERSION" = "$TEMPLATE_VERSION" ] && [ "$TAKE_ALL" = 0 ] && [ "${#TAKE_LIST[@]}" -eq 0 ]; } \
    || { [ "$VAULT_VERSION" != "$TEMPLATE_VERSION" ] && ! ver_lt "$VAULT_VERSION" "$TEMPLATE_VERSION"; }; then
    echo "Vault is already current (v$VAULT_VERSION) — nothing to do."
    exit 0
fi

STAMP_COMMIT=""
if git -C "$VAULT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git -C "$VAULT_DIR" rev-parse --verify -q HEAD >/dev/null 2>&1
    head_rc=$?
    if [ "$head_rc" -eq 1 ]; then
        :
    elif [ "$head_rc" -ne 0 ]; then
        BASELINE_ERROR=1
        BASELINE_ERROR_REASON="git rev-parse failed"
    elif ! STAMP_COMMIT="$(git -C "$VAULT_DIR" log -1 --format=%H -- .vault-template.json 2>/dev/null)"; then
        STAMP_COMMIT=""
        BASELINE_ERROR=1
        BASELINE_ERROR_REASON="git log failed"
    fi
fi

withhold_notice() {
    local rel="$1" prov="$2" backup_note="none (no --backup-dir given for this run)"
    [ -n "$BACKUP_DIR" ] && backup_note="$BACKUP_DIR/$rel"
    echo "  local edits withheld (not overwritten): $rel (backup: $backup_note) [baseline: $prov]"
}

snapshot_git_equiv() {
    local rel="$1" dst="$2" snap="$3" committed rc=1
    [ "$BASELINE_ERROR" = 0 ] && [ -n "$STAMP_COMMIT" ] || return 1
    committed="$(mktemp -t luna-upgrade.XXXXXX)" && [ -e "$committed" ] || return 1
    if git -C "$VAULT_DIR" show "$STAMP_COMMIT:./$rel" > "$committed" 2>/dev/null \
        && [ "sha256:$(sha_of "$committed")" = "$snap" ] \
        && content_equiv "$committed" "$dst" "$rel"; then
        rc=0
    fi
    rm -f "$committed"
    return $rc
}

has_local_edit() {
    local rel="$1" dst="$2" print="${3:-0}"
    [ -f "$dst" ] || return 1

    local snap dst_sha
    if snap="$(snapshot_sha "$rel")" && [ -n "$snap" ]; then
        dst_sha="sha256:$(sha_of "$dst")"
        if [ "$snap" != "$dst_sha" ]; then
            snapshot_git_equiv "$rel" "$dst" "$snap" && return 1
            if [ "$print" = 1 ]; then
                withhold_notice "$rel" "snapshot"
                echo "    recorded at the last upgrade: $snap"
                echo "    on disk now:                  $dst_sha"
            fi
            return 0
        fi
        return 1
    fi

    if [ "$BASELINE_ERROR" = 1 ]; then
        [ "$print" = 1 ] && echo "  could not determine the upgrade baseline ($BASELINE_ERROR_REASON) — withholding $rel as a precaution"
        return 0
    fi
    [ -n "$STAMP_COMMIT" ] || return 1
    local cat_err
    if ! cat_err="$(git -C "$VAULT_DIR" cat-file -e "$STAMP_COMMIT:./$rel" 2>&1)"; then
        case "$cat_err" in
            *"does not exist"*)
                return 1
                ;;
            *)
                [ "$print" = 1 ] && echo "  could not verify local edits for $rel (git cat-file failed) — withholding the write as a precaution"
                return 0
                ;;
        esac
    fi
    local committed; committed="$(mktemp -t luna-upgrade.XXXXXX)"
    if [ -z "$committed" ] || [ ! -e "$committed" ]; then
        [ "$print" = 1 ] && echo "  could not verify local edits for $rel (mktemp failed) — withholding the write as a precaution"
        return 0
    fi
    if ! git -C "$VAULT_DIR" show "$STAMP_COMMIT:./$rel" > "$committed" 2>/dev/null; then
        rm -f "$committed"
        [ "$print" = 1 ] && echo "  could not verify local edits for $rel (git show failed) — withholding the write as a precaution"
        return 0
    fi
    if ! content_equiv "$committed" "$dst" "$rel"; then
        if [ "$print" = 1 ]; then
            withhold_notice "$rel" "git"
            if command -v diff >/dev/null 2>&1; then
                diff -u "$committed" "$dst" | sed 's/^/    /'
            fi
        fi
        rm -f "$committed"
        return 0
    fi
    rm -f "$committed"
    return 1
}

own_root_claude() {
    [ "$1" = CLAUDE.md ] && [ -f "$2" ] || return 1
    ! snapshot_sha "$1" >/dev/null || return 1
    ! grep -q -- '-m pre_commit install' "$2"
}

classify() {
    if [[ "$1" == CLAUDE.local.md || "$1" == scripts/*.local || "$1" == scripts/*.local.* ]]; then echo skip; return; fi
    case "$1" in
        _CLAUDE.md)                                   echo threeway ;;
        AGENTS.md|CLAUDE.md)                          echo overwrite ;;
        _Templates/*.md)                             echo report ;;
        .obsidian/community-plugins.json)             echo jsonmerge ;;
        .obsidian/plugins/*/data.json)                echo skipexists ;;
        .obsidian/plugins/*/main.js|.obsidian/plugins/*/manifest.json|.obsidian/plugins/*/styles.css) echo skipexists ;;
        .feed-clip-feeds)                             echo skipexists ;;
        .obsidian/PLUGINS-SETUP.md)                   echo overwrite ;;
        .obsidian/app.json|.obsidian/appearance.json|.obsidian/graph.json|.obsidian/core-plugins.json) echo overwrite ;;
        scripts/*)                                    echo overwrite ;;
        docs/*)                                       echo overwrite ;;
        .pre-commit-config.yaml)                      echo overwrite ;;
        marketplace/.claude-plugin/marketplace.json)  echo overwrite ;;
        .env.example|.gitignore|.gitattributes|.gitleaks.toml|README.md) echo overwrite ;;
        *)                                            echo skip ;;
    esac
}

if [ "${#TAKE_LIST[@]}" -gt 0 ]; then
    for _rel in "${TAKE_LIST[@]}"; do
        case "$_rel" in ./*|*/./*|*//*|*..*) echo "upgrade: --take $_rel: name the file as the plan prints it" >&2; exit 2 ;; esac
        if [ ! -f "$TEMPLATE_DIR/$_rel" ] || [ "$(classify "$_rel")" != overwrite ]; then
            echo "upgrade: --take $_rel: not a file an upgrade overwrites" >&2
            exit 2
        fi
        if is_keep_requested "$_rel"; then
            echo "upgrade: --take and --keep both name $_rel — pick one" >&2
            exit 2
        fi
    done
fi

write_file() {
    local src="$1" dst="$2" original="${3:-}"
    mkdir -p "$(dirname "$dst")"
    local tmp="$dst.upgrade-tmp.$$"
    if cp "$src" "$tmp" 2>/dev/null && { [ -z "$original" ] || cmp -s "$original" "$dst"; } \
        && mv "$tmp" "$dst" 2>/dev/null; then
        return 0
    fi
    rm -f "$tmp" 2>/dev/null
    echo "  WARN: could not update $dst (left as-is)" >&2
    return 1
}

sha_of() { if [ -f "$1" ]; then sha256sum "$1" | cut -d' ' -f1; else echo MISSING; fi; }

JQ_NOTED=0
content_equiv() {
    local a="$1" b="$2" rel="$3" va vb raw_a raw_b
    [ "$(sha_of "$a")" = "$(sha_of "$b")" ] && return 0
    [ -f "$a" ] && [ -f "$b" ] || return 1
    raw_a="$({ cat "$a"; printf x; } 2>/dev/null)"; raw_a="${raw_a%x}"
    raw_b="$({ cat "$b"; printf x; } 2>/dev/null)"; raw_b="${raw_b%x}"
    va="${raw_a%$'\n'}"; vb="${raw_b%$'\n'}"
    [ "$va" = "$vb" ] && return 0
    local va_eol="${raw_a//$'\r\n'/$'\n'}" vb_eol="${raw_b//$'\r\n'/$'\n'}"
    va_eol="${va_eol%$'\n'}"; vb_eol="${vb_eol%$'\n'}"
    [ "$va_eol" = "$vb_eol" ] && return 0
    case "$rel" in
        *.json)
            if jq -n . >/dev/null 2>&1; then
                va="$(jq -S . "$a" 2>/dev/null)" && vb="$(jq -S . "$b" 2>/dev/null)" && [ "$va" = "$vb" ] && return 0
            elif [ "$JQ_NOTED" = 0 ]; then
                JQ_NOTED=1
                echo "  note: jq not available — $rel and other JSON files are compared by the trailing-newline rule only, so a JSON-formatting-only difference reads as a local edit" >&2
            fi ;;
    esac
    return 1
}

TOMLLIB_OK=""
converged_equiv() {
    local rel="$1" a="$2" b="$3" mode
    case "$rel" in
        .gitignore) mode=gitignore ;;
        .gitleaks.toml)
            if [ -z "$TOMLLIB_OK" ]; then
                if "$PYTHON" -c 'import tomllib' </dev/null >/dev/null 2>&1; then
                    TOMLLIB_OK=1
                else
                    TOMLLIB_OK=0
                    echo "  note: python tomllib (3.11+) not available — a .gitleaks.toml that differs from the template only in comments/order reads as a local edit" >&2
                fi
            fi
            [ "$TOMLLIB_OK" = 1 ] || return 1
            mode=toml ;;
        *) return 1 ;;
    esac
    [ -f "$a" ] && [ -f "$b" ] || return 1
    "$PYTHON" - "$mode" "$a" "$b" 2>/dev/null <<'PY'
import collections, json, sys

mode, a, b = sys.argv[1:4]


def gitignore_lines(path):
    with open(path, "rb") as f:
        text = f.read().decode("utf-8")
    out = []
    for raw in text.split("\n"):
        line = raw.rstrip(" ")
        if "\r" in line or line.endswith("\t") or line.endswith("\\"):
            raise ValueError("whitespace/escape handling not provable")
        if not line or line.startswith("#"):
            continue
        if line.startswith("!"):
            raise ValueError("negation: order is semantic")
        out.append(line)
    return collections.Counter(out)


def canon(v):
    if isinstance(v, dict):
        return {k: canon(x) for k, x in v.items()}
    if isinstance(v, list):
        return sorted(json.dumps(canon(x), sort_keys=True, default=repr) for x in v)
    return v


def toml_struct(path):
    import tomllib
    with open(path, "rb") as f:
        return json.dumps(canon(tomllib.load(f)), sort_keys=True, default=repr)


try:
    load = gitignore_lines if mode == "gitignore" else toml_struct
    same = load(a) == load(b)
except Exception:
    same = False
sys.exit(0 if same else 1)
PY
}

SNAPSHOT_FILE=""
KEPT_FILE=""
GH_SYNC_CP_TMP=""
trap '[ -n "${SNAPSHOT_FILE:-}" ] && rm -f "$SNAPSHOT_FILE"; [ -n "${KEPT_FILE:-}" ] && rm -f "$KEPT_FILE"; [ -n "${GH_SYNC_CP_TMP:-}" ] && rm -f "$GH_SYNC_CP_TMP"; true' EXIT

SNAPSHOT_FAILURES=0
record_snapshot() {
    local rel="$1" dst="$2" s
    [ -n "$SNAPSHOT_FILE" ] || return 0
    s="$(sha_of "$dst")"
    [ "$s" = "MISSING" ] && return 0
    case "$s" in
        *[!0-9a-f]*|"") s="" ;;
    esac
    if [ -z "$s" ] || [ "${#s}" -ne 64 ]; then
        SNAPSHOT_FAILURES=$((SNAPSHOT_FAILURES+1))
        echo "  WARN: could not record the content snapshot for $rel (invalid digest)" >&2
        return 0
    fi
    if ! printf '%s\t%s\n' "$rel" "$s" >> "$SNAPSHOT_FILE"; then
        SNAPSHOT_FAILURES=$((SNAPSHOT_FAILURES+1))
        echo "  WARN: could not record the content snapshot for $rel" >&2
    fi
}

record_kept() {
    local rel="$1" sha="$2"
    [ -n "$KEPT_FILE" ] || return 0
    if ! printf '%s\t%s\n' "$rel" "$sha" >> "$KEPT_FILE"; then
        SNAPSHOT_FAILURES=$((SNAPSHOT_FAILURES+1))
        echo "  WARN: could not record the keep-mine decision for $rel" >&2
    fi
}

PLUGINS_SETUP_REL=".obsidian/PLUGINS-SETUP.md"
PLUGINS_SETUP_PRIOR_SHA="$(sha_of "$VAULT_DIR/$PLUGINS_SETUP_REL")"

GH_SYNC_REL=".obsidian/plugins/github-sync"
GH_SYNC_SRC="$TEMPLATE_DIR/optional/plugins/github-sync"
CP_REL=".obsidian/community-plugins.json"
gh_sync_present() { [ -f "$VAULT_DIR/$GH_SYNC_REL/manifest.json" ]; }
gh_sync_enabled() {
    "$PYTHON" - "$VAULT_DIR/$CP_REL" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except (ValueError, OSError):
    sys.exit(1)
sys.exit(0 if isinstance(data, list) and "github-sync" in data else 1)
PY
}
INSTALL_GITHUB_SYNC=0
if [ "$WITH_GITHUB_SYNC" = 1 ] || { gh_sync_present && gh_sync_enabled; }; then
    INSTALL_GITHUB_SYNC=1
fi

CP_MERGE_SRC="$TEMPLATE_DIR/$CP_REL"
if [ "$INSTALL_GITHUB_SYNC" = 1 ] && [ -d "$GH_SYNC_SRC" ]; then
    gh_sync_cp_ok=0
    GH_SYNC_CP_TMP="$(mktemp "${TMPDIR:-/tmp}/luna-upgrade-gh-sync-cp.XXXXXX" 2>/dev/null)" || GH_SYNC_CP_TMP=""
    if [ -n "$GH_SYNC_CP_TMP" ] && [ -f "$GH_SYNC_CP_TMP" ]; then
        "$PYTHON" - "$CP_MERGE_SRC" "$GH_SYNC_CP_TMP" <<'PY' && gh_sync_cp_ok=1
import json, os, sys
tmpl_p, out_p = sys.argv[1], sys.argv[2]
tmpl = json.load(open(tmpl_p, encoding="utf-8")) if os.path.exists(tmpl_p) else []
if not isinstance(tmpl, list):
    sys.exit(1)
if "github-sync" not in tmpl:
    tmpl = tmpl + ["github-sync"]
with open(out_p, "w", encoding="utf-8") as fh:
    json.dump(tmpl, fh)
if not isinstance(json.load(open(out_p, encoding="utf-8")), list):
    sys.exit(1)
PY
    fi
    if [ "$gh_sync_cp_ok" = 1 ]; then
        CP_MERGE_SRC="$GH_SYNC_CP_TMP"
    else
        echo "upgrade: WARNING — could not prepare the github-sync plugin enablement for community-plugins.json; merging from the template's own plugin list, so github-sync will not be enabled by this run." >&2
    fi
fi

n_write=0 n_remove=0 n_skip_identical=0 n_skip_exists=0 n_jsonmerge=0 n_report=0 n_threeway=0 n_local_edit=0
WRITE_FAILURES=0
declare -a PLAN
declare -a PLAN_PATHS
plan_row() {
    local row
    printf -v row '%-13s%s%s' "$1" "$2" "${3:-}"
    PLAN+=("$row")
    PLAN_PATHS+=("$1"$'\t'"$2")
}

CLAUDE_MERGE_RESULT=""

plugins_merge() {
    local vault_f="$1" tmpl_f="$2" execute="$3"
    EXECUTE="$execute" "$PYTHON" - "$vault_f" "$tmpl_f" <<'PY'
import json, os, sys
vault_p, tmpl_p = sys.argv[1], sys.argv[2]
execute = os.environ.get("EXECUTE") == "1"
# Safety: a present-but-unreadable or non-array vault file is left UNTOUCHED
# (never coerced to [] and overwritten — that would destroy the user's plugin
# list). Only a clean JSON array is merged into; a missing file starts as [].
if os.path.exists(vault_p):
    try:
        vault = json.load(open(vault_p, encoding="utf-8"))
    except (ValueError, OSError) as e:
        sys.stderr.write("  WARN: %s is unreadable (%s); leaving untouched\n" % (vault_p, e))
        sys.exit(0)
    if not isinstance(vault, list):
        sys.stderr.write("  WARN: %s is not a JSON array; leaving untouched\n" % vault_p)
        sys.exit(0)
else:
    vault = []
tmpl = json.load(open(tmpl_p, encoding="utf-8"))
# The same guard for the merge SOURCE: iterating a non-array
# template ({"calendar":true}) walks its KEYS and would write ["calendar"] into
# the vault. Warn and leave the vault's file untouched.
if not isinstance(tmpl, list):
    sys.stderr.write("  WARN: template plugin list %s is not a JSON array; leaving the vault's list untouched\n" % tmpl_p)
    sys.exit(0)
seen = set(vault)
added = [x for x in tmpl if x not in seen]
for a in added:
    print(a)
if execute and added:
    merged = list(vault) + added
    with open(vault_p, "w", encoding="utf-8") as fh:
        json.dump(merged, fh, indent=2)
        fh.write("\n")
PY
}

claude_threeway() {
    local template="" original=""
    CLAUDE_ROUTING_ADDED=0
    [ -f "$TEMPLATE_DIR/_CLAUDE.md" ] || return 0
    if template="$(mktemp -t luna-manual.XXXXXX)" && cp -p "$TEMPLATE_DIR/_CLAUDE.md" "$template" \
        && { [ ! -f "$VAULT_DIR/_CLAUDE.md" ] || { original="$(mktemp -t luna-manual.XXXXXX)" && cp "$VAULT_DIR/_CLAUDE.md" "$original"; }; }; then
        merge_manual "$1" "$template" "$original"
    else
        CLAUDE_MERGE_RESULT="error"
        echo "  ERROR: could not read the manuals for comparison" >&2
    fi
    rm -f "$template" "$original"
}

merge_manual() {
    local execute="$1" theirs="$2" original="$3"
    local ours="$VAULT_DIR/_CLAUDE.md"
    local base="$VAULT_DIR/.vault-template.base/_CLAUDE.md"
    advance_base() {
        if [ -d "$base" ] || ! write_file "$theirs" "$base"; then
            SNAPSHOT_FAILURES=$((SNAPSHOT_FAILURES+1))
            CLAUDE_MERGE_RESULT="error"
            echo "  ERROR: could not save the template at $base" >&2
        fi
    }
    if [ ! -f "$original" ]; then
        CLAUDE_MERGE_RESULT="copied"
        if [ "$execute" = 1 ]; then
            if [ -e "$ours" ] || ! write_file "$theirs" "$ours"; then
                WRITE_FAILURES=$((WRITE_FAILURES+1))
                return 0
            fi
            advance_base
        fi
        return 0
    fi
    local base_use="$base"
    [ -f "$base" ] || base_use="$theirs"
    local merged mf_err rc resolved="" report="" ours_in="$original" migrated=""
    if [ ! -f "$base" ] && ! grep -q '^## Retrieval Routing' "$original" \
        && grep -q '^## Retrieval Routing' "$theirs"; then
        if ! migrated="$(mktemp -t luna-upgrade.XXXXXX)" || ! migrate_routing_section "$original" "$theirs" "$migrated"; then
            CLAUDE_MERGE_RESULT="error"
            echo "  ERROR: could not prepare the Retrieval Routing section" >&2
            rm -f "$migrated"
            return 0
        fi
        ours_in="$migrated"
        CLAUDE_ROUTING_ADDED=1
    fi
    if ! git --version >/dev/null 2>&1; then
        CLAUDE_MERGE_RESULT="error"
        echo "  ERROR: git is missing or not runnable — cannot 3-way merge _CLAUDE.md" >&2
        rm -f "$migrated"
        return 0
    fi
    if ! merged="$(mktemp -t luna-upgrade.XXXXXX)" || ! mf_err="$(mktemp -t luna-upgrade.XXXXXX)"; then
        CLAUDE_MERGE_RESULT="error"
        echo "  ERROR: could not create a temp file — cannot 3-way merge _CLAUDE.md" >&2
        rm -f "$migrated" "${merged:-}"
        return 0
    fi
    git merge-file -p -L "$ours" -L "$base" -L "$TEMPLATE_DIR/_CLAUDE.md" \
        "$ours_in" "$base_use" "$theirs" > "$merged" 2>"$mf_err"; rc=$?
    if ! cmp -s "$original" "$ours"; then
        CLAUDE_MERGE_RESULT="error"
        echo "  ERROR: _CLAUDE.md changed during the upgrade. Your latest edit is kept." >&2
    elif [ "$rc" -eq 0 ]; then
        CLAUDE_MERGE_RESULT="clean"
        [ -f "$base" ] || cmp -s "$original" "$theirs" || CLAUDE_MERGE_RESULT="nobase"
        if [ "$execute" = 1 ]; then
            if cmp -s "$merged" "$original" || write_file "$merged" "$ours" "$original"; then
                advance_base
            else
                CLAUDE_MERGE_RESULT="error"
                WRITE_FAILURES=$((WRITE_FAILURES+1))
            fi
        fi
    elif [ "$rc" -ge 1 ] && [ "$rc" -le 127 ] && resolved="$(mktemp -t luna-upgrade.XXXXXX)" && report="$(mktemp -t luna-upgrade.XXXXXX)" \
        && resolve_vault_deletions "$original" "$base_use" "$theirs" "$resolved" "$report"; then
        CLAUDE_MERGE_RESULT="clean"
        echo "  _CLAUDE.md: $(sed 's/$/ /' "$report" | tr -d '\n')"
        if [ "$execute" = 1 ]; then
            if write_file "$resolved" "$ours" "$original"; then
                advance_base
            else
                WRITE_FAILURES=$((WRITE_FAILURES+1))
            fi
        fi
    elif [ "$rc" -ge 1 ] && [ "$rc" -le 127 ]; then
        CLAUDE_MERGE_RESULT="conflict"
        if [ "$execute" = 1 ] && ! cp "$merged" "$VAULT_DIR/_CLAUDE.md.template-merge"; then
            CLAUDE_MERGE_RESULT="error"
            echo "  ERROR: could not write the _CLAUDE.md merge sidecar to $VAULT_DIR/_CLAUDE.md.template-merge" >&2
        fi
    else
        CLAUDE_MERGE_RESULT="error"
        echo "  ERROR: git merge-file failed for _CLAUDE.md (rc=$rc)" >&2
        if [ -s "$mf_err" ]; then
            sed 's/^/    /' "$mf_err" >&2
        else
            echo "    (git produced no diagnostic output)" >&2
        fi
    fi
    rm -f "$merged" "$mf_err" "${resolved:-}" "${report:-}" "${migrated:-}"
}

migrate_routing_section() {
    "$PYTHON" - "$1" "$2" "$3" <<'PY'
from pathlib import Path
import re, sys
ours, theirs, out = map(Path, sys.argv[1:])
text = ours.read_bytes()
template = theirs.read_bytes()
section = re.search(rb"(?ms)^## Retrieval Routing.*?(?=^#{1,2}[ \t]|^---[ \t]*\r?$|\Z)", template)
section = section.group().rstrip(b"\r\n") + b"\n\n"
identity = re.search(rb"(?m)^## Vault Identity", text)
if identity:
    pos = identity.start()
    out.write_bytes(text[:pos] + section + b"---\n\n" + text[pos:])
else:
    out.write_bytes(text + b"\n---\n\n" + section)
PY
}

resolve_vault_deletions() {
    local ours="$1" base="$2" theirs="$3" out="$4" report="$5"
    [ -n "$PYTHON" ] || return 1
    local diff3; diff3="$(mktemp -t luna-upgrade.XXXXXX)"
    git merge-file -p --diff3 --marker-size 31 "$ours" "$base" "$theirs" > "$diff3" 2>/dev/null
    local rc=$?
    if [ "$rc" -lt 1 ] || [ "$rc" -gt 127 ]; then rm -f "$diff3"; return 1; fi
    "$PYTHON" - "$diff3" "$out" "$report" <<'PY'
import sys
src, out, report = sys.argv[1:4]
M = 31
OPEN, BASE, SEP, CLOSE = ("<" * M, "|" * M, "=" * M, ">" * M)
def is_marker(line, m):
    # the exact marker run, then a space or end of line: a longer run never matches
    t = line.rstrip("\r\n")
    return t == m or t.startswith(m + " ")
lines = open(src, encoding="utf-8", newline="").read().splitlines(keepends=True)
res, dropped, i = [], [], 0
while i < len(lines):
    if not is_marker(lines[i], OPEN):
        res.append(lines[i]); i += 1; continue
    ours, base, theirs = [], [], []
    cur, stage = ours, 0  # 0 ours, 1 base, 2 theirs, 3 closed
    i += 1
    while i < len(lines):
        l = lines[i]
        i += 1
        if stage == 0 and is_marker(l, BASE): cur, stage = base, 1
        elif stage == 1 and is_marker(l, SEP): cur, stage = theirs, 2
        elif stage == 2 and is_marker(l, CLOSE): stage = 3; break
        elif is_marker(l, OPEN) or is_marker(l, BASE) or is_marker(l, SEP) or is_marker(l, CLOSE):
            sys.exit(1)  # out-of-order marker: malformed hunk
        else: cur.append(l)
    if stage != 3 or ours or not base:
        sys.exit(1)
    changed = [t for t in theirs if t not in base]
    dropped.append((base, changed))
open(out, "w", encoding="utf-8", newline="").write("".join(res))
with open(report, "w", encoding="utf-8") as fh:
    for base, changed in dropped:
        head = base[0].strip() if base else ""
        if changed:
            fh.write("section deleted by the vault kept deleted; template change dropped: %s\n" % " | ".join(c.strip() for c in changed if c.strip()))
        else:
            fh.write("section deleted by the vault kept deleted (template unchanged): %s\n" % head)
PY
    local prc=$?
    rm -f "$diff3"
    return "$prc"
}

FRESH_PLUGINS=""
skipexists_decision() {
    local rel="$1" dst="$2" dir f
    SKIP_DECISION=seed
    if [ -f "$dst" ]; then SKIP_DECISION=keep; return 0; fi
    case "$rel" in
        .obsidian/plugins/*/main.js|.obsidian/plugins/*/manifest.json|.obsidian/plugins/*/styles.css) ;;
        *) return 0 ;;
    esac
    dir="${dst%/*}"
    case "$FRESH_PLUGINS" in *"|$dir|"*) return 0 ;; esac
    for f in main.js manifest.json styles.css; do
        if [ -f "$dir/$f" ]; then SKIP_DECISION=partial; return 0; fi
    done
    FRESH_PLUGINS="$FRESH_PLUGINS|$dir|"
}

process() {
    local execute="$1" rel class src dst conv src_sha prior_kept
    while IFS= read -r src; do
        rel="${src#"$TEMPLATE_DIR"/}"
        class="$(classify "$rel")"
        dst="$VAULT_DIR/$rel"
        case "$class" in
            skip) ;;
            overwrite)
                if ! content_equiv "$src" "$dst" "$rel"; then
                    conv=""
                    converged_equiv "$rel" "$src" "$dst" && conv=" (converged: same rules, only comments/order differ — template copy taken)"
                    src_sha="sha256:$(sha_of "$src")"
                    prior_kept="$(kept_sha "$rel")" || prior_kept=""
                    if [ -n "$conv" ]; then
                        plan_row WRITE "$rel" "$conv"; n_write=$((n_write+1))
                        [ "$execute" = 1 ] && { write_file "$src" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
                    elif is_take_requested "$rel"; then
                        plan_row WRITE "$rel" " (--take: template copy)"; n_write=$((n_write+1))
                        [ "$execute" = 1 ] && { write_file "$src" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
                    elif [ -e "$dst" ] && [ -n "$prior_kept" ] && [ "$prior_kept" = "$src_sha" ]; then
                        plan_row KEEP-MINE "$rel" " (kept — not overwritten)"
                        [ "$execute" = 1 ] && record_kept "$rel" "$src_sha"
                    elif [ -e "$dst" ] && is_keep_requested "$rel"; then
                        plan_row KEEP-MINE "$rel" " (kept — not overwritten; decision recorded)"
                        [ "$execute" = 1 ] && record_kept "$rel" "$src_sha"
                    elif own_root_claude "$rel" "$dst"; then
                        plan_row LOCAL-EDIT "$rel" " (your own root CLAUDE.md — NOT overwritten; move its rules to _CLAUDE.md and re-run with --take CLAUDE.md, or keep yours with --keep CLAUDE.md)"
                        n_local_edit=$((n_local_edit+1))
                    elif [ "$TAKE_ALL" = 0 ] && { has_local_edit "$rel" "$dst" "$((1 - execute))" || { [ -n "$prior_kept" ] && [ -e "$dst" ]; }; }; then
                        if [ -n "$prior_kept" ] && [ "$execute" = 0 ]; then
                            echo "  kept previously against $prior_kept, but the template now ships $src_sha — re-run with --keep $rel to renew the keep, or --take $rel for the template's update"
                        fi
                        plan_row LOCAL-EDIT "$rel" " (vault has local edits since last upgrade — NOT overwritten)"
                        n_local_edit=$((n_local_edit+1))
                    else
                        conv=""
                        if [ "$TAKE_ALL" = 1 ] && { has_local_edit "$rel" "$dst" 0 || { [ -n "$prior_kept" ] && [ -e "$dst" ]; }; }; then
                            conv=" (--take-all: template copy, overwrites local edit)"
                        fi
                        plan_row WRITE "$rel" "$conv"; n_write=$((n_write+1))
                        [ "$execute" = 1 ] && { write_file "$src" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
                    fi
                else
                    n_skip_identical=$((n_skip_identical+1))
                fi
                if [ "$execute" = 1 ]; then record_snapshot "$rel" "$dst"; fi ;;
            skipexists)
                skipexists_decision "$rel" "$dst"
                case "$SKIP_DECISION" in
                    keep) n_skip_exists=$((n_skip_exists+1)) ;;
                    partial)
                        plan_row REPORT "$rel" " (partial plugin install — other release files are present; not seeded so versions are not mixed)"; n_report=$((n_report+1)) ;;
                    *)
                        plan_row WRITE-NEW "$rel"; n_write=$((n_write+1))
                        [ "$execute" = 1 ] && { write_file "$src" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); } ;;
                esac ;;
            report)
                if [ ! -f "$dst" ]; then
                    plan_row WRITE-NEW "$rel"; n_write=$((n_write+1))
                    [ "$execute" = 1 ] && { write_file "$src" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
                elif ! content_equiv "$src" "$dst" "$rel"; then
                    plan_row REPORT "$rel" " (template changed; review — not overwritten)"; n_report=$((n_report+1))
                fi ;;
            jsonmerge|threeway) : ;;
        esac
    done < <(find "$TEMPLATE_DIR" -type f 2>/dev/null)

    local cp_rel="$CP_REL"
    if [ -f "$CP_MERGE_SRC" ]; then
        local added; added="$(plugins_merge "$VAULT_DIR/$cp_rel" "$CP_MERGE_SRC" "0")"
        if [ -n "$added" ]; then
            plan_row MERGE-JSON "$cp_rel" " (+$(echo "$added" | tr '\n' ',' | sed 's/,$//'))"; n_jsonmerge=$((n_jsonmerge+1))
            [ "$execute" = 1 ] && plugins_merge "$VAULT_DIR/$cp_rel" "$CP_MERGE_SRC" "1" >/dev/null
        fi
    fi

    if [ "$INSTALL_GITHUB_SYNC" = 1 ] && [ -d "$GH_SYNC_SRC" ]; then
        local gsrc gsub gsrel gsclass gsdst
        while IFS= read -r gsrc; do
            gsub="${gsrc#"$GH_SYNC_SRC"/}"
            gsrel="$GH_SYNC_REL/$gsub"
            gsclass="$(classify "$gsrel")"
            gsdst="$VAULT_DIR/$gsrel"
            case "$gsclass" in
                skipexists)
                    skipexists_decision "$gsrel" "$gsdst"
                    case "$SKIP_DECISION" in
                        keep) n_skip_exists=$((n_skip_exists+1)) ;;
                        partial)
                            plan_row REPORT "$gsrel" " (partial plugin install — other release files are present; not seeded so versions are not mixed)"; n_report=$((n_report+1)) ;;
                        *)
                            plan_row WRITE-NEW "$gsrel"; n_write=$((n_write+1))
                            [ "$execute" = 1 ] && { write_file "$gsrc" "$gsdst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); } ;;
                    esac ;;
                *)
                    case "$gsub" in
                        LICENSE)
                            if [ -f "$gsdst" ]; then
                                n_skip_exists=$((n_skip_exists+1))
                            else
                                plan_row WRITE-NEW "$gsrel"; n_write=$((n_write+1))
                                [ "$execute" = 1 ] && { write_file "$gsrc" "$gsdst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
                            fi ;;
                        *) : ;;
                    esac ;;
            esac
        done < <(find "$GH_SYNC_SRC" -type f 2>/dev/null)
    fi

    local retired_row retired_dry=-n
    [ "$execute" = 1 ] && retired_dry=""
    for rel in "${RETIRED_PS1_FILES[@]}"; do
        dst="$VAULT_DIR/$rel"
        [ -e "$dst" ] || [ -L "$dst" ] || continue
        retired_row=REPORT
        retired_ps1_shipped "$rel" && git -C "$VAULT_DIR" rm -q ${retired_dry:+"$retired_dry"} -- "$rel" >/dev/null 2>&1 && retired_row=REMOVE
        if [ "$retired_row" = REMOVE ]; then
            plan_row REMOVE "$rel" " (retired Windows script)"; n_remove=$((n_remove+1))
        else
            plan_row REPORT "$rel" " (retired Windows script, edited or not tracked by git — kept; delete it yourself if you do not use it)"; n_report=$((n_report+1))
            [ "$execute" = 1 ] && echo "  kept: retired Windows script $rel" >&2
        fi
    done

    claude_threeway "$execute"
    case "$CLAUDE_MERGE_RESULT" in
        copied)   plan_row WRITE-NEW _CLAUDE.md; n_threeway=$((n_threeway+1)) ;;
        clean)    plan_row MERGE-3WAY _CLAUDE.md " (clean — merged)"; n_threeway=$((n_threeway+1)) ;;
        nobase)
            if [ "$CLAUDE_ROUTING_ADDED" = 1 ]; then
                plan_row MERGE-3WAY _CLAUDE.md " (only the Retrieval Routing section will be added. Without a merge base, other template changes will not be merged. We will save the template for the next upgrade.)"
            else
                plan_row MERGE-3WAY _CLAUDE.md " (no merge base, your text is kept. We will save the template for the next upgrade.)"
            fi
            n_threeway=$((n_threeway+1)) ;;
        conflict) plan_row MERGE-3WAY _CLAUDE.md " (CONFLICT — original kept, see _CLAUDE.md.template-merge)"; n_threeway=$((n_threeway+1)) ;;
        error)    plan_row MERGE-3WAY _CLAUDE.md " (ERROR — git merge-file failed, original kept)"; n_threeway=$((n_threeway+1)) ;;
    esac
}

RETIRED_PS1_FILES=(
    "scripts/setup.ps1"
    "scripts/upgrade.ps1"
    "scripts/test-upgrade.ps1"
    "scripts/test-vault-git.ps1"
    "scripts/test-vault-sweeper.ps1"
    "scripts/vault-autosync.ps1"
    "scripts/Test-SalusOverlay.ps1"
    "scripts/lib/Salus-Overlay.ps1"
)

RETIRED_PS1_BLOBS="
26d03d257c543a701aa1703a5c4d70e2c1f88d69 9bcfea52b4d522dbd234a0f98e5e5b95e11bf3af d80babba114480ccb1c856fa6d16b909b6268ad2 f0168674dc7312bc371255c99d17f9c8d0729e7a
3dbad8296f74e155bb9f3fbec8b6ac1a24c0b383 5290f4b5d5f4c8b1fbe7db4f6db77589f50adc9b 52b0ad31bc6175d9c2a343736f7cb68587dbfb65 66fd5189b665135e90ea99fed2ae421a994d3071
75f6ee06e1cf62d4485a0cf226395baa32426830 76dfad9cae94e68d047405b28ac09a49e856ad5e 7a7fac30b3aab12022b33c9437387e643cd309e6 b176ac0ac15de5fc841356540dda87e4cf5f3dba
b19658828f418c04f8656b5a0729b3bc9f21310c f1d062dee87208e36071cae8d377492ac2a379c1 fd969b085ad4cd5fa3b4f20677527feca05507da
33baa48b6be05f0ede413b72c821aa5da2a70aaf 52a76f9628c7146bb6125462d06d7ccf23a56006 5ffd22d72f1e7116d6f68412fe4edb20b8dfffa4 e212c36da04e5d54708ac251648277c376ac6170
19000513131acf6c050f01e35bde49518927a97a 641321c3fff2d65d6fbf8994034d1216092d6c3a 9c63f06c06342871ab9f3370c2e188ffa5b28e89 afecb711349ef177e7934a3502ac8c3a9f6603d3
f0696869384f15321191fa8d1db894b3c85767c0 fb740cb467f012968c494fcc28f96f2c669fc21d
612f1a773cb4b4ebe33bbec1703da0d25af6a376 6f114bb05bb661f9351a1e2f7d49a437add6175e 769833b25d4a1737758f14d0bd1effd1d103290f 7a779e0b81587d5c470dd83af27a733d8d87acbf
92606fdd3fff3e0bf049801456d990294ad40761 c5eba1ab7240318635af74381b82d2f0d253d6ad
4f263c289431b9153afd1e406e8ad34e00e85dc8 98b31b2a3d28f31b00eeca1828862ba12b3d8e43
0fbb7fefd5a55a9305948de587144e37d782ba47 6e69cb5f1e1c40635ab2bd55f323453580fdb801 bb301e3c42d9bace0bf3cec2292ae64fefe2fd9d ef48e074fddfb4fa781a01f0b98cca1d301d5544
67d95e2bbdcf4c2334b1df0bdbe87e9e19346d2c 86814162834f32a1e368d14dc9ea90a609cb8d4c 8866f09dbabe94c3ea1862bf71981492ffc7f677 89e7bcab310c0db555cd7c6b4b8e32c49f65f13b
d1db8a3be03d46f94963d69562333305a896d8c4 debf0c487950fbaa5d575ee463ae3dad42ad6a24
"

retired_ps1_shipped() {
    local rel="$1" p blob
    for p in scripts scripts/lib "$rel"; do [ ! -L "$VAULT_DIR/$p" ] || return 1; done
    blob="$(git -C "$VAULT_DIR" rev-parse -q --verify ":./$rel" 2>/dev/null)" && [ -n "$blob" ] || return 1
    [ "$(git -C "$VAULT_DIR" hash-object -- "$rel" 2>/dev/null)" = "$blob" ] || return 1
    grep -qwF -- "$blob" <<< "$RETIRED_PS1_BLOBS"
}

process 0

if [ "${#PLAN[@]}" -eq 0 ]; then
    echo "No template-owned files differ — vault content is current. Writing version stamp."
else
    echo "Plan ($((n_write)) write, $n_remove remove, $n_jsonmerge json-merge, $n_threeway _CLAUDE.md, $n_report report, $n_skip_identical identical, $n_skip_exists user-kept, $n_local_edit local-edit-withheld):"
    printf '  %s\n' "${PLAN[@]}"
    [ "$PLAN_PATHS_OUT" = 1 ] && printf 'PLAN-PATH\t%s\n' "${PLAN_PATHS[@]}"
fi
echo ""

if [ "$DRY_RUN" = 1 ]; then
    [ -f "$VAULT_DIR/.salus-profile" ] && echo "  (salus profile: would refresh medic skill + egress floor — operator content untouched)"
    echo "--dry-run: no changes made."
    exit 0
fi

if [ "$ASSUME_YES" != 1 ]; then
    printf 'Proceed and upgrade this vault to v%s? [y/N] ' "$TEMPLATE_VERSION"
    read -r _ans || _ans=""
    case "$_ans" in [yY]|[yY][eE][sS]) ;; *) echo "aborted — no changes made."; exit 0 ;; esac
fi

SNAPSHOT_FILE="$(mktemp -t luna-upgrade-snapshot.XXXXXX 2>/dev/null)"
if [ -z "$SNAPSHOT_FILE" ] || [ ! -e "$SNAPSHOT_FILE" ]; then
    echo "upgrade: could not create a temp file for the content snapshot — aborting before any change." >&2
    echo "  Proceeding would rewrite $STAMP without its content snapshot, dropping the" >&2
    echo "  local-edit baseline the vault already has. No files were modified; free up" >&2
    echo "  temp space (or set TMPDIR to a writable directory) and re-run." >&2
    exit 2
fi
KEPT_FILE="$(mktemp -t luna-upgrade-kept.XXXXXX 2>/dev/null)"
if [ -z "$KEPT_FILE" ] || [ ! -e "$KEPT_FILE" ]; then
    echo "upgrade: could not create a temp file for the keep-mine decisions — aborting before any change." >&2
    echo "  Proceeding would rewrite $STAMP without its kept-file map, dropping any prior" >&2
    echo "  keep-mine decisions. No files were modified; free up temp space (or set" >&2
    echo "  TMPDIR to a writable directory) and re-run." >&2
    exit 2
fi
PLAN=()
PLAN_PATHS=()
n_write=0 n_remove=0 n_skip_identical=0 n_skip_exists=0 n_jsonmerge=0 n_report=0 n_threeway=0 n_local_edit=0
WRITE_FAILURES=0
CLAUDE_MERGE_RESULT=""
process 1

if [ -f "$VAULT_DIR/.salus-profile" ] && [ -f "$TEMPLATE_DIR/scripts/lib/salus-overlay.sh" ]; then
    mkdir -p "$VAULT_DIR/_profiles"
    cp -R "$TEMPLATE_DIR/_profiles/salus" "$VAULT_DIR/_profiles/"
    # shellcheck source=lib/salus-overlay.sh
    # shellcheck disable=SC1091
    . "$TEMPLATE_DIR/scripts/lib/salus-overlay.sh"
    if apply_salus_overlay "$VAULT_DIR" >/dev/null; then
        echo "  salus profile: refreshed medic skill + egress floor (operator content untouched)."
    fi
fi

if [ -e "$VAULT_DIR/.git" ] && [ -f "$VAULT_DIR/scripts/hooks/install-nostash-hooks.sh" ]; then
    echo "Refreshing git hooks (secret scan runs from the pre-commit wrapper)..."
    if ! bash "$VAULT_DIR/scripts/hooks/install-nostash-hooks.sh"; then
        WRITE_FAILURES=$((WRITE_FAILURES+1))
        echo "upgrade: the hook installer failed — this vault's secret scan may be off until it succeeds." >&2
        echo "  Fix the error above, then re-run the upgrade or run bash scripts/hooks/install-nostash-hooks.sh." >&2
    fi
fi

if [ "$(sha_of "$TEMPLATE_DIR/$PLUGINS_SETUP_REL")" != "$PLUGINS_SETUP_PRIOR_SHA" ] && [ -f "$VAULT_DIR/$PLUGINS_SETUP_REL" ]; then
    echo ""
    echo "================= PLUGINS-SETUP.md changed — manual-install table ================="
    cat "$VAULT_DIR/$PLUGINS_SETUP_REL"
    echo "==================================================================================="
fi

if [ "$CLAUDE_MERGE_RESULT" = "nobase" ]; then
    echo ""
    if [ "$CLAUDE_ROUTING_ADDED" = 1 ]; then
        echo "NOTE: only the Retrieval Routing section was added to _CLAUDE.md. Without a merge base, other template changes were not merged."
    else
        echo "NOTE: the template changes could not be merged into your _CLAUDE.md: this vault has no merge base."
    fi
    echo "  Your text is kept. Saved $TEMPLATE_DIR/_CLAUDE.md as the base for the next upgrade."
fi

if [ "$CLAUDE_MERGE_RESULT" = "conflict" ]; then
    echo "" >&2
    echo "!! _CLAUDE.md had a MERGE CONFLICT with the new template. Your _CLAUDE.md was" >&2
    echo "!! left UNTOUCHED. The conflicted 3-way merge is in: _CLAUDE.md.template-merge" >&2
    echo "!! Resolve it by hand, then delete the .template-merge sidecar, and re-run." >&2
fi

if [ "$WRITE_FAILURES" -gt 0 ] || [ "$SNAPSHOT_FAILURES" -gt 0 ] || [ "$CLAUDE_MERGE_RESULT" = "conflict" ] || [ "$CLAUDE_MERGE_RESULT" = "error" ]; then
    echo "" >&2
    echo "upgrade: NOT writing the version stamp — the vault is partially upgraded" >&2
    echo "  (write failures: $WRITE_FAILURES; local edits withheld: $n_local_edit;" >&2
    echo "  snapshot failures: $SNAPSHOT_FAILURES;" >&2
    echo "  _CLAUDE.md: ${CLAUDE_MERGE_RESULT:-ok}). Resolve the issues above and re-run;" >&2
    echo "  template-owned writes are idempotent." >&2
    exit 1
fi

if [ "$n_local_edit" -gt 0 ]; then
    echo "" >&2
    echo "upgrade: every other template-owned file was updated; the local edits listed above" >&2
    echo "  were withheld. Re-run with --take <rel> (repeatable; --take-template for all) to" >&2
    echo "  take the template copy, or with --keep <rel> (repeatable) to explicitly keep yours" >&2
    echo "  (a backup path is named above when one was given); that run writes the stamp." >&2
    echo "upgrade: NEEDS-RECONCILE — $n_local_edit local edit(s) withheld, version stamp NOT written"
    exit 3
fi

if ! "$PYTHON" - "$STAMP" "$TEMPLATE_VERSION" "$SNAPSHOT_FILE" "$KEPT_FILE" <<'PY'
import json, sys, datetime
stamp_p, ver, snap_p, kept_p = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
stamp = {"template": "luna-second-brain", "version": ver, "upgraded_at": now}
# files: the per-file content baseline for the next run. Sorted
# so the stamp is byte-stable across runs that changed nothing — a vault that
# autosyncs the stamp should not see a spurious diff every upgrade.
files = {}
if snap_p:
    # An unreadable scratch file must NOT degrade to "no snapshot": the stamp
    # below is rewritten wholesale, so writing it without the map would strip
    # the baseline the vault already has. Fail instead — the caller prints the
    # re-run message and the existing stamp (with its existing map) survives.
    try:
        with open(snap_p, encoding="utf-8") as fh:
            for line in fh:
                rel, tab, sha = line.rstrip("\n").partition("\t")
                if tab and rel and sha:
                    files[rel] = "sha256:" + sha
    except OSError as e:
        sys.stderr.write("upgrade: could not read the content snapshot (%s)\n" % e)
        sys.exit(3)
if files:
    stamp["files"] = dict(sorted(files.items()))
# kept: keep-mine decisions, rel -> the template sha they were
# kept against. Same fail-closed reasoning as files above — an unreadable
# scratch file must not silently drop prior keep-mine decisions.
kept = {}
if kept_p:
    try:
        with open(kept_p, encoding="utf-8") as fh:
            for line in fh:
                rel, tab, sha = line.rstrip("\n").partition("\t")
                if tab and rel and sha:
                    kept[rel] = sha
    except OSError as e:
        sys.stderr.write("upgrade: could not read the keep-mine decisions (%s)\n" % e)
        sys.exit(3)
if kept:
    stamp["kept"] = dict(sorted(kept.items()))
with open(stamp_p, "w", encoding="utf-8") as fh:
    json.dump(stamp, fh, indent=2)
    fh.write("\n")
PY
then
    echo "upgrade: ERROR — files updated but the version stamp could not be written to $STAMP." >&2
    echo "  The vault content IS upgraded; re-run to record the stamp." >&2
    exit 1
fi

echo ""
echo "Upgrade complete — vault is now v$TEMPLATE_VERSION."
