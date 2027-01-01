#!/usr/bin/env bash
# _hermetic-home.sh: sourced by every himmelctl test suite; gives each one its own install record and clean process list.
_HPROV_BASE="${TMPDIR:-${HOME:-.}/himmel_tmp}"
mkdir -p "$_HPROV_BASE" || { echo "hermetic-home: FATAL — no scratch root for HIMMEL_PROVENANCE_DIR" >&2; exit 1; }
# prim-ok: tmp-reap.sh FAMILIES reaps himmel-prov.*; a prim.* name would leak (nothing reaps it)
HIMMEL_PROVENANCE_DIR="$(mktemp -d "${_HPROV_BASE%/}/himmel-prov.XXXXXX")" || { echo "hermetic-home: FATAL — no scratch dir for HIMMEL_PROVENANCE_DIR" >&2; exit 1; }; export HIMMEL_PROVENANCE_DIR
_hermetic_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export HIMMELCTL_OPERATOR_PROC="$_hermetic_dir/fixtures/operator-proc-clean"
export HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMEL_USER_SCOPE_INSTALL="${HIMMEL_USER_SCOPE_INSTALL-1}"
export HIMMEL_CONFIG_AUDIT_ENV_FILE="$HIMMEL_PROVENANCE_DIR/no.env"
