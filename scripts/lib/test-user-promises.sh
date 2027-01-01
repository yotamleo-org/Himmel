#!/usr/bin/env bash
# Promise: a user can create, list, edit and remove their own promises through a CLI that stores them as deterministic JSON and refuses a malformed store, a bad record or a missing id.
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
bash js-tests-end.sh -- node --test tests/user-promises.test.mjs
