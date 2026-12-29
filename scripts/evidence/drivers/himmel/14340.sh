#!/usr/bin/env bash
# evidence: doctor C40 reports curl's own status, so a good reply from a qmd server that asks for no token is not reported as a dropped vector probe when the shell writes the sign-in line after curl has ended.
# verify: fix
# mutate: scripts/himmel-doctor.sh::body="$("$curl_bin"
set -u
# not-shown: a real qmd server, since a stand-in on the loopback answers the two requests
# not-shown: a server that asks for a token, and the order as it falls by chance, since the driver holds every sign-in line back to fix the order

doctor="$PWD/scripts/himmel-doctor.sh"
[ -f "$doctor" ] || { echo "setup: himmel-doctor.sh is absent"; exit 2; }
w="${TMPDIR:?}"
export HOME="$w/ev-home"
none=/dev/null
export DOCTOR_STATUS_JSON="$none"
mkdir -p "$HOME" || { echo "setup: no scratch home"; exit 2; }

exec 3< <(exec python3 -u - <<'PY'
import json
from http.server import BaseHTTPRequestHandler, HTTPServer


class Qmd(BaseHTTPRequestHandler):
    def do_POST(self):
        ask = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if ask["method"] == "initialize":
            result = {"serverInfo": {"name": "qmd"}, "instructions": ""}
        else:
            result = {"content": []}
        body = json.dumps({"jsonrpc": "2.0", "id": ask["id"], "result": result}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


server = HTTPServer(("127.0.0.1", 0), Qmd)
print(server.server_address[1])
server.serve_forever()
PY
)
server=$!
trap 'kill "$server" 2>/dev/null' EXIT
read -r -t 20 port <&3 || { echo "setup: the stand-in server did not start"; exit 2; }
export HIMMEL_DOCTOR_QMD_URL="http://127.0.0.1:$port/mcp"

late="$w/late.sh"
cat > "$late" <<'SH'
printf() {
    case "${1-}" in 'header = '*) sleep 0.2 ;; esac
    builtin printf "$@"
}
SH
export BASH_ENV="$late"

echo "== C40 with the real curl, a stand-in qmd server without a token, every sign-in line 0.2 s late"
bad=""
for i in 1 2 3; do
    line="$(bash "$doctor" --root "$PWD" --no-color --only C40 2>&1 | grep 'C40-qmd-vec' | head -n 1 | sed 's/ in [0-9][0-9]*s (http[^)]*)//')"
    echo "   run $i: ${line:-no C40 line}"
    case "$line" in OK*) ;; *) bad=1 ;; esac
done

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails: a good reply was not reported as served"
exit 1
