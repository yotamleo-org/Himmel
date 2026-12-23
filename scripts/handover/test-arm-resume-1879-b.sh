#!/usr/bin/env bash
set -uo pipefail
export HEADED_ARM_CPUSLICE=off
cd "$(dirname "$0")" || exit 1
exec bash test-arm-resume.sh --only "1879-lapse"
