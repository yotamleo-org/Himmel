#!/usr/bin/env bash
# record-launch.sh <session> <mode> <source> <autocompact>
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../../lib/chief-context.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/chief-context.sh"

if [ "$#" -ne 4 ]; then
    echo "record-launch: usage: record-launch.sh <session> <mode> <source> <autocompact>" >&2
    exit 0
fi

if ! chief_context_write_record "$1" "$2" "$3" "$4"; then
    echo "record-launch: WARN launch record NOT written under ${CHIEF_CONTEXT_RECORD_DIR:-<no cache dir>} (this chief's launch context will read as unknown)" >&2
fi
exit 0
