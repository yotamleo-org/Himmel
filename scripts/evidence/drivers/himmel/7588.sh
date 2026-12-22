#!/usr/bin/env bash
# verify: feature
# evidence: The Pages upload action, the CI image lock and the obsidian-triage scraping and transcription locks are at the bumped releases, orjson is gone from the scraping lock, and the plugin version is raised so an update picks the locks up.
# not-shown: installing the locks and the Pages deploy, which need the network (https://pip.pypa.io/en/stable/topics/secure-installs/)
# mutate: marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json::"version"
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"

at_least() { [ -n "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]; }

check() {
    echo "   $1: ${3:-missing} (want $2 or later)"
    at_least "$2" "$3" || fail "$1 is ${3:-missing}, below $2"
}

pins() {
    local file=$1 spec name got
    shift
    [ -f "$file" ] || fail "no $file"
    echo "$file"
    for spec in "$@"; do
        name=${spec%:*}
        got=$(sed -n "s/^$name\(\[[^]]*\]\)\{0,1\}==\([0-9][0-9.]*\)\([ ;\\].*\)\{0,1\}$/\2/p" "$file")
        check "$name" "${spec#*:}" "$got"
    done
}

echo "1. Pages upload action"
pin='^[[:space:]]*- uses: actions/upload-pages-artifact@\([0-9a-f]\{40\}\) # v\([0-9][0-9.]*\)$'
read -r sha tag <<< "$(sed -n "s|$pin|\1 \2|p" .github/workflows/pages.yml)"
check upload-pages-artifact 5.0.1 "$tag"
if [ "$tag" = 5.0.1 ] && [ "${sha:0:12}" != 184611a94951 ]; then fail "the commit pinned as v5.0.1 is not that release"; fi

echo "2. Lock files"
pins .github/ci-image/requirements-ci.txt \
    filelock:4.6.1 platformdirs:4.15.1 python-discovery:1.9.14 pyyaml:6.0.5 "virtualenv:21.18.1"

tools=marketplace/plugins/obsidian-triage/tools
pins "$tools/requirements-scrapling.txt" \
    scrapling:0.5.4 browserforge:2.0.1 playwright:1.66.1 playwright-blocker:1.2.0 netaddr:1.3.0 idna:3.22 soupsieve:4.1.5
pins "$tools/requirements-whisper.txt" \
    ctranslate2:4.9.4 filelock:4.7.0 flatbuffers:26.12.11 huggingface-hub:2.8.0 protobuf:7.37.1 tqdm:4.70.2 \
    idna:3.22 pyyaml:6.0.5
grep -Eiq '^orjson([^a-z0-9_.-]|$)' "$tools/requirements-scrapling.txt"
case $? in
    0) fail "orjson is still in the scraping lock" ;;
    1) ;;
    *) fail "grep could not read the scraping lock" ;;
esac
echo "   orjson: not in the scraping lock"

echo "3. Plugin version"
check obsidian-triage 0.2.225 "$(sed -n 's/^[[:space:]]*"version": "\([0-9.]*\)",$/\1/p' marketplace/plugins/obsidian-triage/.claude-plugin/plugin.json)"

echo "EVIDENCE-CLAIM holds"
