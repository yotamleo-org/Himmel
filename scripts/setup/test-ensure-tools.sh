#!/usr/bin/env bash
# shellcheck disable=SC2015
# test-ensure-tools.sh -- hermetic tests for the package-manager CANDIDATE
# PROBE in scripts/setup/ensure-tools.sh.
#
# The defect this suite pins, measured wet on Ubuntu 24.04 noble: ensure-tools
# printed "no known apt-get package for 'gh' -- install it manually." on a
# guest where `apt-cache policy gh` reports Candidate: 2.45.0-1ubuntu0.3 and
# `apt-get install -y gh` succeeds in a second. Two separate claims are tested:
# gh IS offered through the manager when the manager has it, and the fallback
# message never asserts a package does not exist without having ASKED.
#
# Hermetic: every case runs against a fixture PATH holding stub
# apt-cache/apt-get/dnf/brew plus symlinks to the handful of real utilities the
# script needs -- nothing is installed on the host, and `command -v gh` is
# genuinely false inside a fixture even on a station where gh is installed.
#
# Platform guard: POSIX bash 3.2+; /bin/sh stubs and coreutils host tools.
#
# Usage: bash scripts/setup/test-ensure-tools.sh
set -u

here="$(cd "$(dirname "$0")" && pwd)"
ensure="$here/ensure-tools.sh"
fails=0

check() { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails + 1)); }; }
has()   { grep -Fq -- "$1" <<<"$2" && echo yes || echo no; }

td="$(mktemp -d "${TMPDIR:-/tmp}/ensure-tools-test.XXXXXX")" || { echo "FAIL - cannot create a temp dir"; exit 1; }
cleanup() { [ -n "${td:-}" ] && [ -d "$td" ] && chmod -R u+w "$td" 2>/dev/null; rm -rf -- "$td"; }
trap cleanup EXIT
# shellcheck disable=SC2034
RED_CONTROL_TMPDIR="$td"

# shellcheck source=ensure-tools.sh
# shellcheck disable=SC1091
. "$ensure"
# shellcheck source=../lib/red-control.sh
# shellcheck disable=SC1091
. "$here/../lib/red-control.sh"
# shellcheck source=../lib/host-caps.sh
# shellcheck disable=SC1091
. "$here/../lib/host-caps.sh"

HOST_ISOLATED_BASH=0; host_isolated_bash_boots && HOST_ISOLATED_BASH=1

mk_fixture() {
    local fx="$1" u p
    mkdir -p "$fx/bin"
    for u in awk grep sed tail head cat mktemp chmod mkdir env bash; do
        if p="$(command -v "$u" 2>/dev/null)"; then ln -sf "$p" "$fx/bin/$u"; fi
    done
    printf '#!/bin/sh\necho 0\n' > "$fx/bin/id"
    chmod +x "$fx/bin/id"
    : > "$fx/calls"
}

mk_apt_cache() {
    local fx="$1" cand="$2" rc="${3:-0}"
    cat > "$fx/bin/apt-cache" <<STUB
#!/bin/sh
echo "apt-cache \$*" >> "$fx/calls"
if [ "\$1" = policy ]; then
  printf '%s:\n  Installed: (none)\n  Candidate: $cand\n' "\$2"
fi
exit $rc
STUB
    chmod +x "$fx/bin/apt-cache"
}

mk_apt_cache_localized() {
    local fx="$1" cand="$2"
    cat > "$fx/bin/apt-cache" <<STUB
#!/bin/sh
echo "apt-cache \$*" >> "$fx/calls"
loc="\${LC_ALL:-\${LC_MESSAGES:-\${LANG:-}}}"
case "\$loc" in
  ""|C|C.*|POSIX) label="Candidate:" ;;
  *)              label="Kandidat:" ;;
esac
if [ "\$1" = policy ]; then
  printf '%s:\n  Installed: (none)\n  %s $cand\n' "\$2" "\$label"
fi
exit 0
STUB
    chmod +x "$fx/bin/apt-cache"
}

mk_apt_get() {
    local fx="$1" rc="$2"
    cat > "$fx/bin/apt-get" <<STUB
#!/bin/sh
echo "apt-get \$*" >> "$fx/calls"
if [ "\$1" = install ]; then
  shift
  for a in "\$@"; do
    case "\$a" in -*) continue ;; esac
    printf '#!/bin/sh\necho stub-%s\n' "\$a" > "$fx/bin/\$a"
    chmod +x "$fx/bin/\$a"
  done
  exit $rc
fi
exit 0
STUB
    chmod +x "$fx/bin/apt-get"
}

