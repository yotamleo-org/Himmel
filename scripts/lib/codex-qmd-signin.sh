# shellcheck shell=bash
# How Codex signs in to the shared qmd server. install-himmel-codex.sh writes the
# entry; himmel-doctor.sh reads it back. The token is read only by
# qmd-auth-headers.sh, which Codex runs when it connects.

codex_qmd_token_file_default() { printf '%s\n' "$HOME/.config/qmd/http-token"; }

codex_qmd_token_file() {
  printf '%s\n' "${QMD_HTTP_AUTH_FILE:-${QMD_HTTP_TOKEN_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd/http-token}}"
}

codex_qmd_table() { awk '{sub(/\r$/,"")} /^\[/{on=($0 ~ /^\[mcp_servers\.qmd\][[:space:]]*(#.*)?$/)} on' "$1" 2>/dev/null || true; }

codex_qmd_helper_command() {
  local script="$1" file="$2"
  case "$script$file" in *[\'\"\$\`\\]* | *$'\n'*) return 1 ;; esac
  if [ "$file" = "$(codex_qmd_token_file_default)" ]; then
    printf 'bash "%s"\n' "$script"
  else
    printf 'QMD_HTTP_AUTH_FILE="%s" bash "%s"\n' "$file" "$script"
  fi
}

codex_qmd_helper() {
  local line file=""
  line="$(codex_qmd_table "$1" | sed -n -e "s/^http_headers_helper = '\(.*\)'\$/\1/p" \
    -e 's/^http_headers_helper = "\(.*\)"$/\1/p' | sed 's/\\"/"/g')"
  case "$line" in
    'QMD_HTTP_AUTH_FILE="'*'" bash "'*) file="${line#QMD_HTTP_AUTH_FILE=\"}"; file="${file%%\" bash *}"; line="bash ${line#*\" bash }" ;;
  esac
  case "$line" in
    'bash "'*'/marketplace/plugins/qmd/scripts/qmd-auth-headers.sh"') ;;
    *) return 0 ;;
  esac
  line="${line#bash \"}"
  printf '%s\n%s\n' "${line%\"}" "$file"
}

codex_qmd_can_sign() {
  QMD_HTTP_AUTH_FILE="$2" bash "$1" 2>/dev/null | grep -q '"Authorization"'
}
