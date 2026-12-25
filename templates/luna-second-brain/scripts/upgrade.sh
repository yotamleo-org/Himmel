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
    local src="$1" dst="$2"
    mkdir -p "$(dirname "$dst")"
    local tmp="$dst.upgrade-tmp.$$"
    if cp "$src" "$tmp" 2>/dev/null && mv "$tmp" "$dst" 2>/dev/null; then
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
    local execute="$1"
    local ours="$VAULT_DIR/_CLAUDE.md"
    local theirs="$TEMPLATE_DIR/_CLAUDE.md"
    local base_dir="$VAULT_DIR/.vault-template.base"
    local base="$base_dir/_CLAUDE.md"
    [ -f "$theirs" ] || return 0
    advance_base() {
        mkdir -p "$base_dir" && cp "$theirs" "$base" \
            || echo "  WARN: base snapshot for _CLAUDE.md not updated (next run uses ours-wins fallback)" >&2
    }
    if [ ! -f "$ours" ]; then
        CLAUDE_MERGE_RESULT="copied"
        if [ "$execute" = 1 ]; then
            write_file "$theirs" "$ours" || { WRITE_FAILURES=$((WRITE_FAILURES+1)); return 0; }
            advance_base
        fi
        return 0
    fi
    local base_use="$base"
    [ -f "$base" ] || base_use="$theirs"
    local merged mf_err rc resolved="" report="" ours_in="$ours" migrated=""
    if [ ! -f "$base" ] && ! grep -q '^## Retrieval Routing' "$ours" \
        && grep -q '^## Retrieval Routing' "$theirs" && migrated="$(mktemp -t luna-upgrade.XXXXXX)" \
        && migrate_routing_section "$ours" "$theirs" "$migrated"; then
        ours_in="$migrated"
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
    git merge-file -p "$ours_in" "$base_use" "$theirs" > "$merged" 2>"$mf_err"; rc=$?
    if [ "$rc" -eq 0 ]; then
        CLAUDE_MERGE_RESULT="clean"
        if [ "$execute" = 1 ]; then
            if write_file "$merged" "$ours"; then
                advance_base
            else
                WRITE_FAILURES=$((WRITE_FAILURES+1))
            fi
        fi
    elif [ "$rc" -ge 1 ] && [ "$rc" -le 127 ] && resolved="$(mktemp -t luna-upgrade.XXXXXX)" && report="$(mktemp -t luna-upgrade.XXXXXX)" \
        && resolve_vault_deletions "$ours" "$base_use" "$theirs" "$resolved" "$report"; then
        CLAUDE_MERGE_RESULT="clean"
        echo "  _CLAUDE.md: $(sed 's/$/ /' "$report" | tr -d '\n')"
        if [ "$execute" = 1 ]; then
            if write_file "$resolved" "$ours"; then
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
    local ours="$1" theirs="$2" out="$3" sec
    sec="$(mktemp -t luna-upgrade.XXXXXX)" || return 1
    awk '/^## Retrieval Routing/ {on=1} on && /^---[ \t]*$/ {exit} on {print}' "$theirs" > "$sec"
    if [ ! -s "$sec" ]; then rm -f "$sec"; return 1; fi
    if grep -q '^## Vault Identity' "$ours"; then
        awk -v secf="$sec" '
            /^## Vault Identity/ && !done {
                while ((getline l < secf) > 0) buf = buf l "\n"
                sub(/\n+$/, "\n", buf); printf "%s\n---\n\n", buf; done=1
            }
            {print}' "$ours" > "$out"
    else
        { cat "$ours"; printf '\n---\n\n'; cat "$sec"; } > "$out"
    fi
    rm -f "$sec"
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

    for rel in "${RETIRED_PS1_FILES[@]}"; do
        dst="$VAULT_DIR/$rel"
        if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
            continue
        fi
        if retired_has_symlink_component "$rel" || [ -L "$dst" ] || [ ! -f "$dst" ]; then
            plan_row REPORT "$rel" " (retired Windows script is not a regular file — kept)"
            n_report=$((n_report+1))
        else
            retired_rc=0
            retired_matches_shipped "$rel" "$dst" || retired_rc=$?
            if [ "$retired_rc" -eq 0 ]; then
                plan_row REMOVE "$rel" " (retired Windows script)"
                n_remove=$((n_remove+1))
                [ "$execute" = 1 ] && { remove_retired_file "$rel" "$dst" || WRITE_FAILURES=$((WRITE_FAILURES+1)); }
            elif [ "$retired_rc" -eq 2 ]; then
                plan_row REPORT "$rel" " (retired Windows script is unreadable — kept)"
                n_report=$((n_report+1))
            else
                plan_row REPORT "$rel" " (retired Windows script has local edits — kept)"
                n_report=$((n_report+1))
            fi
        fi
    done

    claude_threeway "$execute"
    case "$CLAUDE_MERGE_RESULT" in
        copied)   plan_row WRITE-NEW _CLAUDE.md; n_threeway=$((n_threeway+1)) ;;
        clean)    plan_row MERGE-3WAY _CLAUDE.md " (clean — merged)"; n_threeway=$((n_threeway+1)) ;;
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

