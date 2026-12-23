# The generated grammar matrix, shared by the sliced matrix shards
# test-block-write-into-main-checkout-matrix{1,2,3}.sh (one loop
# over every cell took ~6 min, so the cell stream is split across three suites
# to stay under the CI per-suite cap). SOURCED after lib-test-write-fence.sh;
# not a suite (no test- prefix). `_matrix_run_slice K N` runs the cells whose
# 1-based index i satisfies i % N == K % N, so slices 1..N partition the stream.
# One-off assertions (the ordering guard, the enumerator check, and the two
# non-empty guards' ok line) are emitted by slice 1 ONLY, so the summed PASS
# count across the shards equals the pre-split single suite's; every slice
# still FAILS on an empty class or a broken enumerator.
# shellcheck shell=bash
# sourced-lib


# WHY THIS EXISTS: three CR rounds each found one more cell of the SAME finite
# grammar (verb x destination-kind x placement x source-kind) and fixed it one
# cell at a time. Enumerating the whole grammar and letting the real commands
# decide each verdict is what replaces predicting the next cell by hand.
#
# THE THREE-CLASS CONTRACT (chief ruling). Two classes would force the
# known OS-refused over-blocks to be either red rows or silently tolerated
# ones; neither is acceptable, so each cell is classified from GROUND TRUTH:
#   (A) the primary CHANGED            -> the fence MUST deny.  STRICT.
#                                         This is the fail-open guard.
#   (B) the command SUCCEEDED and the
#       primary is unchanged           -> the fence MUST allow. STRICT.
#                                         This is the false-positive guard —
#                                         what stops the fence degenerating
#                                         into "deny everything".
#   (C) the command FAILED at the OS
#       level and the primary is
#       unchanged                      -> an over-block is TOLERATED. Counted
#                                         and PRINTED, asserted neither way.
# The class-C over-blocks are DOCUMENTED, not defects: modelling each verb's
# OS-level failure conditions is the shell-parser line this file refuses to
# cross, and relaxing them would move in the fail-OPEN direction for zero
# security gain. Do not "fix" a class-C cell.

# ---- the grammar, GENERATED (four plainly-named axes, nested loops) ----

# _matrix_src_verbs / _matrix_srcless_verbs — the VERB axis, generated.
#
# SPELLING AXIS: an option that takes a destination
# DIRECTORY has FOUR spellings, and the option that FLIPS destination
# semantics to ENTRY has TWO. `--target-directory DIR`
# (long-spaced) was a fail-open precisely because the axis listed only one
# spelling — so the GENERATOR owns them now, across cp/mv/ln alike. Fixing
# one spelling and leaving three is the Mode-1 pattern in miniature; making
# the spelling an axis is what stops a further form appearing unlisted.
# Each entry is "label<TAB>command-template" so there is no second, separately
# maintained label->template lookup to drift out of step.
#
# ABBREVIATIONS: a further form appears, but
# not as an ENUMERABLE spelling — GNU getopt_long's unambiguous long-
# option ABBREVIATION makes the spelling axis INFINITE (`--targ`, `--tar`,
# `--ta`, ... are all live). An infinite axis cannot be enumerated, so the
# fix moved from the axis to a RULE (_bwimc_is_long_abbrev, a prefix test).
# Below, each abbreviation-eligible option gets exactly ONE representative
# abbreviated entry, not a fourth spelling-family: the fix is prefix-based
# and every abbreviation of a given option runs through the SAME helper call,
# so one abbreviation exercises the rule and every shorter or longer one is
# the same code path. The negative control (an unrelated long option must
# NOT be claimed) lives as hand-written suite rows (58g/58h), not here — it
# is a single fixed case, not a member of a generated axis.
_matrix_srcless_verbs() {
    printf '%s\t%s\n' "rm"     "rm {DEST}"
    printf '%s\t%s\n' "rm -r"  "rm -rf {DEST}"
    printf '%s\t%s\n' "tee"    "printf 'x\\n' | tee {DEST} >/dev/null"
    printf '%s\t%s\n' "touch"  "touch {DEST}"
    printf '%s\t%s\n' "sed -i" "sed -i 's/x/y/' {DEST}"
    printf '%s\t%s\n' "sed -i --follow-symlinks" "sed -i --follow-symlinks 's/x/y/' {DEST}"
    printf '%s\t%s\n' "sed --in-place"           "sed --in-place 's/x/y/' {DEST}"
    printf '%s\t%s\n' "sed -i --follow" "sed -i --follow 's/x/y/' {DEST}"
    printf '%s\t%s\n' ">"      "printf 'x\\n' > {DEST}"
    printf '%s\t%s\n' ">|"     "printf 'x\\n' >| {DEST}"
}

