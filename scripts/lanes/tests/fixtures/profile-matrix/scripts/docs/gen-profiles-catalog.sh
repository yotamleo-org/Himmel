#!/usr/bin/env bash
# Fixture stand-in for the catalog generator: records that it ran and with what arguments.
printf '%s\n' "$*" >> "$(dirname "$0")/../../catalog-calls.log"