retired_has_symlink_component() {
    local rel="$1" cur="$VAULT_DIR" part rest="$1"
    while [ -n "$rest" ]; do
        case "$rest" in
            */*) part="${rest%%/*}"; rest="${rest#*/}" ;;
            *)   part="$rest"; rest="" ;;
        esac
        cur="$cur/$part"
        [ -L "$cur" ] && return 0
    done
    return 1
}

retired_ps1_python() {
    local mode="$1" rel="$2" target="$3"
    "$PYTHON" - "$mode" "$VAULT_DIR" "$rel" "$target" <<'PY'
import errno, hashlib, os, secrets, stat, sys

mode, vault_dir, rel, target = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
SHIPPED = {
    "scripts/Test-SalusOverlay.ps1": {
        "5e2b74118ed8f170c9ea5668b0a3c974f3c29be8b755bcf505b9828c9a80490d",
        "58ee07a05fc5c35d19eb410e68649e3e5eef0aaa42b341c453c0e28c01550e40",
        "763aff02e11ac77d9cf666f6f37b47ac00c59da043de2490b94c8b3e8e6a053c",
        "afe08c62a8cb99652ca82f73dbe61997d1f85f74a19c576d2c646596dfd497c5",
        "7c7381b9c572b2630618906bf42e0911ddacc5a35b3a051dbcd5021d17a8e7f1",
    },
    "scripts/lib/Salus-Overlay.ps1": {
        "7ab6a4d7148e6f25129dd7c42ab55394ed48d797595624c8704dd2dc01e37779",
        "a2170b35b2074e1454c8b5b212779434ccb3088769d200ca48f3dd9baf99c57a",
        "8bdc9997316278163b9095ca45031de089c4ebf9154d7becc54f3860ef59f635",
        "1de8928a3bcb377e9b285e8a7cd39a5f44f8fa4520ee46c2bd001f62d1db14f5",
    },
    "scripts/setup.ps1": {
        "250c7d6f2156503d2b7832b7673a94a64c325364c04ae0eeb84835f9046190eb",
        "0395b92d3e031f8ecfd57ef01b4c0ac9582404b2d329cef8c4e23710cd63fa8f",
        "b5878450697aa2b737897a16b111b5c3a96a4e5ddf69957261defa30142e563e",
        "7c459224d1fa6a6d23277e82ca1de9959c70dd555be18dd1231fa4012966e69c",
        "0e09f509c2bb2d1ce78a9efe9ded106decc1ab6522fbec99dd63cf199ae2e706",
        "3c86ab59b9100440748c0e14b30ab407718cbb47153410891bfd8ca7e196da59",
        "82d5f4244b687ee2b56410e72281979a286327d9ade93190225dde0f1e8bb814",
        "43bf421faf4a451e0fe2db5b5e30c317d1e7cdd2fba6efb66e50e7a4b5d3a87d",
        "58f2bb0f2ae42ba575ee4731ffe836fca5b94510eb286567a77538d91c76fd6e",
        "2970f9084918106fcc158215ec55aab39e5f12358bd78d4ec3e7c58b2b1f6fec",
        "ffd46941ffe75c2ab580482bbe805be0d981ef863bf8eb624c932b3c70205b4a",
    },
    "scripts/test-upgrade.ps1": {
        "3730268b6781631c5ebdf10f786e7a7241b9e7c0868c0a134d12bcf8f57656d3",
        "537e2e278f2f1377a40a5e8b9f8592a0d52692533b8e9da5c4aea3423cb326c5",
        "0deb3831f0d67288221f9efa3b26347f90dd6a581e12a3fe4ac42dbae9acaef5",
        "1936762346e298248466f19282a77f23006b10f6ba9fb2d31ed3db2410abd4de",
        "8fe2e6faf62fb9965ef1e409a2fccbf6b625c02d0ba4829d28d9c4ca06f9cbc0",
        "60475cab9453d3eca58ecf8748c5bd3c0f6eba3b23aa44a1c04a0178ec3801ec",
    },
    "scripts/test-vault-git.ps1": {
        "65ccab476b3b748736ee832db02d8e326bd024b7eac7cb95952ba549a2693b3a",
        "b58e136a5f38555c70176a9e4729b2f33baae3b162e3b869fd70084d16965da7",
        "830de10930ccde3bb6ef69b539a6b18af010a3611bb88b1623b77fa850601de0",
        "20d6a3e6cea3e2b79c0a4f1b5eaf3b24e09f6322badb83baea4c8ab9a76a1720",
        "fd22e9eeaeaeecf37fe986742ae9eeb1d18a7e3dc10e033fd46aadc196d697b0",
        "01c4a93979ae0f8013c4510fc44253e36aca24690128e55c1653d2e9a906f9bf",
    },
    "scripts/test-vault-sweeper.ps1": {
        "9e6d7f16130b786e2d4c9dab69325d2337950da07094cf03e29f84d8a0077a85",
        "f507ecf2df9e13f43f9c3ed8f9afb4654f902132b46fbf463c2d0c00b29cb666",
    },
    "scripts/upgrade.ps1": {
        "56a994f463a18ec97e6cc85d98ec12fec6fd061fba47ae0dc5bf2890bc583f23",
        "4d0cd06ed2131a5477f91ccf0858d0a6677e647896b2f1f4f1a6c89cf9c0a539",
        "3a74dec32d42c5ceaa73b2b26cc82de1e064261c882461aede333014aacc80a4",
        "49fd6c3141273a97b53dbe261155dff92b917a94027c0db67c8b4defdd6925e7",
    },
    "scripts/vault-autosync.ps1": {
        "5e2a14e042f759c269773b0cf9107ecfff8a947294e66ba34a66a583c82e4bd0",
        "1378b7c7be9c89623e807b1699e08a485cde055511f1b939d82c7bc576b10cf5",
        "22506ad59270d0bc82c517737ab821d055a811a9a5f9f2e76f69b086c54c24f1",
        "ab4245c19dec952e5c8af35d5dfd5775297349c33d20230ec95e67875b423949",
        "5f864da794f901249584cc2f9f67c320a8ac02c9fd842adee18c0b89d35702dc",
        "f753e23b7b002b9a8a0c2fc956b04be9fbbe4a8c865c5736a01c9ee2bb13bba0",
    },
}
allowed = SHIPPED.get(rel)
if not allowed:
    sys.exit(1)

def matches_bytes(raw):
    h_raw = hashlib.sha256(raw).hexdigest()
    h_lf = hashlib.sha256(raw.replace(b"\r\n", b"\n")).hexdigest()
    return h_raw in allowed or h_lf in allowed

o_dir = getattr(os, "O_DIRECTORY", 0)
o_nofol = getattr(os, "O_NOFOLLOW", 0)

def open_parent_fd(vdir, dparts):
    fd = os.open(vdir, os.O_RDONLY | o_dir)
    try:
        for dp in dparts:
            nxt = os.open(dp, os.O_RDONLY | o_dir | o_nofol, dir_fd=fd)
            os.close(fd)
            fd = nxt
        return fd
    except OSError:
        os.close(fd)
        raise

parts = [p for p in rel.split("/") if p]
if not parts:
    sys.exit(1)
dir_parts, leaf = parts[:-1], parts[-1]

if mode == "check":
    pfd = -1
    fd = -1
    try:
        if o_dir and o_nofol and os.open in os.supports_dir_fd:
            pfd = open_parent_fd(vault_dir, dir_parts)
            fd = os.open(leaf, os.O_RDONLY | o_nofol, dir_fd=pfd)
        else:
            fd = os.open(target, os.O_RDONLY | o_nofol)
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            sys.exit(1)
        with os.fdopen(fd, "rb") as fh:
            fd = -1
            raw = fh.read()
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.ENOTDIR):
            sys.exit(1)
        sys.exit(2)
    finally:
        if fd >= 0:
            os.close(fd)
        if pfd >= 0:
            os.close(pfd)
    sys.exit(0 if matches_bytes(raw) else 1)

