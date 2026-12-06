#!/usr/bin/env bash
kp_stage() {
  local src="$1" dst="$2" kp="$3" f rel out
  mkdir -p "$dst" || return 1
  find "$src" -type f | while IFS= read -r f; do
    rel="${f#"$src"/}"
    out="$dst/${rel//@@KP@@/$kp}"
    mkdir -p "$(dirname "$out")" && sed "s/@@KP@@/$kp/g" "$f" > "$out" || return 1
  done
}
