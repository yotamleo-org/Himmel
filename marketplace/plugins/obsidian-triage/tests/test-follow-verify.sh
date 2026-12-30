#!/usr/bin/env bash
# Tests for follow-verify.mjs — claim extraction + gh-api
# resource evidence + claim verification. Pure/stubbed (ghFn/headFn
# injected); no live network. Cross-platform: bash on Linux/macOS/Git-Bash.
# Uses node (not bun) for CI.

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS_DIR="$(cd "$SCRIPT_DIR/../tools" && pwd)"
LIB="$TOOLS_DIR/lib/follow-verify.mjs"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

pass=0
fail=0
assert() {
    local desc="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "  PASS  $desc"; pass=$((pass+1))
    else
        echo "  FAIL  $desc"; echo "         expected: $expected"; echo "         actual:   $actual"; fail=$((fail+1))
    fi
}

node --check "$LIB" 2>/dev/null && s=ok || s=fail
assert "follow-verify.mjs parses" ok "$s"

lib_url="$(node -e 'console.log(require("url").pathToFileURL(process.argv[1]).href)' "$LIB")"

echo "Test 1: extractClaims"

cat > "$tmpdir/extract.mjs" <<EOF
import { extractClaims } from "$lib_url";
const bio = "building agent tools, github.com/x, 120k followers, course at maven.com/foo";
const sampleTweets = ["shipped repo bar today"];
const claims = extractClaims(bio, sampleTweets);
const kinds = new Set(claims.map(c => c.kind));
console.log("HAS_REPO=" + kinds.has("repo"));
console.log("HAS_FOLLOWERS=" + kinds.has("followers"));
console.log("HAS_COURSE=" + kinds.has("course"));
console.log("ALL_HAVE_TEXT=" + claims.every(c => typeof c.text === "string" && c.text.length > 0));
const followersClaim = claims.find(c => c.kind === "followers");
console.log("FOLLOWERS_TEXT=" + (followersClaim ? followersClaim.text : "MISSING"));
EOF
out1="$(node "$tmpdir/extract.mjs" 2>&1)"
grep -q 'HAS_REPO=true' <<<"$out1" && r=yes || r=no; assert "extractClaims: repo kind present" yes "$r"
grep -q 'HAS_FOLLOWERS=true' <<<"$out1" && r=yes || r=no; assert "extractClaims: followers kind present" yes "$r"
grep -q 'HAS_COURSE=true' <<<"$out1" && r=yes || r=no; assert "extractClaims: course kind present" yes "$r"
grep -q 'ALL_HAVE_TEXT=true' <<<"$out1" && r=yes || r=no; assert "extractClaims: every claim carries raw text" yes "$r"
grep -qi 'FOLLOWERS_TEXT=120k followers' <<<"$out1" && r=yes || r=no; assert "extractClaims: followers claim text captures '120k followers'" yes "$r"

echo "Test 2: resolveGithub + fetchRepos"

cat > "$tmpdir/repos.mjs" <<EOF
import { resolveGithub, fetchRepos } from "$lib_url";
const bio = "building agent tools, github.com/x, active";

const fixtureRepos = [
  { name: "foo", stargazers_count: 5, pushed_at: "2026-01-01T00:00:00Z", description: "a foo tool", topics: [] },
  { name: "bar", stargazers_count: 0, pushed_at: "2026-02-01T00:00:00Z", description: null, topics: [] },
  { name: "baz-agent", stargazers_count: 20, pushed_at: "2026-03-01T00:00:00Z", description: "an ai agent harness", topics: ["ai-agents"] },
];

function ghFn(args) {
  if (args[0] === "api" && args[1] === "users/x/repos?per_page=100") return fixtureRepos;
  throw new Error("unexpected ghFn call: " + JSON.stringify(args));
}

const resolved = resolveGithub(bio, { ghFn });
console.log("LOGIN=" + resolved.login);

const repos = fetchRepos(resolved.login, { ghFn });
console.log("REPO_COUNT=" + repos.repo_count);
console.log("TOTAL_STARS=" + repos.total_stars);
console.log("TOPICAL_HITS_GE1=" + (repos.topical_hits >= 1));
console.log("SAMPLE_DESC_LEN_GE1=" + (repos.sample_descriptions.length >= 1));
console.log("STATUS=" + repos.status);