if mode == "remove-untracked":
    if not (o_dir and o_nofol and os.rename in os.supports_dir_fd and os.link in os.supports_dir_fd):
        sys.stderr.write(f"  WARN: platform lacks dir_fd/O_NOFOLLOW for safe removal of {rel} (left as-is)\n")
        sys.exit(1)
    cur_fd = -1
    stage_fd = -1
    stage_name = ""
    try:
        cur_fd = open_parent_fd(vault_dir, dir_parts)
        st = os.lstat(leaf, dir_fd=cur_fd)
        if not stat.S_ISREG(st.st_mode):
            sys.stderr.write(f"  WARN: retired file {rel} is not a regular in-vault file (left as-is)\n")
            sys.exit(1)
        for _ in range(32):
            cand = f".retired-stage-{secrets.token_hex(8)}"
            try:
                os.mkdir(cand, 0o700, dir_fd=cur_fd)
                stage_name = cand
                break
            except FileExistsError:
                continue
        if not stage_name:
            sys.stderr.write(f"  WARN: could not create staging folder for {rel} (left as-is)\n")
            sys.exit(1)
        stage_fd = os.open(stage_name, os.O_RDONLY | o_dir | o_nofol, dir_fd=cur_fd)
        try:
            os.rename(leaf, leaf, src_dir_fd=cur_fd, dst_dir_fd=stage_fd)
        except OSError:
            os.close(stage_fd); stage_fd = -1
            try:
                os.rmdir(stage_name, dir_fd=cur_fd)
            except OSError:
                pass
            sys.stderr.write(f"  WARN: could not stage untracked retired file {rel} for removal (left as-is)\n")
            sys.exit(1)
        raw = None
        is_reg = False
        try:
            ffd = os.open(leaf, os.O_RDONLY | o_nofol, dir_fd=stage_fd)
            try:
                fst = os.fstat(ffd)
                is_reg = stat.S_ISREG(fst.st_mode)
                if is_reg:
                    with os.fdopen(ffd, "rb") as fh:
                        ffd = -1
                        raw = fh.read()
            finally:
                if ffd >= 0:
                    os.close(ffd)
        except OSError:
            is_reg = False
        if is_reg and raw is not None and matches_bytes(raw):
            os.unlink(leaf, dir_fd=stage_fd)
            os.close(stage_fd); stage_fd = -1
            os.rmdir(stage_name, dir_fd=cur_fd)
            sys.exit(0)
        try:
            lkw = {"src_dir_fd": stage_fd, "dst_dir_fd": cur_fd}
            if os.link in os.supports_follow_symlinks:
                lkw["follow_symlinks"] = False
            os.link(leaf, leaf, **lkw)
            os.unlink(leaf, dir_fd=stage_fd)
            os.close(stage_fd); stage_fd = -1
            os.rmdir(stage_name, dir_fd=cur_fd)
            sys.stderr.write(f"  WARN: retired file {rel} changed before removal (restored as-is)\n")
        except OSError as exc:
            kept_rel = "/".join(dir_parts + [stage_name, leaf])
            if exc.errno == errno.EEXIST:
                sys.stderr.write(f"  WARN: retired file {rel} changed while a newer file appeared (preserved at {kept_rel})\n")
            else:
                sys.stderr.write(f"  WARN: retired file {rel} changed before removal (preserved at {kept_rel})\n")
        sys.exit(1)
    except OSError:
        sys.stderr.write(f"  WARN: retired file {rel} could not be safely removed (left as-is)\n")
        sys.exit(1)
    finally:
        if stage_fd >= 0:
            os.close(stage_fd)
        if cur_fd >= 0:
            os.close(cur_fd)
