# shellcheck shell=bash
# sourced-lib: a stand-in `codex app-server` whose hooks/list answer is read from $CODEX_HOME/hooks-list.json.
# codex_stub_make <path>; codex_stub_hook <source> <plugin-id|-> <status> <event:g:i> <command>; codex_stub_home <dir> [hook...]

codex_stub_make() {
    cat > "$1" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" = app-server ] || exit 2
read -r _; printf '{"id":1,"result":{}}\n'
read -r _; read -r _
printf '{"id":2,"result":%s}\n' "$(cat "$CODEX_HOME/hooks-list.json")"
cat > /dev/null
STUB
    chmod +x "$1"
}

codex_stub_hook() {
    local plugin=null key="/scratch/.codex/hooks.json:$4"
    if [ "$2" != - ]; then plugin="\"$2\""; key="$2:hooks/hooks.json:$4"; fi
    printf '{"key":"%s","source":"%s","pluginId":%s,"trustStatus":"%s","matcher":"Bash","handlerType":"command","command":"%s"}' \
        "$key" "$1" "$plugin" "$3" "$5"
}

codex_stub_home() {
    local dir="$1" IFS=,; shift
    mkdir -p "$dir"
    printf '{"data":[{"cwd":"/scratch","hooks":[%s],"errors":[],"warnings":[]}]}' "$*" > "$dir/hooks-list.json"
}