const nullLogin = resolveGithub("no github mention here", { ghFn });
console.log("NULL_LOGIN=" + nullLogin.login);
EOF
out2="$(node "$tmpdir/repos.mjs" 2>&1)"
grep -q 'LOGIN=x' <<<"$out2" && r=yes || r=no; assert "resolveGithub: login extracted from bio" yes "$r"
grep -q 'REPO_COUNT=3' <<<"$out2" && r=yes || r=no; assert "fetchRepos: repo_count==3" yes "$r"
grep -q 'TOTAL_STARS=25' <<<"$out2" && r=yes || r=no; assert "fetchRepos: total_stars==25" yes "$r"
grep -q 'TOPICAL_HITS_GE1=true' <<<"$out2" && r=yes || r=no; assert "fetchRepos: topical_hits>=1" yes "$r"
grep -q 'SAMPLE_DESC_LEN_GE1=true' <<<"$out2" && r=yes || r=no; assert "fetchRepos: sample_descriptions.length>=1" yes "$r"
grep -q 'STATUS=ok' <<<"$out2" && r=yes || r=no; assert "fetchRepos: status==ok" yes "$r"
grep -q 'NULL_LOGIN=null' <<<"$out2" && r=yes || r=no; assert "resolveGithub: login null when no github.com mention" yes "$r"

echo "Test 3: verifyClaims law"

# Matching evidence verifies, conflicting evidence contradicts, missing evidence leaves
# the claim unverified: for every claim type, wherever the claim stands, and every way the
# evidence can come back.
cat > "$tmpdir/verify.mjs" <<EOF
import { extractClaims, verifyClaims } from "$lib_url";
const THROW = () => { throw new Error("unavailable"); };
const repo = (owner, stars) => ({ owner: owner && { login: owner }, stargazers_count: stars });
let bad = 0;
const url = "https://github.com/x/bar";
function law(name, kind, text, dossier, deps, want, stars) {
  for (const [place, claims] of [["bio", extractClaims(text, [])], ["tweet or resolved link", extractClaims("", [text])],
    ["resolved link and another tweet", extractClaims("building things", text.startsWith(url + " ") ? [url, text.slice(url.length + 1)] : ["", text])]]) {
    const asked = claims.find(c => c.kind === kind);
    const got = verifyClaims({ handle: "x", repos: { login: "x" }, account: {}, claims, ...dossier }, deps).find(c => c.kind === kind);
    if (!asked || got.text !== asked.text || got.status !== want || (stars !== undefined && got.stars !== stars)) {
      bad++;
      console.log("BROKEN " + name + ", from the " + place + ": wanted " + want + ", got " + JSON.stringify(got));
    }
  }
}

for (const login of ["x", "X", null]) {
  for (const [name, ghFn, match] of [
    ["same owner", () => repo("x", 7), true], ["same owner, other case", () => repo("X", 7), true],
    ["other owner", () => repo("stranger", 7), false],
    ["no owner", () => repo(null, 7), null], ["empty answer", () => null, null], ["error", THROW, null], ["no reader", undefined, null],
  ]) {
    const known = login === null ? null : match;
    const want = known === null ? "unverified" : known ? "verified" : "contradicted";
    law("repo, " + name + ", login " + login, "repo", url, { repos: { login } }, { ghFn }, want, want === "verified" ? 7 : undefined);
    for (const [text, near] of [["8 stars", true], ["7 stars", true], ["2 stars", false], ["900 stars", false]]) {
      law("stars " + text + ", " + name + ", login " + login, "stars", url + " " + text, { repos: { login } }, { ghFn },
        want !== "verified" ? "unverified" : near ? "verified" : "contradicted");
    }
  }
}
for (const [text, count] of [["96k stars", 96000], ["1.2m stars", 1200000], ["96,000 stars", 96000]]) {
  law(text + " against " + count, "stars", url + " " + text, {}, { ghFn: () => repo("x", count) }, "verified");
  law(text + " against a thousandth", "stars", url + " " + text, {}, { ghFn: () => repo("x", count / 1000) }, "contradicted");
}
law("a repo without an address", "repo", "my repo", {}, { ghFn: () => repo("x", 7) }, "unverified");
law("the repo that was named", "repo", url, {}, { ghFn: a => a.join(" ") === "api repos/x/bar" ? repo("x", 7) : null }, "verified");
law("stars with no repo named", "stars", "500 stars", {}, { ghFn: () => repo("x", 500) }, "unverified");