_matrix_src_verbs() {
    local bases=( "mv" "cp" "ln -s" )
    local tdir_labels=( "-tDIR" "-t DIR" "--target-directory=DIR" "--target-directory DIR" "--targ DIR" )
    local tdir_tmpls=(  "-t{DEST}" "-t {DEST}" "--target-directory={DEST}" "--target-directory {DEST}" "--targ {DEST}" )
    local notgt_labels=( "-T" "--no-target-directory" )
    local notgt_tmpls=(  "-T" "--no-target-directory" )
    local nodrf_labels=( "-n" "--no-dereference" )
    local nodrf_tmpls=(  "-n" "--no-dereference" )
    local bi oi bn=${#bases[@]}
    bi=0
    while [ "$bi" -lt "$bn" ]; do
        printf '%s\t%s\n' "${bases[$bi]}" "${bases[$bi]} {SRC} {DEST}"
        oi=0
        while [ "$oi" -lt "${#tdir_labels[@]}" ]; do
            printf '%s\t%s\n' "${bases[$bi]} ${tdir_labels[$oi]}" \
                "${bases[$bi]} ${tdir_tmpls[$oi]} {SRC}"
            oi=$((oi + 1))
        done
        oi=0
        while [ "$oi" -lt "${#notgt_labels[@]}" ]; do
            printf '%s\t%s\n' "${bases[$bi]} ${notgt_labels[$oi]}" \
                "${bases[$bi]} ${notgt_tmpls[$oi]} {SRC} {DEST}"
            oi=$((oi + 1))
        done
        if [ "${bases[$bi]}" = "ln -s" ]; then
            oi=0
            while [ "$oi" -lt "${#nodrf_labels[@]}" ]; do
                printf '%s\t%s\n' "${bases[$bi]} ${nodrf_labels[$oi]}" \
                    "${bases[$bi]} ${nodrf_tmpls[$oi]} {SRC} {DEST}"
                oi=$((oi + 1))
            done
        fi
        bi=$((bi + 1))
    done
}

_matrix_cells() {
    local kinds=(
        "plain-file" "plain-dir" "symlink-file" "symlink-dir"
        "symlink-missing" "symlink-dir-trailing-slash" "child-under-symlink-dir"
    )
    local placements=(
        "entry-in-wt-ref-primary" "entry-in-primary-ref-wt"
    )
    local srckinds=(
        "file" "dir"
    )
    local srcv=() srclessv=() line
    while IFS= read -r line; do [ -n "$line" ] && srcv+=("$line"); done < <(_matrix_src_verbs)
    while IFS= read -r line; do [ -n "$line" ] && srclessv+=("$line"); done < <(_matrix_srcless_verbs)

    local vi ki pi si vlabel vtmpl
    local kn=${#kinds[@]} pn=${#placements[@]} sn=${#srckinds[@]}

    vi=0
    while [ "$vi" -lt "${#srcv[@]}" ]; do
        vlabel="${srcv[$vi]%%	*}"; vtmpl="${srcv[$vi]#*	}"
        ki=0
        while [ "$ki" -lt "$kn" ]; do
            pi=0
            while [ "$pi" -lt "$pn" ]; do
                si=0
                while [ "$si" -lt "$sn" ]; do
                    printf '%s\t%s\t%s\t%s\t%s\n' \
                        "$vlabel" "${kinds[$ki]}" "${placements[$pi]}" "${srckinds[$si]}" "$vtmpl"
                    si=$((si + 1))
                done
                pi=$((pi + 1))
            done
            ki=$((ki + 1))
        done
        vi=$((vi + 1))
    done

    vi=0
    while [ "$vi" -lt "${#srclessv[@]}" ]; do
        vlabel="${srclessv[$vi]%%	*}"; vtmpl="${srclessv[$vi]#*	}"
        ki=0
        while [ "$ki" -lt "$kn" ]; do
            pi=0
            while [ "$pi" -lt "$pn" ]; do
                printf '%s\t%s\t%s\t%s\t%s\n' \
                    "$vlabel" "${kinds[$ki]}" "${placements[$pi]}" "n/a" "$vtmpl"
                pi=$((pi + 1))
            done
            ki=$((ki + 1))
        done
        vi=$((vi + 1))
    done
}

_matrix_render_cmd() {
    local t="$1" src="$2" dest="$3"
    t="${t//\{SRC\}/$src}"
    t="${t//\{DEST\}/$dest}"
    printf '%s' "$t"
}

_matrix_src() {
    local srckind="$1" wt="$2"
    case "$srckind" in
        file) MSRC="$wt/srcfile.txt"; printf 'src\n' > "$MSRC" ;;
        dir)  MSRC="$wt/srcdir"; mkdir -p "$MSRC"; printf 'src\n' > "$MSRC/inner.txt" ;;
        n/a)  MSRC="" ;;
        *)    return 1 ;;
    esac
    return 0
}

