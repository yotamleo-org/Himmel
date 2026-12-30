#!/usr/bin/env bash
# salus medical-vault overlay — apply_salus_overlay <repo_root> applies the PHI-free _profiles/salus/ overlay; sourced by setup.sh (--medical) and the hermetic test.
# Always (re)installs the medic skill, egress floor and settings.json (only if absent); scaffolds never overwrite operator content.
# Appends the posture block to _CLAUDE.md once, drops the .salus-profile and .salus markers (never overwriting .salus). bash 3.2-safe.
apply_salus_overlay() {
  local repo_root="$1"
  local ov="$repo_root/_profiles/salus"
  local today
  today="$(date +%F)"
  if [ ! -d "$ov" ]; then
    echo "salus-overlay: overlay not found at $ov" >&2
    return 1
  fi
  mkdir -p "$repo_root/.claude/skills" "$repo_root/.claude/hooks"
  cp -R "$ov/.claude/skills/medic" "$repo_root/.claude/skills/"
  cp "$ov/.claude/hooks/block-cloud-egress.sh" "$repo_root/.claude/hooks/"
  chmod +x "$repo_root/.claude/hooks/block-cloud-egress.sh" 2>/dev/null || true
  if [ ! -e "$repo_root/.claude/settings.json" ]; then
    cp "$ov/.claude/settings.json" "$repo_root/.claude/settings.json"
  else
    echo "salus-overlay: .claude/settings.json exists — not overwritten; ensure its PreToolUse entry for .* is" >&2
    # shellcheck disable=SC2016 # printed as text for the settings file
    printf '%s\n' '  { "type": "command", "command": "bash \"$CLAUDE_PROJECT_DIR/.claude/hooks/block-cloud-egress.sh\"", "timeout": 15, "onFailure": "block" }' >&2
    echo "  Without this entry, a broken check lets calls through (needs Claude Code 2.1.295 or newer)." >&2
  fi
  local f
  for f in _skin-photo-archive.md _derm-visit-prep.template.md; do
    if [ ! -e "$repo_root/$f" ]; then
      sed "s/<scaffold-date>/$today/" "$ov/$f" > "$repo_root/$f"
    fi
  done
  mkdir -p "$repo_root/_media/skin"
  [ -e "$repo_root/_media/skin/.gitkeep" ] || cp "$ov/_media/skin/.gitkeep" "$repo_root/_media/skin/.gitkeep"
  if [ -f "$repo_root/_CLAUDE.md" ] && ! grep -q "salus-posture-block" "$repo_root/_CLAUDE.md"; then
    printf '\n' >> "$repo_root/_CLAUDE.md"
    cat "$ov/_CLAUDE.salus.md" >> "$repo_root/_CLAUDE.md"
  fi
  if [ -f "$repo_root/_CLAUDE.md" ] && ! grep -q "salus-posture-agy" "$repo_root/_CLAUDE.md"; then
    printf '\n' >> "$repo_root/_CLAUDE.md"
    cat "$ov/_CLAUDE.salus-agy.md" >> "$repo_root/_CLAUDE.md"
  fi
  if [ -f "$repo_root/_CLAUDE.md" ] && ! grep -q "salus-posture-floors" "$repo_root/_CLAUDE.md"; then
    printf '\n' >> "$repo_root/_CLAUDE.md"
    cat "$ov/_CLAUDE.salus-floors.md" >> "$repo_root/_CLAUDE.md"
  fi
  if [ -e "$repo_root/.agents/hooks.json" ]; then
    echo "salus-overlay: WARNING .agents/hooks.json exists in the vault — it fails closed outside himmel; remove it (Antigravity hooks come from the user-scope backstop)" >&2
  fi
  printf 'salus medical-vault profile - managed by setup --medical / upgrade\n' > "$repo_root/.salus-profile"
  [ -e "$repo_root/.salus" ] || : > "$repo_root/.salus"
  return 0
}
