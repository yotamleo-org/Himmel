#!/usr/bin/env bash
# feature: luna
# evidence: resuming a stopped index rebuild whose working copy was closed cleanly in WAL mode keeps the finished vectors, passes the model check and removes its marker, where a read-only read of that copy cannot open it.
# verify: fix
# mutate: scripts/luna/qmd-embed-model.sh::local uri_path=
# not-shown: the macOS sqlite3 itself, stood in for here by a program that refuses a read-only read of a closed WAL copy (https://github.com/yotamleo-org/Himmel)
# not-shown: the real embedding program and a real index, stood in for by a small stub and a made-up database (https://github.com/yotamleo-org/Himmel)
# not-shown: a user's own sqlite settings and a copy path with two slashes, which scripts/luna/test-qmd-embed-model.sh covers (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

t="$(mktemp -d "${TMPDIR:?}/ev-14304.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$t"' EXIT
home="$t/home" bin="$t/bin"
cache="$home/.cache/qmd"
mkdir -p "$cache" "$home/.config/qmd" "$bin" || fail setup-dirs
uri() { sed -n "s/^$1_URI='\(.*\)'\$/\1/p" scripts/luna/qmd-embed-model.sh; }
gemma="$(uri GEMMA)" qwen="$(uri QWEN)"
[ -n "$gemma" ] && [ -n "$qwen" ] || fail setup-model-names
real="$(command -v sqlite3)" || fail setup-no-sqlite3

printf '#!/bin/sh\nexit 1\n' >"$bin/pgrep"
printf '#!/bin/sh\nexit 9\n' >"$bin/fake-smi"
cat >"$bin/uname" <<'EOF'
#!/bin/sh
case "${1:-}" in -m) echo x86_64 ;; *) echo Linux ;; esac
EOF
cat >"$bin/sqlite3" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = -readonly ] && [ "${@: -2:1}" = "$COPY" ] && [ ! -e "$COPY-wal" ] && [ ! -e "$COPY-shm" ]; then
    echo "unable to open database file (14)" >&2
    exit 1
fi
exec "$REAL_SQLITE" "$@"
EOF
cat >"$bin/qmd" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
if [ "$1" = embed ] && [ "${2:-}" = --force ]; then
    "$REAL_SQLITE" "$INDEX_PATH" "UPDATE content_vectors SET hash='new-' || hash;" || exit 1
fi
if [ "$*" = embed ]; then
    "$REAL_SQLITE" "$INDEX_PATH" "PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null || exit 1
    rm -f "$INDEX_PATH-wal" "$INDEX_PATH-shm"
fi
echo "All content hashes already have embeddings."
EOF
chmod +x "$bin"/* || fail setup-stubs
printf 'MemTotal:       16000000 kB\n' >"$t/meminfo"

index() {
    "$real" "$1" "CREATE TABLE content_vectors(hash TEXT, seq INT, model TEXT); CREATE TABLE vectors_vec(hash_seq TEXT, embedding BLOB /* float[$2] */); INSERT INTO content_vectors VALUES('h1',0,'$3');" || fail setup-index
}
index "$cache/index.sqlite" 768 "$gemma"
copy="$cache/index.reembed-qwen.sqlite"
index "$copy" 1024 "$qwen"
"$real" "$copy" "PRAGMA journal_mode=WAL; PRAGMA wal_checkpoint(TRUNCATE);" >/dev/null || fail setup-wal
rm -f "$copy-wal" "$copy-shm"
: >"$copy.partial"
: >"$t/calls"

rc=0
env -u QMD_CONFIG_DIR -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u INDEX_PATH -u QMD_EMBED_MODEL -u QMD_RERANK_MODEL -u QMD_GENERATE_MODEL \
    HOME="$home" PATH="$bin:$PATH" REAL_SQLITE="$real" COPY="$copy" CALLS="$t/calls" \
    QMD_EMBED_NVIDIA_SMI="$bin/fake-smi" QMD_EMBED_MEMINFO="$t/meminfo" \
    bash scripts/luna/qmd-embed-model.sh reembed --model qwen --qmd-bin "$bin/qmd" >"$t/out" 2>&1 || rc=$?

kept="$("$real" "$copy" "SELECT hash FROM content_vectors;" 2>/dev/null)"
marker=removed
[ ! -e "$copy.partial" ] || marker="still there"
echo "resume of a cleanly closed copy: exit $rc, finished vector ${kept:-gone}, marker $marker"
sed 's/^/the embedding program was called: /' "$t/calls"

[ "$rc" = 0 ] || fail resume-did-not-finish
[ "$kept" = h1 ] || fail finished-vector-not-kept
[ "$marker" = removed ] || fail marker-left
! grep -q -- '--force' "$t/calls" || fail rebuild-forced

echo "EVIDENCE-CLAIM holds"