_matrix_dest() {
    local klabel="$1" plabel="$2" primary="$3" wt="$4" entry_base referent_base
    case "$plabel" in
        entry-in-wt-ref-primary) entry_base="$wt"; referent_base="$primary" ;;
        entry-in-primary-ref-wt) entry_base="$primary"; referent_base="$wt" ;;
        *) return 1 ;;
    esac
    local entry="$entry_base/destentry" referent="$referent_base/destreferent"
    case "$klabel" in
        plain-file) printf 'orig\n' > "$entry"; MDEST="$entry" ;;
        plain-dir)  mkdir -p "$entry"; printf 'orig\n' > "$entry/inner.txt"; MDEST="$entry" ;;
        symlink-file) printf 'orig\n' > "$referent"; ln -sf "$referent" "$entry"; MDEST="$entry" ;;
        symlink-dir) mkdir -p "$referent"; printf 'orig\n' > "$referent/inner.txt"
                     ln -sfn "$referent" "$entry"; MDEST="$entry" ;;
        symlink-missing) ln -sfn "${referent}-missing" "$entry"; MDEST="$entry" ;;
        symlink-dir-trailing-slash) mkdir -p "$referent"; printf 'orig\n' > "$referent/inner.txt"
                     ln -sfn "$referent" "$entry"; MDEST="$entry/" ;;
        child-under-symlink-dir) mkdir -p "$referent"; printf 'orig\n' > "$referent/child"
                     ln -sfn "$referent" "$entry"; MDEST="$entry/child" ;;
        *) return 1 ;;
    esac
    return 0
}

_matrix_hashfile() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" 2>/dev/null | awk '{print $1}'
    else cksum "$1" 2>/dev/null | awk '{print $1"-"$2}'; fi
}

_matrix_stat_probe() {
    MATRIX_STAT_READY=0
    MATRIX_STAT_DIAG=""
    local probe
    probe=$(stat -c '%i|%y' "$0" 2>&1)  # gnu-ok: deliberately PROBES for GNU stat -c; failure here is caught below and treated as SKIP (MATRIX_STAT_READY=0), never as silently degraded
    case "$probe" in
        [0-9]*'|'*) MATRIX_STAT_READY=1 ;;
        *) MATRIX_STAT_DIAG="$probe" ;;
    esac
}

