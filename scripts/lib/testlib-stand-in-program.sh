#!/usr/bin/env bash
stand_in_program() {
    if [ "$(uname -s)" = Darwin ]; then
        case "$1" in
            /*) ln -s "$1" "$2" ;;
            *) ln -s "$PWD/$1" "$2" ;;
        esac
    else
        cp "$1" "$2"
    fi
}