sys.exit(1)
PY
}

retired_matches_shipped() {
    retired_ps1_python check "$1" "$2"
}

remove_retired_file() {
    local rel="$1" dst="$2"
    if retired_has_symlink_component "$rel" || [ -L "$dst" ] || [ ! -f "$dst" ]; then
        echo "  WARN: retired file $rel is not a regular in-vault file (left as-is)" >&2
        return 1
    fi
    local git_out="" git_rc=0
    git_out="$(git -C "$VAULT_DIR" rev-parse --is-inside-work-tree 2>&1)" || git_rc=$?
    if [ "$git_rc" -eq 0 ] && [ "$git_out" = "true" ]; then
        local ls_out ls_rc=0
        ls_out="$(git -C "$VAULT_DIR" ls-files -- "$rel" 2>/dev/null)" || ls_rc=$?
        if [ "$ls_rc" -ne 0 ]; then
            echo "  WARN: could not read git index for retired file $rel (left as-is)" >&2
            return 1
        fi
        if [ -n "$ls_out" ]; then
            if ! retired_matches_shipped "$rel" "$dst"; then
                echo "  WARN: retired file $rel changed before removal (left as-is)" >&2
                return 1
            fi
            if git -C "$VAULT_DIR" rm -q -- "$rel" 2>/dev/null; then
                return 0
            fi
            echo "  WARN: could not remove tracked retired file $rel (left as-is)" >&2
            return 1
        fi
    elif [ "$git_rc" -eq 128 ] && [ ! -e "$VAULT_DIR/.git" ] && [ ! -L "$VAULT_DIR/.git" ]; then
        case "$git_out" in
            *"not a git repository"*) ;;
            *)
                echo "  WARN: could not verify git repository state for retired file $rel (left as-is)" >&2
                return 1 ;;
        esac
    else
        echo "  WARN: could not verify git repository state for retired file $rel (left as-is)" >&2
        return 1
    fi
    retired_ps1_python remove-untracked "$rel" "$dst"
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
