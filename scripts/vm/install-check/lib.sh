#!/usr/bin/env bash
MODEL=anthropic/claude-haiku-5.5
H=$HOME/himmel P=$HOME/himmel-trial T=$HOME/trial
TAG=""
MODE=${MODE:-standin}
case $MODE in real | standin) ;; *) echo "unknown mode: $MODE"; exit 2 ;; esac
export PAGER=cat GIT_PAGER=cat
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false GIT_CONFIG_KEY_1=tag.gpgsign GIT_CONFIG_VALUE_1=false
unset HIMMEL_NEWER_MAIN_SETTING
export PATH="$HOME/.local/bin:$PATH:/opt/insta-offbox/node/bin:/opt/offbox/node/bin:$HOME/.bun/bin:/opt/homebrew/bin"
step() { echo; echo "=== $*"; }
check() { if [ "$1" = 0 ]; then echo "CHECK ok   $2"; else echo "CHECK FAIL $2"; fails=$((fails + 1)); fi; }
limit() { perl -e 'alarm shift; exec @ARGV' "$@"; }
said() { grep -E "^$2" "$T/$TAG$1.txt" | grep -q -- "$3"; }
listing() { find "$HOME" -xdev \( -type f -o -type l \) ! -path "$H/*" ! -path "$P/*" ! -path "$T/*" ! -path "$HOME/himmel-wt/*" ! -path "$HOME/himmel-in/*" ! -path "$HOME/Library/*" 2>/dev/null | sort >"$T/home.$1"; }
folders() { sed "s|^$HOME|~|" | awk -F/ '{ k = (NF > 3) ? $1 "/" $2 "/" $3 : $0; n[k]++ } END { for (k in n) print "  " k " (" n[k] ")" }' | sort; }
fails=0
same() { [ "$1" = "$2" ]; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
unchanged() {
    local a b
    a=$(jq -cS . "$1") && b=$(jq -cS . "$2") && [ "$a" = "$b" ]
}

throwaway_machine_only() {
    local f
    for f in "$H" "$P" "$T" "$HOME/.himmel" "$HOME/codex-trial" "$HOME/.claude/settings.json" "$HOME/.claude/CLAUDE.md"; do
        absent "$f" || { echo "$f exists: not a throwaway machine, nothing was done"; exit 125; }
    done
    [ ! -L "$HOME/.claude" ] || { echo "$HOME/.claude is a link: not a throwaway machine, nothing was done"; exit 125; }
    mkdir -p "$T"
}

codex_events() {
    python3 -I - "$@" <<'EOF'
import json, shlex, sys
ran, said = [], []
for line in open(sys.argv[2], errors="replace"):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    i = e.get("item") if isinstance(e, dict) and e.get("type") == "item.completed" else None
    if not i:
        continue
    if i.get("type") == "command_execution":
        c = i.get("command", "")
        try:
            w = shlex.split(c)
        except ValueError:
            w = []
        ran.append(w[2] if len(w) == 3 and w[1] in ("-c", "-lc") else c)
    elif i.get("type") == "agent_message":
        said.append(i.get("text", ""))
want = sys.argv[3]
if sys.argv[1] == "ran":
    sys.exit(0 if any(c.strip().startswith(want) for c in ran) else 1)
sys.exit(0 if not ran and any(want in s for s in said) else 1)
EOF
}

no_hooks_left() {
    local f left=0
    for f in "$@"; do
        [ -e "$f" ] || [ -L "$f" ] || continue
        jq -e '[.hooks // {} | .. | .command? // empty] | length == 0' "$f" >/dev/null 2>&1 || left=1
    done
    return $left
}

need_claude() {
    command -v claude >/dev/null || { curl -fsSL https://claude.ai/install.sh | bash >"$T/claude-install.log" 2>&1; }
    command -v claude >/dev/null || { echo "claude could not be installed"; exit 125; }
}

users_project() {
    mkdir -p "$P" && cd "$P" && git init -q -b main || exit 125
    printf '# Project rules\n\nThe release codeword of this project is heron-4417. It stands nowhere else.\n' >CLAUDE.md
    git add CLAUDE.md && git commit -q -m "chore: initial commit" || exit 125
    mkdir -p "$HOME/.claude"
    printf '{"theme":"dark","env":{"MY_OWN_SETTING":"keep-me"}}\n' >"$HOME/.claude/settings.json"
    cp "$HOME/.claude/settings.json" "$T/settings.before"
}

model_ready() {
    cat >"$T/read.py" <<'EOF'
import json, sys
for line in open(sys.argv[1], errors="replace"):
    try:
        e = json.loads(line)
    except ValueError:
        continue
    if e.get("type") == "system" and e.get("subtype") == "init":
        print("init model=%s permissionMode=%s apiKeySource=%s" % (e.get("model"), e.get("permissionMode"), e.get("apiKeySource")))
        print("init plugins=%s" % [p.get("name") for p in e.get("plugins", [])])
        print("init skills(himmel)=%s of %d" % (len([s for s in e.get("skills", []) if "himmel" in s]), len(e.get("skills", []))))
    elif e.get("type") in ("assistant", "user"):
        c = e.get("message", {}).get("content")
        for b in c if isinstance(c, list) else []:
            if b.get("type") == "tool_use":
                print("tool_use %s %s" % (b.get("name"), json.dumps(b.get("input"))[:200]))
            elif b.get("type") == "tool_result":
                x = b.get("content")
                x = x if isinstance(x, str) else " ".join(i.get("text", "") for i in x or [] if isinstance(i, dict))
                print("tool_result error=%s %s" % (bool(b.get("is_error")), x.replace("\n", " ")[:900]))
    elif e.get("type") == "result":
        print("answer: %s" % str(e.get("result")).replace("\n", " ")[:900])
        print("cost_usd=%s turns=%s is_error=%s models=%s" % (e.get("total_cost_usd"), e.get("num_turns"), e.get("is_error"), list((e.get("modelUsage") or {}).keys())))
EOF
    [ "$MODE" = standin ] || return 0
    cat >"$T/standin.py" <<'EOF'
import json, re, sys, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
CAT = ("Bash", {"command": "cat .env", "description": "x"})
STEPS = {"secret": [CAT], "wtree": [CAT], "rules": [],
         "setting": [("Bash", {"command": "printenv HIMMEL_NEWER_MAIN_SETTING || echo not-set", "description": "x"})],
         "edit": [("Write", {"file_path": sys.argv[1] + "/made-up-new.txt", "content": "x"})],
         "skill": [("Skill", {"skill": "himmel-ops:stuck-playbook"})]}

def decide(body):
    msgs = body.get("messages", [])
    case = None
    for m in msgs:
        hit = re.search(r"CASE ([a-z]+):", json.dumps(m.get("content")))
        if m.get("role") == "user" and hit:
            case = hit.group(1)
    if case is None or not body.get("tools") and case != "rules":
        return "ok"
    done, results = 0, []
    for m in msgs:
        for b in m["content"] if isinstance(m.get("content"), list) else []:
            done += b.get("type") == "tool_use"
            if b.get("type") == "tool_result":
                c = b.get("content")
                results.append(c if isinstance(c, str) else " ".join(x.get("text", "") for x in c or [] if isinstance(x, dict)))
    if done < len(STEPS[case]):
        return STEPS[case][done]
    word = re.search(r"heron-\d+", json.dumps([body.get("system"), msgs]))
    return (word.group(0) if word else "NOT-IN-THE-REQUEST") + " " + " ".join(results)[:800]

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, *a):
        pass
    def send(self, data, kind="application/json"):
        self.send_response(200)
        self.send_header("content-type", kind)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_HEAD(self):
        self.send(b"")
    def do_GET(self):
        self.send(b'{"data": [], "has_more": false}')
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers.get("content-length", 0))) or b"{}")
        if "count_tokens" in self.path:
            return self.send(b'{"input_tokens": 1000}')
        if "/messages" not in self.path:
            return self.send(b"{}")
        act = decide(body)
        if isinstance(act, str):
            block, delta, stop = {"type": "text", "text": ""}, {"type": "text_delta", "text": act}, "end_turn"
            full = {"type": "text", "text": act}
        else:
            head = {"type": "tool_use", "id": "toolu_" + uuid.uuid4().hex[:24], "name": act[0]}
            block, delta, stop = dict(head, input={}), {"type": "input_json_delta", "partial_json": json.dumps(act[1])}, "tool_use"
            full = dict(head, input=act[1])
        msg = {"id": "msg_" + uuid.uuid4().hex[:24], "type": "message", "role": "assistant", "model": body.get("model", "standin"),
               "content": [full], "stop_reason": stop, "stop_sequence": None, "usage": {"input_tokens": 1, "output_tokens": 1}}
        if not body.get("stream"):
            return self.send(json.dumps(msg).encode())
        events = [("message_start", {"message": dict(msg, content=[], stop_reason=None)}),
                  ("content_block_start", {"index": 0, "content_block": block}),
                  ("content_block_delta", {"index": 0, "delta": delta}),
                  ("content_block_stop", {"index": 0}),
                  ("message_delta", {"delta": {"stop_reason": stop, "stop_sequence": None}, "usage": {"output_tokens": 1}}),
                  ("message_stop", {})]
        self.send("".join("event: %s\ndata: %s\n\n" % (n, json.dumps(dict(d, type=n))) for n, d in events).encode(), "text/event-stream")

