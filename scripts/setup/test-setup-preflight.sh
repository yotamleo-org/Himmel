#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-setup-preflight.sh -- hermetic tests for the R6 preflight:
# ensure-tools.sh auto-install branches (SC7) + the setup.sh ordering invariant
# (git rev-parse for REPO_ROOT must run AFTER the [0/9] preflight, since the
# preflight may auto-install git).
set -u
here="$(cd "$(dirname "$0")" && pwd)"
ensure="$here/ensure-tools.sh"
setup_sh="$(cd "$here/.." && pwd)/setup.sh"
fails=0
check(){ [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
has(){ grep -q -F -- "$1" <<< "$2" && echo yes || echo no; }

# shellcheck source=ensure-tools.sh
# shellcheck disable=SC1091
. "$ensure"

td="$(mktemp -d)"

out=$( bash "$here/../setup-hooks.sh" --guardrail-mode global 2>&1 ); rc=$?
check "setup-hooks refuses the retired --guardrail-mode" "$rc $(has 'unknown arg: --guardrail-mode' "$out")" "2 yes"

out=$( PATH="$td/empty-nonexistent" ensure_tools git 2>&1 )
check "SC7 unknown-platform message" "$(has 'no supported package manager' "$out")" "yes"

stub="$td/ok-bin"; mkdir -p "$stub"
cat > "$stub/apt-get" <<EOF
#!/usr/bin/env bash
# fake apt-get: 'install -y <pkg>' drops a stub <pkg> into this bin dir.
if [ "\$1" = install ]; then
  shift; while [ "\$1" = "-y" ]; do shift; done
  for pkg in "\$@"; do printf '#!/usr/bin/env bash\necho stub-\$pkg\n' > "$stub/\$pkg"; chmod +x "$stub/\$pkg"; done
fi
exit 0
EOF
printf '#!/usr/bin/env bash\nexec "$@"\n' > "$stub/sudo"
chmod +x "$stub/apt-get" "$stub/sudo"
out=$( PATH="$stub:$PATH" ensure_tools git 2>&1 )
present=$( PATH="$stub:$PATH" command -v git >/dev/null 2>&1 && echo yes || echo no )
check "SC7 install-succeeds installs git" "$present" "yes"

fbin="$td/fail-bin"; mkdir -p "$fbin"
printf '#!/usr/bin/env bash\nexit 1\n' > "$fbin/apt-get"
chmod +x "$fbin/apt-get"
out=$( PATH="$fbin" ensure_tools git 2>&1 )
check "SC7 install-fails message" "$(has "'apt-get install git' failed" "$out")" "yes"

nbin="$td/nosudo-bin"; mkdir -p "$nbin"
: > "$nbin/apt-get"; chmod +x "$nbin/apt-get"
printf '#!/bin/sh\necho 1000\n' > "$nbin/id"; chmod +x "$nbin/id"
out=$( PATH="$nbin" ensure_tools git 2>&1 )
check "SC7 no-sudo message" "$(has 'no root/sudo' "$out")" "yes"

# installer (`curl -fsSL https://bun.sh/install` piped to bash), which lands the
bbin="$td/bun-ok"; mkdir -p "$bbin"
cat > "$bbin/curl" <<'EOF'
#!/usr/bin/env bash
# fake bun installer source: emit a script that drops bun into $HOME/.bun/bin.
cat <<'INSTALLER'
mkdir -p "$HOME/.bun/bin"
printf '#!/usr/bin/env bash\necho stub-bun\n' > "$HOME/.bun/bin/bun"
chmod +x "$HOME/.bun/bin/bun"
INSTALLER
EOF
chmod +x "$bbin/curl"
bhome="$td/bun-ok-home"; mkdir -p "$bhome"
out=$( HOME="$bhome" PATH="$bbin:$PATH" _ensure_install_bun 2>&1 )
present=$( [ -x "$bhome/.bun/bin/bun" ] && echo yes || echo no )
check "bun official-installer drops bun in ~/.bun/bin" "$present" "yes"

fbun="$td/bun-fail"; mkdir -p "$fbun"
printf '#!/usr/bin/env bash\nexit 1\n' > "$fbun/curl"; chmod +x "$fbun/curl"
fhome="$td/bun-fail-home"; mkdir -p "$fhome"
out=$( HOME="$fhome" PATH="$fbun:$PATH" _ensure_install_bun 2>&1 )
check "bun installer-fails leaves no bun" "$( [ -x "$fhome/.bun/bin/bun" ] && echo yes || echo no )" "no"
check "bun installer-fails manual hint" "$(has 'install bun manually' "$out")" "yes"

xbun="$td/bun-installerfail"; mkdir -p "$xbun"
printf '#!/usr/bin/env bash\necho exit 1\n' > "$xbun/curl"; chmod +x "$xbun/curl"
xhome="$td/bun-installerfail-home"; mkdir -p "$xhome"
out=$( HOME="$xhome" PATH="$xbun:$PATH" _ensure_install_bun 2>&1 )
check "bun installer-body-fails leaves no bun" "$( [ -x "$xhome/.bun/bin/bun" ] && echo yes || echo no )" "no"
check "bun installer-body-fails manual hint" "$(has 'install bun manually' "$out")" "yes"

out=$( HOME="$td/bun-nocurl-home" PATH="$td/empty-nonexistent" ensure_tools bun 2>&1 )
check "bun no-curl manual hint" "$(has 'needs curl' "$out")" "yes"

check "setup.sh adds ~/.bun/bin to PATH" "$(has 'HOME/.bun/bin' "$(cat "$setup_sh")")" "yes"

pf_line=$(grep -n '\[0/9\] Verifying foundational tools' "$setup_sh" | head -1 | cut -d: -f1)
# shellcheck disable=SC2016  # literal grep pattern -- no shell expansion wanted
rr_line=$(grep -n 'REPO_ROOT="\$(git rev-parse --show-toplevel)"' "$setup_sh" | head -1 | cut -d: -f1)
if [ -n "$pf_line" ] && [ -n "$rr_line" ] && [ "$rr_line" -gt "$pf_line" ]; then
  echo "ok - SC7 REPO_ROOT git rev-parse is after the [0/9] preflight (line $rr_line > $pf_line)"
else
  echo "FAIL - SC7 ordering: pf=$pf_line rr=$rr_line"; fails=$((fails+1))
fi

case "$(uname -s)" in
  MINGW*|MSYS*) echo "skip - setup.sh tool check rows: symlinked tools do not start here" ;;
  *)
    mk_path() {
      local dir="$1" os="$2" t left
      shift 2; left=" $* "
      mkdir -p "$dir/home"
      for t in bash dirname basename mkdir; do ln -s "$(command -v "$t")" "$dir/$t"; done
      for t in node npm bun python3 jq gh mktemp shfmt timeout gtimeout true; do
        case "$left" in *" $t "*) continue ;; esac
        printf '#!/bin/sh\nexit 0\n' > "$dir/$t"; chmod +x "$dir/$t"
      done
      printf '#!/bin/sh\nexit 1\n' > "$dir/git"
      printf '#!/bin/sh\necho 1000\n' > "$dir/id"
      printf '#!/bin/sh\necho %s\n' "$os" > "$dir/uname"
      chmod +x "$dir/git" "$dir/id" "$dir/uname"
    }
    run_setup() { HOME="$1/home" PATH="$1" "$1/bash" "$setup_sh" </dev/null 2>&1; }

    mk_path "$td/no-shfmt" Linux shfmt
    out=$(run_setup "$td/no-shfmt"); rc=$?
    check "setup without shfmt stops" "$rc" "1"
    check "setup without shfmt names it" "$(has 'missing required tools: shfmt' "$out")" "yes"
    check "setup without shfmt names the command" "$(has 'sudo apt-get install -y shfmt' "$out")" "yes"

    mk_path "$td/no-timeout" Linux timeout gtimeout
    out=$(run_setup "$td/no-timeout"); rc=$?
    check "setup without either time limit stops" "$rc" "1"
    check "setup without either names timeout" "$(has 'missing required tools: timeout' "$out")" "yes"
    check "setup without either names the command" "$(has 'sudo apt-get install -y coreutils' "$out")" "yes"

    mk_path "$td/gtimeout-only" Darwin timeout
    out=$(run_setup "$td/gtimeout-only")
    check "setup with only gtimeout passes the tool check" "$(has 'All foundational tools present' "$out")" "yes"

    mk_path "$td/all" Linux
    out=$(run_setup "$td/all")
    check "setup with both passes the tool check" "$(has 'All foundational tools present' "$out")" "yes"
    check "setup with both says nothing of shfmt" "$(has shfmt "$out")" "no"
    check "setup with both says nothing of timeout" "$(has timeout "$out")" "no"
    ;;
esac

big="HOME/.bun/bin"
pad="0123456789abcdef"
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do pad="$pad$pad"; done
big="${big}"$'\n'"${pad}"
check "has matches needle at start of >256KB input under pipefail" "$(has 'HOME/.bun/bin' "$big")" "yes"
check "has returns no when needle is absent" "$(has 'definitely-absent-needle-7875' "$big")" "no"

rm -rf "$td"
[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
