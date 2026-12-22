#!/usr/bin/env bash
# himmel-secrets-helpers.sh: the approved-helper registry and checks behind himmel-secrets approve-helper, revoke-helper, list-helpers and run-helper.
# shellcheck shell=bash

read -r -d '' _hs_reg_js <<'JS'
const fs = require("fs");
const path = require("path");
const [op, file, ...a] = process.argv.slice(1);
const KEY = /^[A-Za-z_][A-Za-z0-9_]*$/;
const NAME = /^[A-Za-z0-9._-]{1,64}$/;
const die = (code, msg) => { process.stderr.write("himmel-secrets: " + msg + "\n"); process.exit(code); };
const uid = typeof process.getuid === "function" ? process.getuid() : null;
function load() {
  let st;
  try { st = fs.lstatSync(file); } catch (e) {
    if (e.code === "ENOENT") return { helpers: Object.create(null) };
    die(3, "cannot read the helper registry " + file);
  }
  if (st.isSymbolicLink() || !st.isFile()) die(3, "the helper registry " + file + " is a symlink or not a regular file; refusing");
  if ((st.mode & 0o022) !== 0) die(3, "the helper registry " + file + " is group or world writable; refusing");
  if (uid !== null && st.uid !== uid) die(3, "the helper registry " + file + " is not owned by you; refusing");
  let r;
  try { r = JSON.parse(fs.readFileSync(file, "utf8")); } catch (e) { die(3, "the helper registry " + file + " is not valid JSON; refusing"); }
  if (!r || r.schema !== 1 || !r.helpers || typeof r.helpers !== "object" || Array.isArray(r.helpers)) die(3, "the helper registry " + file + " has no schema 1 helpers table; refusing");
  const helpers = Object.create(null);
  for (const [n, e] of Object.entries(r.helpers)) {
    const bad = !NAME.test(n) || !e || typeof e.path !== "string" || e.path[0] !== "/"
      || typeof e.sha256 !== "string" || !/^[0-9a-f]{64}$/.test(e.sha256)
      || !Array.isArray(e.keys) || e.keys.length === 0 || !e.keys.every((k) => typeof k === "string" && KEY.test(k))
      || typeof e.approvedAt !== "string"
      || (e.expiresAt !== undefined && (typeof e.expiresAt !== "string" || Number.isNaN(Date.parse(e.expiresAt))));
    if (bad) die(3, "the helper registry " + file + " holds an invalid entry; refusing");
    helpers[n] = e;
  }
  return { helpers };
}
function save(r) {
  const dir = path.dirname(file);
  fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const tmp = file + ".tmp." + process.pid;
  const fd = fs.openSync(tmp, "wx", 0o600);
  try {
    fs.fchmodSync(fd, 0o600);
    fs.writeSync(fd, JSON.stringify({ schema: 1, helpers: r.helpers }, null, 2) + "\n");
    fs.fsyncSync(fd);
  } finally { fs.closeSync(fd); }
  fs.renameSync(tmp, file);
}
const reg = load();
if (op === "get") {
  const e = reg.helpers[a[0]];
  if (!e) die(4, "unknown helper: " + a[0]);
  if (e.expiresAt !== undefined && Date.parse(e.expiresAt) <= Date.now()) die(5, "helper " + a[0] + " expired at " + e.expiresAt + "; ask the operator to approve it again");
  process.stdout.write([e.path, e.sha256, e.keys.join(",")].join("\t") + "\n");
} else if (op === "add") {
  const [name, p, sha, keys, ttl] = a;
  const e = { path: p, sha256: sha, keys: keys.split(","), approvedAt: new Date().toISOString() };
  if (ttl) e.expiresAt = new Date(Date.now() + Number(ttl) * 1000).toISOString();
  reg.helpers[name] = e;
  save(reg);
} else if (op === "del") {
  if (!reg.helpers[a[0]]) die(4, "unknown helper: " + a[0]);
  delete reg.helpers[a[0]];
  save(reg);
} else if (op === "list") {
  const rows = Object.keys(reg.helpers).sort().map((n) => ({ name: n, ...reg.helpers[n] }));
  if (a[0] === "json") process.stdout.write(JSON.stringify(rows, null, 2) + "\n");
  else for (const r of rows) {
    const gone = r.expiresAt !== undefined && Date.parse(r.expiresAt) <= Date.now();
    process.stdout.write([r.name, r.path, r.keys.join(","), r.sha256.slice(0, 12), r.expiresAt ? "expires " + r.expiresAt + (gone ? " (expired)" : "") : "no expiry"].join("\t") + "\n");
  }
} else die(2, "unknown registry op");
JS

