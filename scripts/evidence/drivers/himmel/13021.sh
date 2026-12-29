#!/usr/bin/env bash
# evidence: The embedded registry allows Codex sign-in and API keys, OpenRouter keys only, and GitHub sign-in only.
# not-shown: The Go suite separately exercises account validation and OS credential storage.
# mutate: controlplane/internal/provider/providers.json::{"id":"codex","kind":"model","display":"Codex","family":"openai","sign_in":true,"api_key":true},
set -uo pipefail

cd "${EVIDENCE_REPO:-.}" || exit 1
if jq -e '
    def paths_for($id): [.[] | select(.id == $id) | [.sign_in, .api_key]];
    paths_for("codex") == [[true,true]] and
    paths_for("openrouter") == [[false,true]] and
    paths_for("github") == [[true,false]]
' controlplane/internal/provider/providers.json >/dev/null; then
    echo "EVIDENCE-CLAIM holds"
else
    echo "EVIDENCE-CLAIM fails: missing or incorrect provider access paths"
    exit 1
fi