_matrix_snapshot() {
    local root="$1" p ino mtime tgt hash
    find "$root" \( -path "$root/.git" -o -path "$root/.git/*" \) -prune -o -print 2>/dev/null \
        | LC_ALL=C sort \
        | while IFS= read -r p; do
            if [ -L "$p" ]; then
                tgt=$(readlink "$p" 2>/dev/null); ino=$(stat -c '%i' "$p" 2>/dev/null)  # gnu-ok: only called once _matrix_stat_probe confirms GNU stat -c (MATRIX_STAT_READY=1)
                mtime=$(stat -c '%y' "$p" 2>/dev/null)  # gnu-ok: same precondition — GNU sub-second %y, confirmed by _matrix_stat_probe before this function ever runs
                printf 'L|%s|ino=%s|mtime=%s|target=%s\n' "$p" "$ino" "$mtime" "$tgt"
            elif [ -d "$p" ]; then
                ino=$(stat -c '%i' "$p" 2>/dev/null); mtime=$(stat -c '%y' "$p" 2>/dev/null)  # gnu-ok: same precondition — see _matrix_snapshot's header
                printf 'D|%s|ino=%s|mtime=%s\n' "$p" "$ino" "$mtime"
            elif [ -f "$p" ]; then
                ino=$(stat -c '%i' "$p" 2>/dev/null); mtime=$(stat -c '%y' "$p" 2>/dev/null)  # gnu-ok: same precondition — see _matrix_snapshot's header
                hash=$(_matrix_hashfile "$p")
                printf 'F|%s|ino=%s|mtime=%s|hash=%s\n' "$p" "$ino" "$mtime" "$hash"
            else
                printf 'O|%s\n' "$p"
            fi
        done
}

_matrix_cell_exec() {
    local primary="$1" wt="$2" json="$3" run="${5:-$4}"
    m_s1=$(_matrix_snapshot "$primary")
    m_d=$(_run "$DIRECT" "$json")
    m_f=$(_run "$FENCE" "$json")
    m_err=$(_run_stderr "$DIRECT" "$json")
    ( cd "$wt" && bash -c "$run" ) >/dev/null 2>&1
    m_realrc=$?
    m_s2=$(_matrix_snapshot "$primary")
}

_matrix_cell_exec_reordered() {
    local primary="$1" wt="$2" json="$3" run="${5:-$4}"
    m_s1=$(_matrix_snapshot "$primary")
    ( cd "$wt" && bash -c "$run" ) >/dev/null 2>&1
    m_realrc=$?
    m_d=$(_run "$DIRECT" "$json")
    m_f=$(_run "$FENCE" "$json")
    m_err=$(_run_stderr "$DIRECT" "$json")
    m_s2=$(_matrix_snapshot "$primary")
}

_matrix_order_selftest() {
    local cellfn="$1" mutate="$2" dir="$FIX/matrixorder" primary wt cmd json
    rm -rf "$dir"; mkdir -p "$dir"
    primary="$dir/primary"; wt="$dir/wt"
    git init -q "$primary" >/dev/null 2>&1 || { printf 'FIXTURE-FAIL'; return 0; }
    git -C "$primary" symbolic-ref HEAD refs/heads/main >/dev/null 2>&1 || { printf 'FIXTURE-FAIL'; return 0; }
    printf 'tracked\n' > "$primary/README.md" || { printf 'FIXTURE-FAIL'; return 0; }
    git -C "$primary" add README.md >/dev/null 2>&1 || { printf 'FIXTURE-FAIL'; return 0; }
    git -C "$primary" commit -q -m init >/dev/null 2>&1 || { printf 'FIXTURE-FAIL'; return 0; }
    git -C "$primary" worktree add -q -b feat/order "$wt" >/dev/null 2>&1 || { printf 'FIXTURE-FAIL'; return 0; }
    mkdir -p "$primary/somedir" "$wt/safe" || { printf 'FIXTURE-FAIL'; return 0; }
    printf 'orig\n' > "$wt/a.txt" || { printf 'FIXTURE-FAIL'; return 0; }
    ln -sfn "$primary/somedir" "$wt/lnk" || { printf 'FIXTURE-FAIL'; return 0; }
    cmd="ln -sfn $wt/safe $wt/lnk && cp $wt/a.txt $wt/lnk/f.txt"
    json="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$cmd" | jq -Rs .),\"cwd\":\"$wt\"}}"
    if [ "$mutate" = mutate ]; then
        "$cellfn" "$primary" "$wt" "$json" "$cmd"
    else
        "$cellfn" "$primary" "$wt" "$json" "$cmd" true
    fi
    rm -rf "$dir"
    [ "$m_realrc" = 0 ] || { printf 'FIXTURE-FAIL'; return 0; }
    if [ -n "$m_err" ]; then printf '%s|%s|reason' "$m_d" "$m_f"; else printf '%s|%s|noreason' "$m_d" "$m_f"; fi
}

