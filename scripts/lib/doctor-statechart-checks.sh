#!/usr/bin/env bash
# doctor-statechart-checks.sh — sourced by himmel-doctor.sh: C147 the pinned Pele statechart renderer is installed under site/node_modules.

statechart_check_renderer() {
    local id=C147-statechart-renderer site="${HIMMEL_SITE_DIR:-$REPO_ROOT/site}" fix="run: bash scripts/machine-setup/setup-statechart.sh --install"
    # shellcheck source=statechart-renderer.sh
    # shellcheck disable=SC1091
    . "$REPO_ROOT/scripts/lib/statechart-renderer.sh"
    statechart_pele_state "$site"
    case "$PELE_STATE" in
        ok) emit OK "$id" "Pele $PELE_INSTALLED is installed and matches the pin in site/package.json" ;;
        missing) emit WARN "$id" "the Pele statechart renderer ($PELE_PINNED pinned in site/package.json) is not installed: statecharts cannot render" "$fix" ;;
        mismatch) emit WARN "$id" "Pele $PELE_INSTALLED is installed but site/package.json pins $PELE_PINNED" "$fix" ;;
        *) emit INFO "$id" "site/package.json pins no Pele: the renderer was not checked" ;;
    esac
}
