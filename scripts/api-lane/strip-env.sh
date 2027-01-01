#!/usr/bin/env bash
# run a non-API child without the API-lane variables listed below.
case "${1:-}" in
-h|--help)
  cat <<'EOF'
strip-env.sh: run a command without the Anthropic credentials and the API-lane variables this script lists.
Usage: strip-env.sh -- <cmd> [args...]
Exit: the command's own status; 2 this help or usage.
EOF
  exit 2 ;;
esac
[ "${1:-}" = "--" ] && shift
[ "$#" -gt 0 ] || { echo "usage: strip-env.sh -- <cmd> [args...]" >&2; exit 2; }
org=()
for v in $(compgen -e ANTHROPIC_ORG_); do
  case "$v" in *_KEY) org+=(-u "$v") ;; esac
done
exec env -u ANTHROPIC_API_KEY -u ANTHROPIC_AUTH_TOKEN ${org[@]+"${org[@]}"} \
  -u CLAUDE_CODE_OAUTH_TOKEN -u ANTHROPIC_PROFILE -u ANTHROPIC_FEDERATION_RULE_ID -u ANTHROPIC_ORGANIZATION_ID \
  -u HIMMEL_API_LANE -u HIMMEL_API_ACCOUNT -u HIMMEL_API_KEY_ID \
  -u HIMMEL_API_CREDIT_CONFIG -u HIMMEL_API_CREDIT_SNAPSHOT -u HIMMEL_API_CREDIT_STATE \
  -u LQ_API_KEY -u LQ_API_ACCOUNT -u LQ_API_KEY_ID -u LQ_API_LANE \
  -u HIMMEL_API_CREDIT_FORMAT -u HIMMEL_API_CLAUDE_BIN -u HIMMEL_API_JOB_ID \
  -u HIMMEL_API_PROOF -u HIMMEL_API_PROOF_CHIEF -u HIMMEL_API_ALLOWANCE_READER "$@"
