#!/usr/bin/env bash
# evidence: The launcher's shell suite fails a part that registers no case, which it passed before, and splitting the launcher's test file loses none of its 227 case names.
# verify: fix
# mutate: scripts/api-lane/testlib-claude-api.mjs::export const T = guardAcceptedScratchDir(
# not-shown: the case bodies and the run times; the listing swaps each body for a no-op (https://nodejs.org/api/module.html#moduleregisterhooksoptions), and the suite runs over one-case fixture files with the real node
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -f scripts/api-lane/claude-api.test.mjs ] || fail "no launcher test file at this ref"
unset CLAUDE_API_TEST_PART
work="$(mktemp -d "${TMPDIR:?}/ev-13297.XXXXXX")" || fail "no scratch folder" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$work"' EXIT

cat >"$work/list-hook.mjs" <<'EOF'
import { registerHooks } from 'node:module';
const stub = `data:text/javascript,import { test as real } from 'node:test'; export const test = (name) => { real(name, () => {}); };`;
registerHooks({ resolve: (specifier, context, next) =>
  specifier === 'node:test' && !context.parentURL?.startsWith('data:') ? { url: stub, shortCircuit: true } : next(specifier, context) });
EOF

sums() { while IFS= read -r name; do printf '%s' "$name" | cksum; done | LC_ALL=C sort; }
list() {
    local f
    : >"$work/tap"
    for f in "$1"/claude-api*.test.mjs; do
        HOME="$work" node --import "$work/list-hook.mjs" --test-reporter=tap "$f" >>"$work/tap" 2>"$work/err" \
            || { cat "$work/err" >&2; return 1; }
    done
    sed -n 's/^ok [0-9]* - //p' "$work/tap" | sed 's/ # SKIP.*$//' | sums
}

cat >"$work/pinned.raw" <<'PINNED'
2666912858 61
3780319379 77
1974417293 77
1730392110 76
4057769134 82
1753264862 92
3315394199 104
868191224 112
1436740217 90
919636487 77
263287945 70
2112893588 120
713865272 107
1318376295 81
2836654202 80
248898833 77
277687497 113
2473832999 114
3447240951 72
3340959803 93
24096357 89
2502668009 64
2736810757 101
4189684527 73
2944483815 96
787121172 120
324230708 110
443233557 88
967802763 99
4144025766 98
4264750757 80
2720027682 85
2331849120 95
2198346129 104
4178211218 113
3052248866 126
1092107401 91
3473213701 109
3295923366 101
1288761693 56
1216390680 87
1911013756 104
2019931995 86
3205687892 97
1322124848 75
168197433 90
1331753123 91
4166958458 106
2817890613 73
2548392946 94
4252303728 90
1589030990 83
436412890 57
785485437 105
1185137038 106
4127739109 61
557509478 109
2318578280 83
3692061230 67
1347587868 43
2129130804 42
582730526 41
2170792690 46
2715456925 58
2466799408 80
2721263620 59
927013391 91
1236241838 114
2602805307 65
4280527391 106
1296888832 102
418766015 100
2316242256 72
2990211699 70
1683855715 69
858843672 68
1439767562 118
2321504752 76
3848574074 82
3012204639 116
2107379034 62
3693853584 97
173502551 100
1876204678 86
2261046533 84
1334661804 61
3873238836 67
2655105940 89
3868447876 125
3296918723 75
67298062 89
3115168465 83
2391767385 93
1707770451 46
1465813082 108
1364672110 108
4020053761 78
507512556 102
259673001 125
3567543040 92
3608220883 103
142644500 97
720456754 80
1062132318 66
2903137783 102
1389152873 82
333918123 72
284853043 66
2597014957 75
2771170892 80
742540784 71
2992954154 60
900448158 43
1437994481 137
1396691933 76
2168286644 78
3670544625 117
1504403923 70
2960009484 86
223463402 70
650930653 80
1541167885 57
1987475190 77
1291895380 53
3593109955 73
700863010 84
4043341190 93
4071889779 58
3858580473 67
2894524601 73
2498784928 107
3730796160 108
494748108 98
1280480186 33
2148001125 68
1346656865 85
1205998916 36
780826845 41
2529991951 61
3203293084 74
2952656381 84
1885998156 85
1280037235 93
1387755834 57
2105869746 85
832455715 92
114626471 106
672645947 112
1104473066 58
801431073 63
85347815 81
2267971720 40
2306925783 102
2346717359 102
2514549967 127
3951205332 121
2010332973 137
526465600 67
2139577910 139
1234685919 104
1004953746 86
298048187 110
2424311168 62
2558722346 106
2990197233 103
3260242745 94
1041511120 94
3052364538 100
2212666992 115
3644729468 82
2232187276 112
3670429301 56
1555082690 77
1290760170 105
2979660839 67
1673436136 86
1643453800 93
3647290699 121
1483773280 116
608957215 110
1940288579 117
2023516685 133
3499358956 67
3136241308 58
1185692276 69
593635060 61
439800716 93
3990524859 93
2518554379 100
2514330950 102
2907505709 129
2813611592 118
141950239 98
3884745977 98
3426754235 75
2096168029 79
3616009212 92
121199969 104
2035669033 94
3654262299 84
1091629144 86
4107998590 80
4244134545 79
1730739743 79
2148226381 84
4152161247 76
2864091241 88
3984028910 76
2126678352 120
1797813306 87
956394865 80
2461117227 111
3290198332 128
2136946400 128
1547121425 102
3613473212 85
1536189275 91
555436268 72
1539938954 116
1014051703 112
623011834 103
2080331626 100
549013180 112
1855769401 135
4112905855 88
1473267743 86
2311997574 83
PINNED
LC_ALL=C sort "$work/pinned.raw" >"$work/pinned"