mk_dnf() {
    local fx="$1" list_rc="$2"
    cat > "$fx/bin/dnf" <<STUB
#!/bin/sh
echo "dnf \$*" >> "$fx/calls"
for a in "\$@"; do
  if [ "\$a" = list ]; then exit $list_rc; fi
done
for a in "\$@"; do
  case "\$a" in -*|install) continue ;; esac
  printf '#!/bin/sh\necho stub-%s\n' "\$a" > "$fx/bin/\$a"
  chmod +x "$fx/bin/\$a"
done
exit 0
STUB
    chmod +x "$fx/bin/dnf"
}

mk_brew() {
    local fx="$1" info_rc="$2"
    cat > "$fx/bin/brew" <<STUB
#!/bin/sh
echo "brew \$*" >> "$fx/calls"
if [ "\$1" = info ]; then exit $info_rc; fi
if [ "\$1" = install ]; then
  shift
  for a in "\$@"; do
    printf '#!/bin/sh\necho stub-%s\n' "\$a" > "$fx/bin/\$a"
    chmod +x "$fx/bin/\$a"
  done
fi
exit 0
STUB
    chmod +x "$fx/bin/brew"
}

installed_in() { PATH="$1/bin" command -v "$2" >/dev/null 2>&1 && echo yes || echo no; }
count_calls()  { grep -c -- "$2" "$1/calls" 2>/dev/null || true; }

FALSE_CLAIM="no known apt-get package"

if [ "$HOST_ISOLATED_BASH" = 1 ]; then
fx="$td/c1"; mk_fixture "$fx"; mk_apt_cache "$fx" "2.45.0-1ubuntu0.3"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C1 gh installed when apt-get has a candidate" "$(installed_in "$fx" gh)" "yes"
check "C1 exactly one apt-get install call"          "$(count_calls "$fx" '^apt-get install')" "1"
check "C1 the manager was actually asked"            "$(count_calls "$fx" '^apt-cache policy gh')" "1"
check "C1 announces the install"                     "$(has "installing 'gh' via apt-get" "$out")" "yes"
check "C1 no false no-known-package claim"           "$(has "$FALSE_CLAIM" "$out")" "no"
else
    host_skip "C1 candidate-present install: a copied awk/bash cannot start in the isolated fixture bin on this host"
fi

fx="$td/c2"; mk_fixture "$fx"; mk_apt_cache "$fx" "(none)"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C2 gh NOT installed"                  "$(installed_in "$fx" gh)" "no"
check "C2 no install was attempted"          "$(count_calls "$fx" '^apt-get install')" "0"
check "C2 the manager was still asked"       "$(count_calls "$fx" '^apt-cache policy gh')" "1"
check "C2 says apt-get has no candidate"     "$(has "apt-get has no candidate for 'gh'" "$out")" "yes"
check "C2 names the official apt repo route" "$(has "cli.github.com" "$out")" "yes"
check "C2 names the release tarball"         "$(has "github.com/cli/cli/releases" "$out")" "yes"
check "C2 no false no-known-package claim"   "$(has "$FALSE_CLAIM" "$out")" "no"

fx="$td/c3"; mk_fixture "$fx"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C3 gh NOT installed"                "$(installed_in "$fx" gh)" "no"
check "C3 no install was attempted"        "$(count_calls "$fx" '^apt-get install')" "0"
check "C3 says it could not ask"           "$(has "cannot ask apt-get whether it has 'gh'" "$out")" "yes"
check "C3 names apt-cache as absent"       "$(has "(apt-cache not found)" "$out")" "yes"
check "C3 still names the install route"   "$(has "cli.github.com" "$out")" "yes"
check "C3 no false no-known-package claim" "$(has "$FALSE_CLAIM" "$out")" "no"

fx="$td/c3b"; mk_fixture "$fx"; mk_apt_cache "$fx" "2.45.0-1ubuntu0.3" 1; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C3b gh NOT installed"                    "$(installed_in "$fx" gh)" "no"
check "C3b no install was attempted"            "$(count_calls "$fx" '^apt-get install')" "0"
check "C3b says it could not ask"               "$(has "cannot ask apt-get whether it has 'gh'" "$out")" "yes"
check "C3b names apt-cache as having failed"    "$(has "(apt-cache failed)" "$out")" "yes"
check "C3b does NOT claim apt-cache is absent"  "$(has "(apt-cache not found)" "$out")" "no"
check "C3b does NOT claim a confirmed absence"  "$(has "apt-get has no candidate for 'gh'" "$out")" "no"
check "C3b still names the install route"       "$(has "cli.github.com" "$out")" "yes"
check "C3b no false no-known-package claim"     "$(has "$FALSE_CLAIM" "$out")" "no"