_hs_reg() {
    command -v node >/dev/null 2>&1 || _hs_die "node is needed for the helper registry"
    local _hs_op="$1"
    shift
    node -e "$_hs_reg_js" "$_hs_op" "${HIMMEL_APPROVED_HELPERS_FILE:-$(_himmel_config_dir)/approved-helpers.json}" "$@"
}

_hs_agent_session() {
    [ -z "${CLAUDECODE:-}${AI_AGENT:-}${CLAUDE_PID:-}${HIMMEL_CONSOLE_LEG:-}" ] || return 0
    local _hs_v
    for _hs_v in $(compgen -v CLAUDE_CODE_); do
        [ -z "${!_hs_v:-}" ] || return 0
    done
    return 1
}

_hs_operator_only() {
    ! _hs_agent_session || _hs_die "$1 is operator-only; an agent session cannot run it"
}

_hs_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum <"$1" | cut -d' ' -f1 # read-sink-ok: hashes only; callers pass a script that _hs_script_ok already vetted
    else shasum -a 256 <"$1" | cut -d' ' -f1 # read-sink-ok: hashes only; callers pass a script that _hs_script_ok already vetted
    fi
}

_hs_script_ok() {
    [ ! -L "$1" ] || { printf 'himmel-secrets: %s is a symlink; refusing\n' "$1" >&2; return 1; }
    [ -f "$1" ] || { printf 'himmel-secrets: %s is not a regular file; refusing\n' "$1" >&2; return 1; }
    local _hs_w
    _hs_w=$(find "$1" -maxdepth 0 \( -perm -020 -o -perm -002 \) 2>/dev/null) || { printf 'himmel-secrets: cannot check the mode of %s; refusing\n' "$1" >&2; return 1; }
    [ -z "$_hs_w" ] \
        || { printf 'himmel-secrets: %s is group or world writable; refusing\n' "$1" >&2; return 1; }
    [ -x "$1" ] || { printf 'himmel-secrets: %s is not executable; refusing\n' "$1" >&2; return 1; }
}

_hs_ttl_secs() {
    local _hs_n="${1%?}" _hs_m
    case "$1" in [1-9]*[smhd]) ;; *) return 1 ;; esac
    case "$_hs_n" in '' | *[!0-9]*) return 1 ;; esac
    [ "${#_hs_n}" -le 9 ] || return 1
    case "$1" in *s) _hs_m=1 ;; *m) _hs_m=60 ;; *h) _hs_m=3600 ;; *) _hs_m=86400 ;; esac
    printf '%s' "$((_hs_n * _hs_m))"
}

_hs_valid_helper_name() {
    [[ $1 =~ ^[a-zA-Z0-9._-]{1,64}$ ]]
}

_hs_keys_ok() {
    case "$1" in '' | ,* | *, | *,,*) return 1 ;; esac
    local _hs_k _hs_old=$IFS _hs_rc=0 _hs_noglob=0
    case $- in *f*) _hs_noglob=1 ;; esac
    set -f
    IFS=,
    # shellcheck disable=SC2206 # split the comma list
    local _hs_l=($1)
    IFS=$_hs_old
    [ "$_hs_noglob" = 1 ] || set +f
    for _hs_k in "${_hs_l[@]}"; do _hs_valid_name "$_hs_k" || _hs_rc=1; done
    return "$_hs_rc"
}

_hs_helper_verify() {
    local _hs_vnow
    _hs_script_ok "$2" || return 1
    _hs_vnow=$(_hs_sha256 "$2")
    [ -n "$_hs_vnow" ] && [ "$_hs_vnow" = "$3" ] || { printf 'himmel-secrets: sha256 of %s differs from the approved one; refusing to run helper %s\n' "$2" "$1" >&2; return 1; }
}
