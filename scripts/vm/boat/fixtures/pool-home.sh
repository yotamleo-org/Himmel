#!/usr/bin/env bash
# pool-home.sh — sourced by the pool's proof scripts: writes a made-up home's pool settings under the given directory.
pool_settings() { mkdir -p "$1/.himmel/state" && cat >"$1/.himmel/config.json"; }
pool_public() {
    printf "#!/usr/bin/env bash\n[ \"\$1\" != ls-remote ] || { cat %q; exit; }\nexec %q \"\$@\"\n" "$1/public" "$(command -v git)" >"$1/git" && chmod +x "$1/git"
}
pool_publishes() { printf '%s\tHEAD\n' "$(git -C "$2" rev-parse HEAD)" >"$1/public"; }
pool_barred() { mkdir -p "$1/.himmel/state" && echo "$2" >"$1/.himmel/state/never-boat"; }