if [ "$HOST_ISOLATED_BASH" = 1 ]; then
fx="$td/c3c"; mk_fixture "$fx"; mk_apt_cache_localized "$fx" "2.45.0-1ubuntu0.3"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" LC_ALL=de_DE.UTF-8 LANG=de_DE.UTF-8 LANGUAGE=de_DE.UTF-8 ensure_tools gh 2>&1 )
check "C3c gh installed under a localized apt-cache" "$(installed_in "$fx" gh)" "yes"
check "C3c exactly one apt-get install call"          "$(count_calls "$fx" '^apt-get install')" "1"
check "C3c no false no-known-package claim"           "$(has "$FALSE_CLAIM" "$out")" "no"
check "C3c no false has-no-candidate claim"           "$(has "has no candidate for 'gh'" "$out")" "no"
else
    host_skip "C3c localized apt-cache: a copied awk/bash cannot start in the isolated fixture bin on this host"
fi

fx="$td/c4"; mk_fixture "$fx"; mk_apt_cache "$fx" "0.9.0-1"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools shellcheck 2>&1 )
check "C4 shellcheck installed"        "$(installed_in "$fx" shellcheck)" "yes"
check "C4 one apt-get install call"    "$(count_calls "$fx" '^apt-get install')" "1"
check "C4 mapped tools skip the probe" "$(count_calls "$fx" '^apt-cache')" "0"

fx="$td/c5"; mk_fixture "$fx"; mk_apt_get "$fx" 1
out=$( PATH="$fx/bin" ensure_tools gitleaks 2>&1 )
check "C5 gitleaks failure names the install failure" "$(has "'apt-get install gitleaks' failed" "$out")" "yes"
check "C5 gitleaks keeps its tarball hint"            "$(has "official release tarball" "$out")" "yes"

if [ "$HOST_ISOLATED_BASH" = 1 ]; then
fx="$td/c5b"; mk_fixture "$fx"; mk_apt_cache "$fx" "2.45.0-1ubuntu0.3"; mk_apt_get "$fx" 1
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C5b gh install failure is reported"  "$(has "'apt-get install gh' failed" "$out")" "yes"
check "C5b gh failure still names the route" "$(has "cli.github.com" "$out")" "yes"
else
    host_skip "C5b probed-tool install failure: a copied awk/bash cannot start in the isolated fixture bin on this host"
fi

fx="$td/c6"; mk_fixture "$fx"; mk_apt_cache "$fx" "20.19.0+dfsg-1"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools node 2>&1 )
check "C6 node NOT installed"              "$(installed_in "$fx" node)" "no"
check "C6 no probe for a bespoke tool"     "$(count_calls "$fx" '^apt-cache')" "0"
check "C6 no install for a bespoke tool"   "$(count_calls "$fx" '^apt-get install')" "0"
check "C6 says bespoke installer"          "$(has "deliberately left to a bespoke installer" "$out")" "yes"
check "C6 no false no-known-package claim" "$(has "$FALSE_CLAIM" "$out")" "no"

fx="$td/c6b"; mk_fixture "$fx"; mk_apt_cache "$fx" "9.2.0~ds1-1"; mk_apt_get "$fx" 0
out=$( PATH="$fx/bin" ensure_tools npm 2>&1 )
check "C6b npm NOT installed from apt"       "$(installed_in "$fx" npm)" "no"
check "C6b no install for npm"               "$(count_calls "$fx" '^apt-get install')" "0"
check "C6b says bespoke installer"           "$(has "deliberately left to a bespoke installer" "$out")" "yes"
check "C6b names the push-gate reason"       "$(has "npm audit signatures" "$out")" "yes"
check "C6b no false no-known-package claim"  "$(has "$FALSE_CLAIM" "$out")" "no"

fx="$td/c7"; mk_fixture "$fx"; mk_dnf "$fx" 0
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C7 dnf candidate present installs gh" "$(installed_in "$fx" gh)" "yes"
check "C7 dnf was asked"                     "$(count_calls "$fx" '^dnf list')" "1"

fx="$td/c8"; mk_fixture "$fx"; mk_dnf "$fx" 1
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C8 dnf no candidate does not install" "$(installed_in "$fx" gh)" "no"
check "C8 dnf reports the ambiguous wording" "$(has "dnf reported no installable candidate for 'gh' (a failed metadata refresh looks the same)" "$out")" "yes"
check "C8 no false no-known-package claim"   "$(has "$FALSE_CLAIM" "$out")" "no"

