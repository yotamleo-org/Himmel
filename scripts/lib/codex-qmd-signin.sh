# shellcheck shell=bash
# How Codex signs in to the shared qmd server. install-himmel-codex.sh writes the
# entry; himmel-doctor.sh reads it back. The token is read only by
# qmd-auth-headers.sh, which Codex runs when it connects.

codex_qmd_token_file_default() { printf '%s\n' "$HOME/.config/qmd/http-token"; }

codex_qmd_token_file() {
  printf '%s\n' "${QMD_HTTP_AUTH_FILE:-${QMD_HTTP_TOKEN_FILE:-${XDG_CONFIG_HOME:-$HOME/.config}/qmd/http-token}}"
}

codex_qmd_parse() {
  awk -v SQ="'" '
    { sub(/\r$/, ""); fresh = (str == "" && !depth) }
    fresh && /^[ \t]*\[/ {
      h = $0; sub(/^[ \t]*\[/, "", h); sub(/\].*$/, "", h)
      gsub(/[ \t]*\.[ \t]*/, ".", h); gsub(/^[ \t]+|[ \t]+$/, "", h); gsub("[\"" SQ "]", "", h)
      on = (h == "mcp_servers.qmd"); tbl = h
      if (on) print NR "\ttable"
      if (index(h, "mcp_servers.qmd.") == 1) print NR "\tsub\t" substr(h, 17)
      next
    }
    {
      cut = length($0) + 1
      for (i = 1; i < cut; i++) {
        c = substr($0, i, 1); three = substr($0, i, 3)
        if (str != "") {
          if (c == "\\" && substr(str, 1, 1) == "\"") i++
          else if (substr($0, i, length(str)) == str) { i += length(str) - 1; str = "" }
        }
        else if (c == "#") cut = i
        else if (three == "\"\"\"" || three == SQ SQ SQ) { str = three; i += 2 }
        else if (c == "\"" || c == SQ) str = c
        else if (c == "[" || c == "{") depth++
        else if (c == "]" || c == "}") depth--
      }
      if (length(str) == 1) str = ""
    }
    fresh && !on && index(tbl, "mcp_servers.qmd.") != 1 && (eq = index($0, "=")) && eq < cut {
      k = substr($0, 1, eq - 1); gsub("[ \t\"" SQ "]", "", k); p = (tbl == "" ? k : tbl "." k)
      if (p == "mcp_servers.qmd" || index(p, "mcp_servers.qmd.") == 1 || (p == "mcp_servers" && substr($0, eq, cut - eq) ~ /qmd/)) print NR "\tother"
    }
    on && !fresh { print NR "\tmore\t" key }
    on && fresh {
      s = substr($0, 1, cut - 1); eq = index(s, "=")
      if (!eq) next
      key = substr(s, 1, eq - 1); val = substr(s, eq + 1)
      gsub("[ \t\"" SQ "]", "", key); gsub(/^[ \t]+|[ \t]+$/, "", val)
      print NR "\tkey\t" key "\t" val
    }' "$1" 2>/dev/null || true
}

codex_qmd_get() {
  local v
  v="$(codex_qmd_parse "$1" | awk -F'\t' -v k="$2" '$2=="key" && $3==k && !n++ {print $4}')"
  case "$v" in
    \'*\') v="${v#\'}"; v="${v%\'}" ;;
    \"*\") v="${v#\"}"; v="$(printf '%s\n' "${v%\"}" | sed 's/\\"/"/g')" ;;
  esac
  printf '%s\n' "$v"
}

codex_qmd_keys() { codex_qmd_parse "$1" | awk -F'\t' '$2=="key" || $2=="sub" {print $3}'; }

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
  line="$(codex_qmd_get "$1" http_headers_helper)"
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
  QMD_HTTP_AUTH_FILE="$2" bash "$1" 2>/dev/null | grep -q '"Authorization":[[:space:]]*"Bearer [^"]'
}