echo "1. the case names the runner lists at this ref"
list scripts/api-lane >"$work/here" || fail "the runner could not list the cases"
echo "   listed: $(wc -l <"$work/here" | tr -d ' '), pinned from the unsplit file: $(wc -l <"$work/pinned" | tr -d ' ')"

echo "2. every pinned name is still listed, as many times as before"
lost="$(LC_ALL=C comm -23 "$work/pinned" "$work/here")"
[ -z "$lost" ] || { printf '%s\n' "$lost" | head -5; fail "case names are missing (listed as cksum of the name)"; }
echo "   missing: 0, added since: $(LC_ALL=C comm -13 "$work/pinned" "$work/here" | wc -l | tr -d ' ')"

echo "3. the same comparison on a copy with one case removed"
mkdir -p "$work/copy/scripts"
cp -R scripts/api-lane scripts/lib scripts/models "$work/copy/scripts/" || fail "no copy"
victim="test('a grant date that does not exist on the calendar is refused, not rolled over'"
file="$(grep -lF "$victim" "$work"/copy/scripts/api-lane/claude-api*.test.mjs)" || fail "the case to remove was not found"
awk -v start="$victim" 'index($0, start) == 1 { skip = 1 } !skip { print } skip && /^}\);$/ { skip = 0 }' "$file" >"$work/cut" || fail "cut failed"
cp "$work/cut" "$file"
list "$work/copy/scripts/api-lane" >"$work/there" || fail "the runner could not list the copy"
gone="$(LC_ALL=C comm -23 "$work/pinned" "$work/there")"
echo "   missing from the copy (cksum of the name): $gone"
[ "$gone" = "$(printf '%s\n' "a grant date that does not exist on the calendar is refused, not rolled over" | sums)" ] || fail "the removed case was not reported"
# This sum holds before and after and proves nothing about the claim; it is here because the verifier wants the Before run to open a changed runtime file (the reach rule in verify.py, scripts/evidence in https://github.com/yotamleo-org/Himmel )
echo "4. the fixed-sleep allowance of the launcher test files (the same on both sides)"
allow="$(awk -F': *' '/^ *"scripts\/api-lane\/claude-api[^"\/]*\.test\.mjs": *[0-9]+,?$/ { sum += $2 + 0 } END { print sum + 0 }' scripts/lint/landmines/.oxlintrc.json)"
echo "   allowance: $allow"
[ "$allow" = 7 ] || fail "the launcher test files' fixed-sleep allowance is $allow, not 7"

echo "5. the shell suite over fixture files, first each with one case, then one with none"
mkdir -p "$work/fx/scripts/api-lane" || fail "no fixture folder"
cp scripts/api-lane/test-claude-api.sh "$work/fx/scripts/api-lane/" || fail "no suite to copy"
for name in judge-call claude-api claude-api-ledger claude-api-routing claude-api-chain bulk-call gemini-api openai-api station-fallback shift-spend; do
    printf '%s\n' "import { test } from 'node:test';" "test('one case', () => {});" >"$work/fx/scripts/api-lane/$name.test.mjs"
done
suite() { HOME="$work" bash "$work/fx/scripts/api-lane/test-claude-api.sh" >"$work/suite.out" 2>&1; }
suite; rc=$?
echo "   every file with a case: exit $rc"
[ "$rc" -eq 0 ] || { tail -n 20 "$work/suite.out" >&2; fail "the suite failed on fixtures that all register a case"; }
: >"$work/fx/scripts/api-lane/openai-api.test.mjs"
suite; rc=$?
echo "   one file with no case: exit $rc"
[ "$rc" -ne 0 ] || fail "the suite passed with a part that registered no case"
grep -q '^FAIL: openai-api|.*registered no case' "$work/suite.out" || fail "the suite failed without naming the empty part"
echo "EVIDENCE-CLAIM holds"
