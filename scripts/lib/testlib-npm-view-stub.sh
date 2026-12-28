#!/usr/bin/env bash
# Sourced by test suites, never executed. The suite runner's sandbox has no
# network, so each real `npm view` there waits out its 30 s timeout.
npm_view_stub() {
    local dir="$1" real
    real="$(command -v npm 2>/dev/null || true)"
    mkdir -p "$dir" || return 1
    cat > "$dir/npm" <<EOF
#!/bin/sh
if [ "\$1" = view ]; then
    case "\$2" in
        @openai/codex) echo "\${STUB_CODEX_LATEST:-0.0.1}" ;;
        @anthropic-ai/claude-code) echo "\${STUB_CLAUDE_LATEST:-0.0.1}" ;;
        *) echo 0.0.1 ;;
    esac
    exit 0
fi
[ -n "$real" ] && exec "$real" "\$@"
exit 127
EOF
    chmod +x "$dir/npm" || return 1
    export PATH="$dir:$PATH"
}
