#!/usr/bin/env bash
# boat-fence.sh — the one list of paths that never leave the station for a boat sandbox (sourced).
# secret_path <path>: exit 0 when the path is fenced, 1 when it may be sent.
# session_files <root> <base commit | none> <NUL-separated list> [<folder that holds the copies>]: print the listed files that have the shape of a recorded session or cannot be read, except a file equal to the base commit; any other exit than 0 means they were not judged.

secret_path() {
    case "/$1" in
        */.aws/* | */.ssh/* | */.gnupg/* | */.docker/* | */.kube/* | */.config/gcloud/*) return 0 ;;
    esac
    case "${1##*/}" in
        .env.example) return 1 ;;
        *.env | .env.* | .envrc | .npmrc | .netrc | .pypirc | .git-credentials | *.local.json | id_rsa | id_ed25519 | *.pem | *.key) return 0 ;;
        credentials* | secrets.* | .pgpass | id_dsa | id_ecdsa | *.p12 | *.pfx) return 0 ;;
        .credentials.json | _netrc | adc.json | application_default_credentials.json | access_tokens.db) return 0 ;;
        terraform.tfstate | terraform.tfstate.backup | .ssh | .aws | .kube | .gnupg) return 0 ;;
    esac
    return 1
}
session_files() { python3 -I "${BASH_SOURCE[0]%/*}/session-shape.py" "$@"; }
recorded_session() { [ "$(python3 -I "${BASH_SOURCE[0]%/*}/session-shape.py" --one "$1" "$2" 2>/dev/null)" != clean ]; }