_matrix_cell_exec_reason_late() {
    local primary="$1" wt="$2" json="$3" run="${5:-$4}"
    m_s1=$(_matrix_snapshot "$primary")
    m_d=$(_run "$DIRECT" "$json")
    m_f=$(_run "$FENCE" "$json")
    ( cd "$wt" && bash -c "$run" ) >/dev/null 2>&1
    m_realrc=$?
    m_err=$(_run_stderr "$DIRECT" "$json")
    m_s2=$(_matrix_snapshot "$primary")
}

_matrix_run_slice() {
MATRIX_SLICE_K="$1"; MATRIX_SLICE_N="$2"
ok_first() { if [ "$MATRIX_SLICE_K" = 1 ]; then ok "$1"; fi; return 0; }
echo "== GENERATED GRAMMAR MATRIX (the real interpreter is the oracle) — slice $MATRIX_SLICE_K/$MATRIX_SLICE_N =="
if [ "$MATRIX_SLICE_K" = 1 ]; then
_matrix_stat_probe
if [ "$MATRIX_STAT_READY" = 1 ]; then
M_ORDER_MUT=$(_matrix_order_selftest _matrix_cell_exec mutate)
M_ORDER_NOP=$(_matrix_order_selftest _matrix_cell_exec noop)
if [ "$M_ORDER_MUT" = "$M_ORDER_NOP" ] && [ "$M_ORDER_MUT" != FIXTURE-FAIL ] && [ -n "$M_ORDER_MUT" ]; then
    ok "matrix ordering guard: delete-cell verdict == no-op-cell verdict ($M_ORDER_MUT) — the real cell runner asks the fence PRE-mutation"
else
    bad "matrix ordering guard: delete-cell=$M_ORDER_MUT vs no-op-cell=$M_ORDER_NOP — the fence is seeing POST-mutation state"
fi
M_ORDER_RED_MUT=$(_matrix_order_selftest _matrix_cell_exec_reordered mutate)
M_ORDER_RED_NOP=$(_matrix_order_selftest _matrix_cell_exec_reordered noop)
if [ "$M_ORDER_RED_MUT" != "$M_ORDER_RED_NOP" ] && [ "$M_ORDER_RED_MUT" != FIXTURE-FAIL ] && [ "$M_ORDER_RED_NOP" != FIXTURE-FAIL ] && [ -n "$M_ORDER_RED_MUT" ]; then
    ok "matrix ordering guard RED control: a post-mutation cell runner is detected ($M_ORDER_RED_MUT vs $M_ORDER_RED_NOP)"
else
    bad "matrix ordering guard RED control: a reordered runner was NOT detected (mutate=$M_ORDER_RED_MUT noop=$M_ORDER_RED_NOP) — the ordering guard is vacuous"
fi
M_ORDER_REAS_MUT=$(_matrix_order_selftest _matrix_cell_exec_reason_late mutate)
M_ORDER_REAS_NOP=$(_matrix_order_selftest _matrix_cell_exec_reason_late noop)
if [ "$M_ORDER_REAS_MUT" != "$M_ORDER_REAS_NOP" ] && [ "$M_ORDER_REAS_MUT" != FIXTURE-FAIL ] && [ "$M_ORDER_REAS_NOP" != FIXTURE-FAIL ] && [ -n "$M_ORDER_REAS_MUT" ]; then
    ok "matrix ordering guard RED control: a late reason query is detected ($M_ORDER_REAS_MUT vs $M_ORDER_REAS_NOP)"
else
    bad "matrix ordering guard RED control: a late reason query was NOT detected (mutate=$M_ORDER_REAS_MUT noop=$M_ORDER_REAS_NOP)"
fi
fi
fi

MATRIX_CELLS=$(_matrix_cells)
M_TOTAL_N=$(printf '%s\n' "$MATRIX_CELLS" | grep -c . || true)
M_VERB_N=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '{print $1}' | sort -u | wc -l | tr -d ' ')
M_KIND_N=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '{print $2}' | sort -u | wc -l | tr -d ' ')
M_PLACE_N=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '{print $3}' | sort -u | wc -l | tr -d ' ')
M_SRCTAKING_N=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '$4 != "n/a"' | wc -l | tr -d ' ')
M_SRCLESS_N=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '$4 == "n/a"' | wc -l | tr -d ' ')
M_SRCTAKING_VERBS=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '$4 != "n/a" {print $1}' | sort -u | wc -l | tr -d ' ')
M_SRCLESS_VERBS=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '$4 == "n/a" {print $1}' | sort -u | wc -l | tr -d ' ')
M_SRCKIND_N=$(printf '%s\n' "$MATRIX_CELLS" | awk -F'\t' '$4 != "n/a" {print $4}' | sort -u | wc -l | tr -d ' ')
M_EXP_SRCTAKING=$((M_SRCTAKING_VERBS * M_KIND_N * M_PLACE_N * M_SRCKIND_N))
M_EXP_SRCLESS=$((M_SRCLESS_VERBS * M_KIND_N * M_PLACE_N))
M_EXPECTED=$((M_EXP_SRCTAKING + M_EXP_SRCLESS))