for (const [text, count] of [["1000 followers", 1000], ["5,000 followers", 5000], ["120k followers", 120000], ["1.2m followers", 1200000]]) {
  for (const [factor, near] of [[1, true], [0.9, true], [1.1, true], [0.5, false], [2, false], [100, false]]) {
    for (const source of ["A", "B", null]) {
      law(text + " against " + factor + " times that, source " + source, "followers", text, { account: { followers: Math.round(count * factor) } },
        { accountSource: source && { spike_result: source } }, source !== "A" ? "unverified" : near ? "verified" : "contradicted");
    }
  }
  law(text + ", count unknown", "followers", text, { account: { followers: null } }, { accountSource: { spike_result: "A" } }, "unverified");
}
for (const [actual, want] of [[1000, "verified"], [999, "contradicted"]]) {
  law("1150 followers against " + actual, "followers", "1150 followers", { account: { followers: actual } }, { accountSource: { spike_result: "A" } }, want);
}

for (const [answer, want] of [[200, "verified"], [204, "verified"], [299, "verified"], [404, "contradicted"], [410, "contradicted"],
  [199, "unverified"], [301, "unverified"], [403, "unverified"], [429, "unverified"], [500, "unverified"], [undefined, "unverified"], ["200", "unverified"]]) {
  for (const host of ["maven.com/foo", "udemy.com/foo", "gumroad.com/foo", "deeplearning.ai/foo"]) {
    law("course " + host + " answering " + answer, "course", "course at " + host, {}, { headFn: u => u === "https://" + host ? answer : 0 }, want);
  }
}
law("course, reader fails", "course", "maven.com/foo", {}, { headFn: THROW }, "unverified");
law("course, no reader", "course", "maven.com/foo", {}, {}, "unverified");
law("a role", "role", "founder of Foo", {}, { ghFn: () => repo("x", 7), headFn: () => 200, accountSource: { spike_result: "A" } }, "unverified");
console.log("BAD=" + bad);
EOF
out3="$(node "$tmpdir/verify.mjs" 2>&1)"
[ "$out3" = "BAD=0" ] || printf '%s\n' "$out3"
assert "verifyClaims: the evidence alone decides verified, contradicted or unverified" "BAD=0" "$(tail -n 1 <<<"$out3")"

echo "Test 4: extractClaims role-mention discipline"

