#!/usr/bin/env bash
# build-skill-index.sh — write one markdown file per installed skill, command and agent, for the `skills` qmd collection.
# Exit: 0 done, 1 usage or input error, 2 missing tool or write error.
set -uo pipefail

OUT_DIR="${SKILL_INDEX_DIR:-$HOME/.claude/skill-index}"
DRY_RUN=0

usage() {
    cat <<'EOF'
Usage: build-skill-index.sh [--out PATH] [--dry-run]

Scans installed Claude Code skills/commands/agents and emits one
markdown file per item into the output directory. Intended to be
ingested by qmd as the `skills` collection so `/skill-find` can run
hybrid BM25 + vector search.

Optional:
  --out PATH    Output directory. Default: $SKILL_INDEX_DIR or
                $HOME/.claude/skill-index.
  --dry-run     Print summary; touch nothing.

After running:
  bash scripts/skill-index/ensure-skill-index.sh

Exit: 0 done, 1 usage or input error, 2 missing tool or write error.

To query:
  qmd query --collection skills 'how do I review a PR'
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --out)      OUT_DIR="${2:-}"; shift 2 ;;
        --dry-run)  DRY_RUN=1; shift ;;
        -h|--help)  usage; exit 0 ;;
        *)          echo "ERR build-skill-index: unknown arg: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if ! command -v find >/dev/null 2>&1; then
    echo "ERR build-skill-index: required tool 'find' not on PATH" >&2
    exit 2
fi

REPO_ROOT=$(git rev-parse --show-toplevel 2>/dev/null || echo "")