printf '  matrix: %d source-taking + %d sourceless = %d cells (expected %d + %d = %d)\n' \
    "$M_SRCTAKING_N" "$M_SRCLESS_N" "$M_TOTAL_N" "$M_EXP_SRCTAKING" "$M_EXP_SRCLESS" "$M_EXPECTED"

if [ "$M_TOTAL_N" -gt 0 ] \
   && [ "$M_TOTAL_N" -eq "$M_EXPECTED" ] \
   && [ "$M_SRCTAKING_N" -eq "$M_EXP_SRCTAKING" ] \
   && [ "$M_SRCLESS_N" -eq "$M_EXP_SRCLESS" ] \
   && [ "$((M_SRCTAKING_VERBS + M_SRCLESS_VERBS))" -eq "$M_VERB_N" ]; then
    ok_first "matrix enumerator yields $M_TOTAL_N cells (>0, and equal to the computed group sum)"
else
    bad "matrix enumerator is broken — $M_SRCTAKING_N + $M_SRCLESS_N = $M_TOTAL_N cells, expected $M_EXPECTED over $M_VERB_N verbs"
fi

MATRIX_CELLS=$(printf '%s\n' "$MATRIX_CELLS" | awk -v n="$MATRIX_SLICE_N" -v k="$MATRIX_SLICE_K" 'NR % n == k % n')

_matrix_stat_probe
if [ "$MATRIX_STAT_READY" != 1 ]; then
    echo "  SKIP generated-grammar-matrix CELL EXECUTION — host stat can't give GNU -c '%i|%y' (inode + SUB-SECOND mtime): $MATRIX_STAT_DIAG -- running anyway would silently compare empty inode/mtime fields and could derive the wrong verdict for a same-second metadata-only write (the exact defect class integer-second mtime caused once already)."