cat > "$tmpdir/roles.mjs" <<EOF
import { extractClaims } from "$lib_url";
const bio = "founder of Foo, @alice building agent tooling";
const tweets = [
  "# Tweet by @bob",
  "shipped with @carol today, founder of Bar",
  "Foo now has 96k stars",
];
const claims = extractClaims(bio, tweets);
const roleTexts = claims.filter(c => c.kind === "role").map(c => c.text);
console.log("BIO_MENTION_ROLE=" + roleTexts.includes("@alice"));
console.log("TWEET_MENTION_BOB_ROLE=" + roleTexts.some(t => /@bob/i.test(t)));
console.log("TWEET_MENTION_CAROL_ROLE=" + roleTexts.some(t => /@carol/i.test(t)));
console.log("FOUNDER_BIO_ROLE=" + roleTexts.some(t => /founder of Foo/i.test(t)));
console.log("FOUNDER_TWEET_ROLE=" + roleTexts.some(t => /founder of Bar/i.test(t)));
console.log("NO_BYLINE_CLAIM=" + !claims.some(c => /@bob/i.test(c.text)));
const starClaim = claims.find(c => c.kind === "stars");
console.log("STARS_TEXT=" + (starClaim ? starClaim.text : "MISSING"));
EOF
out4="$(node "$tmpdir/roles.mjs" 2>&1)"
grep -q 'BIO_MENTION_ROLE=true' <<<"$out4" && r=yes || r=no; assert "extractClaims: @mention in bio yields a role claim" yes "$r"
grep -q 'TWEET_MENTION_BOB_ROLE=false' <<<"$out4" && r=yes || r=no; assert "extractClaims: @mention in tweet byline yields NO role claim" yes "$r"
grep -q 'TWEET_MENTION_CAROL_ROLE=false' <<<"$out4" && r=yes || r=no; assert "extractClaims: @mention in tweet body yields NO role claim" yes "$r"
grep -q 'FOUNDER_BIO_ROLE=true' <<<"$out4" && r=yes || r=no; assert "extractClaims: 'founder of' role kept from bio" yes "$r"
grep -q 'FOUNDER_TWEET_ROLE=true' <<<"$out4" && r=yes || r=no; assert "extractClaims: 'founder of' role kept from tweet" yes "$r"
grep -q 'NO_BYLINE_CLAIM=true' <<<"$out4" && r=yes || r=no; assert "extractClaims: '# Tweet by @handle' byline never produces a claim" yes "$r"
grep -qi 'STARS_TEXT=96k stars' <<<"$out4" && r=yes || r=no; assert "extractClaims: stars claim text captures '96k stars'" yes "$r"

echo "Test 5: resolveGithub handle-as-login fallback"

cat > "$tmpdir/resolve-fallback.mjs" <<EOF
import { resolveGithub } from "$lib_url";
function ghFnMatch(args) {
  if (args[0] === "api" && args[1] === "users/x") return { login: "x", twitter_username: "x" };
  throw new Error("unexpected ghFn call: " + JSON.stringify(args));
}
function ghFnMismatch(args) {
  if (args[0] === "api" && args[1] === "users/x") return { login: "x", twitter_username: "someoneelse" };
  throw new Error("unexpected ghFn call: " + JSON.stringify(args));
}
// bio names no github -> fallback tries handle-as-login, accepts on twitter_username match (@ stripped)
console.log("ACCEPT_LOGIN=" + resolveGithub("no github here", "@x", { ghFn: ghFnMatch }).login);
// ...and REJECTS when twitter_username points elsewhere
console.log("REJECT_LOGIN=" + resolveGithub("no github here", "x", { ghFn: ghFnMismatch }).login);
// bio WITH a github mention -> regex wins, fallback never consulted
console.log("DIRECT_LOGIN=" + resolveGithub("see github.com/realone", "x", { ghFn: ghFnMismatch }).login);
// backward-compat: 2nd arg is the opts object (no handle)
console.log("COMPAT_LOGIN=" + resolveGithub("github.com/x", { ghFn: ghFnMatch }).login);
console.log("COMPAT_NULL=" + resolveGithub("no github mention here", { ghFn: ghFnMatch }).login);
EOF
out5b="$(node "$tmpdir/resolve-fallback.mjs" 2>&1)"
grep -q 'ACCEPT_LOGIN=x' <<<"$out5b" && r=yes || r=no; assert "resolveGithub: handle-login fallback ACCEPTS on twitter_username match" yes "$r"
grep -q 'REJECT_LOGIN=null' <<<"$out5b" && r=yes || r=no; assert "resolveGithub: handle-login fallback REJECTS on twitter_username mismatch" yes "$r"
grep -q 'DIRECT_LOGIN=realone' <<<"$out5b" && r=yes || r=no; assert "resolveGithub: bio github mention wins over fallback" yes "$r"
grep -q 'COMPAT_LOGIN=x' <<<"$out5b" && r=yes || r=no; assert "resolveGithub: backward-compat 2-arg opts still extracts from bio" yes "$r"
grep -q 'COMPAT_NULL=null' <<<"$out5b" && r=yes || r=no; assert "resolveGithub: backward-compat 2-arg opts still returns null when no mention" yes "$r"

total=$((pass + fail))
echo ""
echo "Results: $pass / $total passed, $fail failed."
[ "$fail" -eq 0 ]
