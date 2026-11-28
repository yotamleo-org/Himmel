# shellcheck shell=bash
# Argv-spawn detection for the headless commit gate:
# scripts/hooks/check-no-headless-gemini.sh. Sourced, never run. The gate passes
# its own program literal and opt-in marker, so the spawn pattern and the
# multi-line join stay in one place.

# headless_spawn_pattern <program-ERE>
# Prints the SPAWN_PATTERN for one program (e.g. `claude(\.exe)?`). Deny-leaning
# by design, no variable tracing: any spawn-family call whose program argument is
# the literal program needs the opt-in marker, wherever the flags are. Covers
# spawn/exec/execFile[Sync], Bun.spawn[Sync], child_process.*, python
# subprocess.{run,call,check_call,check_output,Popen} and os.exec*/spawn*. The
# program must be the first argument (optionally the first array element), so
# `spawnSync('git', [<program>])` and `spawnSync('my<program>', …)` stay clean.
# Bun's object form `Bun.spawn({ cmd: [<program>, …] })` is covered.
headless_spawn_pattern() {
    local q='["'"'"']'
    printf '%s' "(^|[^A-Za-z0-9_])(spawn|spawnSync|exec|execSync|execFile|execFileSync|fork|Popen|run|call|check_call|check_output|execv|execvp|execve|execvpe|execl|execlp|execle|execlpe)[[:space:]]*\\([[:space:]]*(\\{[^)]*cmd[[:space:]]*:[[:space:]]*)?\\[?[[:space:]]*${q}$1${q}|(^|[^A-Za-z0-9_])spawn(v|l)p?e?[[:space:]]*\\([^,)]*,[[:space:]]*${q}$1${q}"
}

headless_spawn_join() {
    local f="$1" hash_cmt
    case "${f##*/}" in
        *.py|*.sh|*.bash|*.zsh|*.rb|*.yaml|*.yml|*.toml|*.pl|*.r|*.R|*.ps1) hash_cmt=1 ;;
        *) hash_cmt=0 ;;
    esac
    HASH_CMT="$hash_cmt" SPAWN_RE="$2" SPAWN_WIN="$3" SPAWN_MARK="$4" awk '
        BEGIN { re = ENVIRON["SPAWN_RE"]; win = ENVIRON["SPAWN_WIN"] + 0; hash = ENVIRON["HASH_CMT"] + 0; mark = ENVIRON["SPAWN_MARK"] }
        function depth(s,   t, o, c) {
            t = s; o = gsub(/[(\[{]/, "&", t)
            t = s; c = gsub(/[)\]}]/, "&", t)
            return o - c
        }
        {
            L[NR] = $0; s = $0; cmt = 0
            while (1) {
                if ((s ~ /^[[:space:]]*\/\// || (hash && s ~ /^[[:space:]]*#/)) && s !~ /[(\[{)\]}]/) { s = ""; cmt = 1; break }
                if (s !~ /^[[:space:]]*\/\*/) break
                t = s; sub(/^[[:space:]]*\/\*/, "", t)
                if (!match(t, /\*\//) || substr(t, 1, RSTART - 1) ~ /[(\[{)\]}]/) break
                s = substr(t, RSTART + 2); cmt = 1
            }
            skip0[NR] = (cmt && s ~ /^[[:space:]]*$/)
            C0[NR] = s
            s = $0
            gsub(/\/\*([^*]|\*+[^*\/])*\*+\//, " ", s)
            sub(/(^|[[:space:]])\/\/.*$/, "", s)
            if (hash) sub(/(^|[[:space:]])#.*$/, "", s)
            skip1[NR] = (s ~ /^[[:space:]]*$/)
            C1[NR] = s
        }
        function scan(pass,   i, j, J, d, hit, n, ok, k, c) {
            for (i = 1; i <= NR; i++) {
                if (pass ? skip1[i] : skip0[i]) continue
                c = pass ? C1[i] : C0[i]
                d = depth(c); if (d <= 0) continue
                j = i; J = c; hit = 0; n = 0
                while (d > 0 && j < NR && n < win) {
                    j++
                    if (pass ? skip1[j] : skip0[j]) continue
                    n++
                    c = pass ? C1[j] : C0[j]
                    J = J " " c; d += depth(c)
                    if (!hit && J ~ re) { hit = j }
                }
                if (!hit) continue
                ok = 0
                for (k = (i > 1 ? i - 1 : 1); k <= hit; k++)
                    if (index(L[k], mark)) ok = 1
                if (!ok) print hit ":" L[hit]
            }
        }
        END { scan(0); scan(1) }' 2>/dev/null <"$f" ||
        echo "0:headless spawn join failed"
}
