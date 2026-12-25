#!/usr/bin/env bash
# evidence: gcp-worker.sh renders a bootstrap that installs the pinned Node and claude, gh, and bwrap with an AppArmor profile that lets it create user namespaces, and a repeat nested up starts a stopped nested VM but refuses one without nested virtualization, against a fake gcloud; a second install-plugins.sh run keeps each marketplace's autoUpdate value when the claude CLI rewrites the entry without it.
# verify: fix
# mutate: scripts/machine-setup/install-plugins.sh::or $pre[.key] != null
# not-shown: a real GCP VM booting the startup script, and the real claude CLI, both replaced by local fakes (https://cloud.google.com/compute/docs/instances/startup-scripts/linux)
# not-shown: the upgrade-path, adopted-features, multi-accounts and over-install VM stages, which need a throwaway Linux guest over SSH (https://github.com/yotamleo-org/Himmel)
set -u
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
[ -f scripts/station-ops/gcp-worker.sh ] && [ -f scripts/machine-setup/install-plugins.sh ] || fail no-scripts

case_dir="$(mktemp -d "${TMPDIR:?}/ev-13171.XXXXXX")" || fail setup-scratch # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$case_dir"' EXIT
mkdir -p "$case_dir/bin" "$case_dir/home" "$case_dir/proj/.claude" || fail setup-dirs

cat >"$case_dir/bin/gcloud" <<'FAKE'
#!/usr/bin/env bash
echo "$*" >>"$FAKE_LOG"
case "$*" in
    *"instances describe"*"value(labels)"*) echo himmel-worker=proofing ;;
    *"instances describe"*enableNestedVirtualization*) echo "$FAKE_NESTED" ;;
    *"instances describe"*) echo TERMINATED ;;
esac
FAKE
cat >"$case_dir/bin/claude" <<'FAKE'
#!/usr/bin/env bash
[ "${1:-} ${2:-} ${3:-}" = "plugin marketplace add" ] || exit 0
f="$PWD/.claude/settings.local.json" n="${4##*/}"
case "$n" in kept|off|plain|mine) ;; *) exit 0 ;; esac
jq --arg n "$n" --arg r "$4" '.extraKnownMarketplaces[$n] = {source: {source: "github", repo: $r}}' "$f" >"$f.fake" && mv "$f.fake" "$f"
FAKE
chmod +x "$case_dir/bin/gcloud" "$case_dir/bin/claude" || fail setup-fakes

worker() {
    : >"$case_dir/gcloud.log"
    env -i PATH="$PATH" HOME="$case_dir/home" TMPDIR="$case_dir" GCLOUD="$case_dir/bin/gcloud" FAKE_LOG="$case_dir/gcloud.log" FAKE_NESTED="${nested:-}" \
        bash scripts/station-ops/gcp-worker.sh --project demo-proj --nested --machine n2-standard-8 "$@" >"$case_dir/out" 2>"$case_dir/err"
    rc=$?
}

worker --dry-run up
echo "1. dry-run up: exit $rc;"
[ "$rc" = 0 ] || fail "dry-run-exit-$rc"
node_major="$(tr -d '[:space:]v' <.nvmrc)"
apt="$(grep '^apt-get install ' "$case_dir/out")"
for want in "nodejs.org/dist/v$node_major." "claude-code-releases/" "sha256sum -c -" "  userns," "apparmor_parser -r /etc/apparmor.d/bwrap"; do
    if ! grep -qF -- "$want" "$case_dir/out"; then fail "bootstrap lacks: $want"; fi
    echo "   bootstrap has: $want;"
done
for pkg in bubblewrap gh; do
    case " $apt " in *" $pkg "*) echo "   apt installs $pkg;" ;; *) fail "apt does not install $pkg" ;; esac
done
case " $apt " in *" nodejs "*) fail "apt still installs the distro Node" ;; esac

nested=True worker up
echo "2. repeat nested up on a stopped nested VM: exit $rc, $(grep -c 'instances start' "$case_dir/gcloud.log") start, $(grep -c 'instances create' "$case_dir/gcloud.log") create;"
# shellcheck disable=SC2015
[ "$rc" = 0 ] && grep -q 'instances start' "$case_dir/gcloud.log" && ! grep -q 'instances create' "$case_dir/gcloud.log" || fail "repeat-nested-up-exit-$rc"
nested="" worker up
echo "   the same on a VM without nested virtualization: exit $rc, $(grep -c 'instances start' "$case_dir/gcloud.log") start;"
# shellcheck disable=SC2015
[ "$rc" = 2 ] && ! grep -q 'instances start' "$case_dir/gcloud.log" || fail "non-nested-up-exit-$rc"

settings="$case_dir/proj/.claude/settings.local.json"
cat >"$case_dir/template.json" <<'JSON'
{
  "enabledPlugins": {},
  "extraKnownMarketplaces": {
    "kept": { "source": { "source": "github", "repo": "a/kept" }, "autoUpdate": true },
    "off": { "source": { "source": "github", "repo": "a/off" }, "autoUpdate": true },
    "plain": { "source": { "source": "github", "repo": "a/plain" } },
    "mine": { "source": { "source": "github", "repo": "a/mine" } }
  }
}
JSON
echo '{"extraKnownMarketplaces": {"off": {"source": {"source": "github", "repo": "a/off"}, "autoUpdate": false}, "mine": {"source": {"source": "github", "repo": "a/mine"}, "autoUpdate": true}}}' >"$settings"
template="$case_dir/template.json"
installer="$PWD/scripts/machine-setup/install-plugins.sh"
values() { jq -r '.extraKnownMarketplaces | [.kept, .off, .plain, .mine] | map(if . == null then "absent" else .autoUpdate | tostring end) | join(" ")' "$settings"; }
for run in 1 2; do
    (cd "$case_dir/proj" && env -i PATH="$case_dir/bin:$PATH" HOME="$case_dir/home" TMPDIR="$case_dir" HIMMEL_PROVENANCE_DIR="$case_dir/provenance" \
        bash "$installer" --scope local --template "$template") >"$case_dir/out" 2>&1
    rc=$?
    echo "3. install $run: exit $rc, autoUpdate of kept, off, plain, mine: $(values);"
    [ "$rc" = 0 ] || fail "install-$run-exit-$rc"
    [ "$(values)" = "true false null true" ] || fail "install-$run-changed-autoupdate"
done

echo "EVIDENCE-CLAIM holds"
