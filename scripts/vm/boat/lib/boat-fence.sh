#!/usr/bin/env bash
# boat-fence.sh — the one list of paths that never leave the station for a boat sandbox (sourced).
# secret_path <path>: exit 0 when the path is fenced, 1 when it may be sent.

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