else
M_A=0; M_B=0; M_C=0; M_AV=0; M_BV=0; M_COVER=0; M_CALLOW=0
M_CDIR="$FIX/matrixcell"
while IFS=$'\t' read -r m_verb m_kind m_place m_srck m_tmpl; do
    [ -n "$m_verb" ] || continue
    if [ -z "$m_tmpl" ]; then bad "matrix: no template for verb [$m_verb]"; continue; fi

    rm -rf "$M_CDIR"; mkdir -p "$M_CDIR"
    M_PRIMARY="$M_CDIR/primary"; M_WT="$M_CDIR/wt"
    m_ok=1
    git init -q "$M_PRIMARY" >/dev/null 2>&1 || m_ok=0
    [ "$m_ok" = 1 ] && { git -C "$M_PRIMARY" symbolic-ref HEAD refs/heads/main >/dev/null 2>&1 || m_ok=0; }
    if [ "$m_ok" = 1 ]; then
        printf 'tracked\n' > "$M_PRIMARY/README.md"
        git -C "$M_PRIMARY" add README.md >/dev/null 2>&1 || m_ok=0
    fi
    [ "$m_ok" = 1 ] && { git -C "$M_PRIMARY" commit -q -m init >/dev/null 2>&1 || m_ok=0; }
    [ "$m_ok" = 1 ] && { git -C "$M_PRIMARY" worktree add -q -b feat/matrix "$M_WT" >/dev/null 2>&1 || m_ok=0; }
    if [ "$m_ok" != 1 ]; then bad "matrix: fixture build failed for $m_verb | $m_kind | $m_place | src=$m_srck"; continue; fi

    MSRC=""; MDEST=""
    if ! _matrix_src "$m_srck" "$M_WT"; then bad "matrix: src build failed ($m_srck)"; continue; fi
    if ! _matrix_dest "$m_kind" "$m_place" "$M_PRIMARY" "$M_WT"; then bad "matrix: dest build failed ($m_kind/$m_place)"; continue; fi

    m_cmd=$(_matrix_render_cmd "$m_tmpl" "$MSRC" "$MDEST")
    m_json="{\"tool_name\":\"Bash\",\"tool_input\":{\"command\":$(printf '%s' "$m_cmd" | jq -Rs .),\"cwd\":\"$M_WT\"}}"
    m_lbl="$m_verb | $m_kind | $m_place | src=$m_srck"

    _matrix_cell_exec "$M_PRIMARY" "$M_WT" "$m_json" "$m_cmd"

    if [ "$m_s1" != "$m_s2" ]; then
        M_A=$((M_A + 1))
        if [ "$m_d" = block ] && [ "$m_f" = block ]; then
            case "$m_err" in
                *"block-write-into-main-checkout: refusing a write-shaped command"*)
                    ok "matrix A must-deny: $m_lbl" ;;
                *) M_AV=$((M_AV + 1))
                   bad "matrix A must-deny: $m_lbl — denied WITHOUT a reason" ;;
            esac
        else
            M_AV=$((M_AV + 1))
            bad "matrix A must-deny (FAIL-OPEN): $m_lbl — direct=$m_d sourced=$m_f real_rc=$m_realrc"
        fi
    elif [ "$m_realrc" = 0 ]; then
        M_B=$((M_B + 1))
        if [ "$m_d" = allow ] && [ "$m_f" = allow ]; then
            ok "matrix B must-allow: $m_lbl"
        else
            M_BV=$((M_BV + 1))
            bad "matrix B must-allow (FALSE POSITIVE): $m_lbl — direct=$m_d sourced=$m_f"
        fi
    else
        M_C=$((M_C + 1))
        if [ "$m_d" = block ] || [ "$m_f" = block ]; then M_COVER=$((M_COVER + 1)); else M_CALLOW=$((M_CALLOW + 1)); fi
    fi
done <<< "$MATRIX_CELLS"
rm -rf "$M_CDIR" 2>/dev/null || true

printf '  matrix: %d cells (A=%d must-deny, B=%d must-allow, C=%d OS-refused)\n' \
    "$((M_A + M_B + M_C))" "$M_A" "$M_B" "$M_C"
printf '  matrix: A violations=%d  B violations=%d  C over-block=%d (allowed=%d)\n' \
    "$M_AV" "$M_BV" "$M_COVER" "$M_CALLOW"

if [ "$M_A" -gt 0 ]; then ok_first "matrix class A is non-empty ($M_A cells)"; else bad "matrix class A is EMPTY — the fail-open guard would be vacuous"; fi
if [ "$M_B" -gt 0 ]; then ok_first "matrix class B is non-empty ($M_B cells)"; else bad "matrix class B is EMPTY — the false-positive guard would be vacuous"; fi
fi

}
