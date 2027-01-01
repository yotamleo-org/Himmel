#!/usr/bin/env bash
# late_mkdir DIR NAME late|once: a mkdir for two callers who claim a folder called NAME at the same moment.
# late lets both win, like uutils mkdir; once lets one win.
late_mkdir() {
    local real
    real=$(type -P mkdir) && "$real" -p "$1" || return 1
    cat > "$1/mkdir" <<STAND_IN
#!/usr/bin/env bash
[ "\$#" = 1 ] && [ "\${1##*/}" = '$2' ] || exec '$real' "\$@"
[ ! -e "\$1" ] || exit 1
: > '$1/looked.'"\$\$"
for _ in \$(seq 100); do
    set -- "\$1" '$1'/looked.*
    [ "\$#" -lt 3 ] || break
    sleep 0.1
done
[ '$3' = late ] || exec python3 -I -c 'import os, sys; os.mkdir(sys.argv[1])' "\$1" 2>/dev/null
exec '$real' -p "\$1"
STAND_IN
    chmod +x "$1/mkdir"
}
