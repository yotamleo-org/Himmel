#!/usr/bin/env bash
# doctor-statechart-checks.sh — sourced by himmel-doctor.sh: C147 the pinned Pele statechart renderer is installed under site/node_modules, C153 the TLA+ model registry still matches the code and the state repo.

statechart_check_models() {
    local id=C153-model-registry script="$REPO_ROOT/scripts/qa/qa-model-replay.mjs" out counts
    if ! command -v node >/dev/null 2>&1 || [ ! -f "$script" ]; then
        emit INFO "$id" "the model registry was not checked: node or qa-model-replay.mjs is missing"
        return
    fi
    out=$(node "$script" audit 2>&1) || :
    if printf '%s\n' "$out" | grep -q '^qa-model-replay: 0 model files, '; then
        emit INFO "$id" "the TLA+ models are not kept in this state folder, so the registry was not checked"
        return
    fi
    counts=$(printf '%s\n' "$out" | sed -n 's/^qa-model-replay: [0-9]* model files, //p')
    case "$counts" in
        "") emit INFO "$id" "the model registry was not checked: $(printf '%s\n' "$out" | tail -n 1)" ;;
        "0 unregistered, 0 missing, 0 stale") emit OK "$id" "every model is registered and was last matched to the code as it is" ;;
        "0 unregistered, 0 missing, "*) emit INFO "$id" "TLA+ models: ${counts##*, } (not yet re-matched: the code moved since the model was last matched to it)" ;;
        *) emit WARN "$id" "TLA+ models: $counts (stale: the code moved since the model was last matched to it)" "run: node $script audit, then re-read each stale model against its code and run sync" ;;
    esac
}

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