gather() {
    local sources=()
    local registry="$HOME/.claude/plugins/installed_plugins.json" installed path owner src
    if [ -f "$registry" ]; then
        installed=$(python3 -I -c 'import json,sys
seen = set()
for key, entries in json.load(open(sys.argv[1]))["plugins"].items():
    for e in entries:
        if e["installPath"] not in seen:
            seen.add(e["installPath"])
            print(key.split("@")[0] + "\t" + e["installPath"])' "$registry") || return 1
        while IFS=$'\t' read -r owner path; do
            [ -d "$path" ] && sources+=("$owner"$'\t'"$path")
        done <<<"$installed"
    fi
    [ -n "$REPO_ROOT" ] && [ -d "$REPO_ROOT/marketplace/plugins" ] && sources+=($'\t'"$REPO_ROOT/marketplace/plugins")
    [ -n "$REPO_ROOT" ] && [ -d "$REPO_ROOT/.claude" ] && sources+=($'\t'"$REPO_ROOT/.claude")

    for src in ${sources[@]+"${sources[@]}"}; do
        owner="${src%%$'\t'*}"
        src="${src#*$'\t'}"
        find "$src" -path '*/commands/*.md' -type f 2>/dev/null | while read -r f; do
            local plugin name kind="command"
            if [ -n "$owner" ]; then
                plugin="$owner"
            elif [[ "$f" == */marketplace/plugins/* ]]; then
                plugin=$(printf '%s' "$f" | sed -E 's|.*/marketplace/plugins/([^/]+)/.*|\1|')
            else
                plugin="local"
            fi
            name=$(basename "$f" .md)
            printf '%s|%s|%s:%s|%s\n' "$kind" "$plugin" "$plugin" "$name" "$f"
        done || return 1
        find "$src" -path '*/agents/*.md' -type f 2>/dev/null | while read -r f; do
            local plugin name kind="agent"
            if [ -n "$owner" ]; then
                plugin="$owner"
            elif [[ "$f" == */marketplace/plugins/* ]]; then
                plugin=$(printf '%s' "$f" | sed -E 's|.*/marketplace/plugins/([^/]+)/.*|\1|')
            else
                plugin="local"
            fi
            name=$(basename "$f" .md)
            printf '%s|%s|%s:%s|%s\n' "$kind" "$plugin" "$plugin" "$name" "$f"
        done || return 1
        find "$src" -path '*/skills/*/SKILL.md' -type f 2>/dev/null | while read -r f; do
            local plugin name kind="skill"
            if [ -n "$owner" ]; then
                plugin="$owner"
            elif [[ "$f" == */marketplace/plugins/* ]]; then
                plugin=$(printf '%s' "$f" | sed -E 's|.*/marketplace/plugins/([^/]+)/.*|\1|')
            else
                plugin="local"
            fi
            name=$(basename "$(dirname "$f")")
            printf '%s|%s|%s:%s|%s\n' "$kind" "$plugin" "$plugin" "$name" "$f"
        done || return 1
    done
}

extract_description() {
    local file="$1"
    awk '
        BEGIN { in_fm = 0 }
        NR == 1 && /^---[[:space:]]*$/ { in_fm = 1; next }
        in_fm == 1 && /^---[[:space:]]*$/ { exit }
        in_fm == 1 && /^description:[[:space:]]*/ {
            sub(/^description:[[:space:]]*/, "");
            sub(/^["'"'"']/, ""); sub(/["'"'"']$/, "");
            print; exit
        }
    ' "$file"
}

extract_body() {
    local file="$1"
    awk '
        BEGIN { in_fm = 0; seen_fm_end = 0; count = 0 }
        NR == 1 && /^---[[:space:]]*$/ { in_fm = 1; next }
        in_fm == 1 && /^---[[:space:]]*$/ { in_fm = 0; seen_fm_end = 1; next }
        in_fm == 0 && seen_fm_end == 0 && /^---[[:space:]]*$/ { next }
        in_fm == 0 {
            if (count++ < 40) print
            else exit
        }
    ' "$file"
}

generated_entry() {
    local file="$1"
    [ -f "$file" ] && [ ! -L "$file" ] && awk -v file="${file##*/}" '
        NR == 1 && $0 != "---" { exit }
        NR == 2 && /^name: [^:]+:.+$/ {
            name = substr($0, 7)
            safe = name
            gsub(/[:\/]/, "_", safe)
        }
        NR == 3 && !/^kind: (command|agent|skill)$/ { exit }
        NR == 4 && $0 != "plugin: " substr(name, 1, index(name, ":") - 1) { exit }
        NR == 5 && !/^invocation: \/.+$/ { exit }
        NR == 6 && !/^source: .+$/ { exit }
        NR == 7 {
            generated = ($0 == "---" && safe ".md" == file)
            exit
        }
        END { exit !generated }
    ' "$file"
}

tmp_list=$(mktemp "${TMPDIR:-$HOME}/skill-list.XXXXXX") || exit 2
trap 'rm -f "$tmp_list"' EXIT
gather > "$tmp_list" || { echo "ERR build-skill-index: cannot scan skill sources" >&2; exit 1; }
total=$(wc -l < "$tmp_list" | tr -d ' ')

if [ "$DRY_RUN" -eq 1 ]; then
    echo "DRY build-skill-index: would scan + write $total items to $OUT_DIR"
    head -20 "$tmp_list" | awk -F'|' '{ printf "  - %s (%s)\n", $3, $1 }'
    [ "$total" -gt 20 ] && echo "  ... ($((total - 20)) more)"
    exit 0
fi

mkdir -p "$OUT_DIR" || { echo "ERR build-skill-index: cannot create $OUT_DIR" >&2; exit 2; }
seen=$'\n'
kept=$'\n'
written=0
while IFS='|' read -r kind plugin qname src; do
    [ -z "$qname" ] && continue
    case "$seen" in *$'\n'"$qname"$'\n'*) continue ;; esac
    seen="$seen$qname"$'\n'
    safe_name=$(printf '%s' "$qname" | tr ':/' '__')
    out_file="$OUT_DIR/$safe_name.md"
    if { [ -e "$out_file" ] || [ -L "$out_file" ]; } && ! generated_entry "$out_file"; then
        echo "ERR build-skill-index: refusing to overwrite $out_file" >&2
        exit 2
    fi
    desc=$(extract_description "$src") && body=$(extract_body "$src") || exit 1
    {
        echo "---"
        echo "name: $qname"
        echo "kind: $kind"
        echo "plugin: $plugin"
        echo "invocation: /$(printf '%s' "$qname" | sed 's|.*:||')"
        echo "source: $src"
        echo "---"
        echo
        if [ -n "$desc" ]; then
            echo "**Description:** $desc"
            echo
        fi
        echo "## Body excerpt"
        echo
        echo "$body"
    } > "$out_file.tmp" && mv -f -- "$out_file.tmp" "$out_file" || exit 2
    kept="$kept$safe_name.md"$'\n'
    written=$((written+1))
done < "$tmp_list"

for out_file in "$OUT_DIR"/*.md "$OUT_DIR"/.*.md; do
    case "$kept" in *$'\n'"${out_file##*/}"$'\n'*) continue ;; esac
    if generated_entry "$out_file"; then
        rm -f -- "$out_file" || exit 2
    fi
done

echo "build-skill-index: wrote $written item files to $OUT_DIR"
echo "Next: bash scripts/skill-index/ensure-skill-index.sh   (registers the 'skills' qmd collection)"
exit 0
