#!/usr/bin/env bash
# scripts/lib/git-clean.sh — shared env-scrub helper for trust-path git calls
# git-env-ok: this file IS the scrub mechanism itself
# In a git hook GIT_INDEX_FILE can be real: docs/internals/enforcement.md, "Clearing git's own variables".
git_clean() {
    env -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES -u GIT_PREFIX \
        -u GIT_IMPLICIT_WORK_TREE -u GIT_GRAFT_FILE \
        -u GIT_REPLACE_REF_BASE -u GIT_SHALLOW_FILE -u GIT_CONFIG \
        -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT git "$@"
}

git_env_scrub() {
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE \
        GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
        GIT_IMPLICIT_WORK_TREE GIT_GRAFT_FILE \
        GIT_REPLACE_REF_BASE GIT_SHALLOW_FILE GIT_CONFIG \
        GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT
}