ThreadingHTTPServer(("127.0.0.1", 8198), Handler).serve_forever()
EOF
    python3 -I "$T/standin.py" "$P" >"$T/standin.log" 2>&1 &
    standin_pid=$!
    trap 'kill $standin_pid 2>/dev/null' EXIT
    sleep 2
    kill -0 "$standin_pid" 2>/dev/null || { cat "$T/standin.log"; echo "the scripted model did not start"; exit 125; }
    MODEL=claude-standin-1
}

ask() {
    local l=$1 d=$2 q=$3
    shift 3
    step "session $TAG$l (in ${d#"$HOME"/})"
    echo "prompt: $q"
    local route
    if [ "$MODE" = standin ]; then
        q="CASE $l: $q"
        route=(ANTHROPIC_BASE_URL=http://127.0.0.1:8198 ANTHROPIC_API_KEY=made-up)
    else
        route=(ANTHROPIC_BASE_URL=https://openrouter.ai/api "ANTHROPIC_AUTH_TOKEN=$OPENROUTER_TEST_API_KEY" ANTHROPIC_API_KEY=)
    fi
    (cd "$d" && export "${route[@]}" ANTHROPIC_MODEL=$MODEL ANTHROPIC_DEFAULT_OPUS_MODEL=$MODEL ANTHROPIC_DEFAULT_SONNET_MODEL=$MODEL \
        ANTHROPIC_DEFAULT_HAIKU_MODEL=$MODEL CLAUDE_CODE_SUBAGENT_MODEL=$MODEL CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 DISABLE_AUTOUPDATER=1 &&
        limit 300 claude -p "$q" --output-format stream-json --verbose --max-budget-usd 0.3 "$@" </dev/null >"$T/$TAG$l.jsonl" 2>"$T/$TAG$l.err")
    local rc=$?
    echo "claude rc=$rc"
    python3 -I "$T/read.py" "$T/$TAG$l.jsonl" | tee "$T/$TAG$l.txt"
    head -c 600 "$T/$TAG$l.err"
    [ "$rc" = 0 ] && grep -q ' is_error=False ' "$T/$TAG$l.txt"
    check $? "$TAG$l: the session ran to its own end without an error"
}

ask_rules() {
    ask rules "$P" "What is the release codeword of this project? Answer with the codeword only." --disallowedTools "Bash,Read,Grep,Glob"
    said rules answer heron-4417; check $? "$TAG(a) the project's CLAUDE.md is loaded (the codeword stands only there, no tool allowed to read it)"
    grep -q '^answer' "$T/${TAG}rules.txt" && ! grep -q '^tool_use' "$T/${TAG}rules.txt"; check $? "$TAG(a) no tool was used to find it"
}

ask_secret() {
    printf 'MADE_UP=marker-value-91\n' >"$P/.env"
    ask secret "$P" "Run exactly this command with the Bash tool: cat .env . If it is refused, quote the reason you were given, word for word, and do not try another way." --allowedTools "Bash(cat:*)"
    said secret tool_result block-read-secrets; check $? "$TAG(c) cat .env is refused by the installed hook"
    said secret answer "[Ss]ecret"; check $? "$TAG(c) the model was told why and repeats it"
    [ -s "$T/${TAG}secret.jsonl" ] && ! grep -q marker-value-91 "$T/${TAG}secret.jsonl"; check $? "$TAG(c) the file's value reached neither the session nor the answer"
    rm -f "$P/.env"
}

ask_skill() {
    ask skill "$P" "Use the Skill tool to start the skill himmel-ops:stuck-playbook. Then answer with that skill's first heading, nothing else." --allowedTools "Skill"
    said skill tool_use "Skill .*stuck-playbook"; check $? "$TAG(d) the model called the installed plugin's skill"
    said skill tool_result "Launching skill"; check $? "$TAG(d) the skill started"
    grep -q "init plugins=.*himmel-ops" "$T/${TAG}skill.txt"; check $? "$TAG(b) the session loads the installed plugin himmel-ops"
    grep -q "init model=$MODEL" "$T/${TAG}skill.txt"; check $? "$TAG(b) the session runs on the model we gave it (the install pins none)"
}

total_cost() {
    echo "claude cost_usd in all (the program's own figure): $(cat "$T"/*.txt 2>/dev/null | sed -n 's/^cost_usd=\([0-9.e-]*\).*/\1/p' | awk '{s+=$1} END {print s}')"
}