fx="$td/c8b"; mk_fixture "$fx"; mk_dnf "$fx" 1
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C8b does NOT assert dnf has no candidate" "$(has "dnf has no candidate for 'gh'" "$out")" "no"
check "C8b uses the ambiguity-aware wording"     "$(has "dnf reported no installable candidate for 'gh'" "$out")" "yes"
check "C8b still names the install route"        "$(has "cli.github.com" "$out")" "yes"
check "C8b no false no-known-package claim"      "$(has "$FALSE_CLAIM" "$out")" "no"

fx="$td/c9"; mk_fixture "$fx"; mk_brew "$fx" 0
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C9 brew formula present installs gh" "$(installed_in "$fx" gh)" "yes"
check "C9 brew was asked"                   "$(count_calls "$fx" '^brew info')" "1"

fx="$td/c10"; mk_fixture "$fx"
out=$( PATH="$fx/bin" ensure_tools gh 2>&1 )
check "C10 no-pm message"                   "$(has "no supported package manager" "$out")" "yes"
check "C10 no false no-known-package claim" "$(has "$FALSE_CLAIM" "$out")" "no"

mutant="$td/ensure-tools-mutant.sh"
sed 's/^_ensure_pm_candidate() {$/_ensure_pm_candidate() { return 1;/' "$ensure" > "$mutant"
if [ "$HOST_ISOLATED_BASH" != 1 ]; then
    host_skip "C1 RED control: a copied bash cannot start in the isolated fixture bin on this host"
elif ! grep -Fq '_ensure_pm_candidate() { return 1;' "$mutant"; then
    echo "FAIL - RED control broken: the mutation did not apply (has _ensure_pm_candidate been renamed?)"
    fails=$((fails + 1))
else
    fx="$td/rc"; mk_fixture "$fx"; mk_apt_cache "$fx" "2.45.0-1ubuntu0.3"; mk_apt_get "$fx" 0
    cat > "$fx/probe.sh" <<PROBE
#!/bin/sh
msg=\$(bash "$mutant" gh 2>&1)
inst=no; command -v gh >/dev/null 2>&1 && inst=yes
man=no
case "\$msg" in *"install it manually"*) man=yes ;; esac
echo "installed=\$inst manual=\$man"
PROBE
    chmod +x "$fx/probe.sh"
    red_control_run --env "PATH=$fx/bin" -- "$fx/bin/bash" "$fx/probe.sh"
    red_control_assert \
        --label "C1 probe-always-negative" \
        --observed     "$RED_CONTROL_OUT" \
        --expect-wrong "installed=no manual=yes" \
        --correct      "installed=yes manual=no" \
        --note "WITHOUT the candidate probe answering, gh is never offered and the adopter is told to install manually on a system whose manager HAS the package" \
        || fails=$((fails + 1))
fi

mk_uname() { printf '#!/bin/sh\necho %s\n' "$2" > "$1/bin/uname"; chmod +x "$1/bin/uname"; }
mk_true() { printf '#!/bin/sh\nexit 0\n' > "$1/bin/$2"; chmod +x "$1/bin/$2"; }
mk_brew() {
    printf '#!/bin/sh\necho "brew $*" >> "%s/calls"\n' "$1" > "$1/bin/brew"
    chmod +x "$1/bin/brew"
}

fx="$td/t1"; mk_fixture "$fx"; mk_uname "$fx" Darwin; mk_brew "$fx"; mk_true "$fx" true; mk_true "$fx" gtimeout
out=$( PATH="$fx/bin" ensure_tools timeout 2>&1 )
check "T1 only gtimeout: nothing to say"    "$out" ""
check "T1 only gtimeout: nothing installed" "$(count_calls "$fx" '^brew install')" "0"

fx="$td/t2"; mk_fixture "$fx"; mk_uname "$fx" Darwin; mk_brew "$fx"
out=$( PATH="$fx/bin" ensure_tools timeout shfmt 2>&1 )
check "T2 timeout comes from coreutils" "$(count_calls "$fx" '^brew install coreutils$')" "1"
check "T2 shfmt from shfmt"             "$(count_calls "$fx" '^brew install shfmt$')" "1"

fx="$td/t3"; mk_fixture "$fx"; mk_uname "$fx" Linux
out=$( PATH="$fx/bin" ensure_tools shfmt 2>&1 )
check "T3 no manager: names the Linux command" "$(has 'sudo apt-get install -y shfmt (Arch: sudo pacman -S shfmt)' "$out")" "yes"

fx="$td/t4"; mk_fixture "$fx"; mk_uname "$fx" Darwin
out=$( PATH="$fx/bin" ensure_tools timeout 2>&1 )
check "T4 no manager on a Mac: names the command" "$(has 'brew install coreutils' "$out")" "yes"

[ "$fails" -eq 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
