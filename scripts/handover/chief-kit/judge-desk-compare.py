#!/usr/bin/env python3
"""judge-desk-compare.py --bucket <dir> --since <iso> --desk-worktree <dir> [--chief <name>] [--projects <dir>]

The chief runs it (never the desk: it reads verdicts/). It compares each shadowed judge request with
the chief's action and is the one writer of <bucket>/judge-desk/compare.jsonl and compare.md. It reads
the queue, the desk ledger and replies, verdicts/ (through go-gate.sh go_pr_qids), <root>/.locks/go/
and the chief's and the desk's transcripts; it writes nothing else. The transcript reader, the command
parser and the ledger paths are judge-desk.sh's own, so the two cannot disagree about what a desk did.

One row per (pr, head), classed MATCH, MISSED, EXTRA, UNRAN, UNPAIRED, UNSEEN or TAINTED. The counted
rows are the non-replay MATCH, MISSED and EXTRA ones in the window. A replay row is MATCH only when the desk says
NO-GO and names one of the chief record's finding: files or its class:. A desk run with no GO or NO-GO
under a chief GO is listed as UNRAN. It also runs the Proof scans; --chief names the one recipient a
desk SendMessage may use (without it the recipient is not checked).

The window and the bucket. Each event is judged by its own time: a request, a chief dispatch, a desk
run, a tool call. A row counts only when its request is dated at or after --since; a Proof scan skips
only what is dated before it (an undated call is scanned). A transcript last written before --since is
not opened, since it cannot hold a later event. A chief session belongs to the bucket when it names
the bucket path whole; one that names it only another way (a shell variable, ~) is not read, so the
queue miss rate can undercount, and the report says so.

A desk run in the window whose transcript is gone could not be scanned: the report says so by path,
and it fails the scans, except on a MISSED row, which already fails the shadow.

Not read: the ticket mirror (a chief verdict quoted in a ticket comment is checked by hand).
It prints `COUNTED <n> NOGO <n> MISSED <n> EXTRA <n> STOP yes|no` over the counted rows.
Exit: 0 written; 1 a source cannot be read; 2 usage; 3 written, and a Proof scan failed.
"""
import argparse
import glob
import json
import os
import re
import statistics
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GO_GATE = os.path.join(HERE, '..', '..', 'lib', 'go-gate.sh')
PRICES = os.path.join(HERE, '..', '..', 'lanes', 'lib', 'model-prices.tsv')

# git-env-ok: the repo-redirecting GIT_* names are dropped here, before go-gate.sh runs git.
for _name in ('GIT_DIR', 'GIT_WORK_TREE', 'GIT_COMMON_DIR', 'GIT_INDEX_FILE', 'GIT_OBJECT_DIRECTORY', 'GIT_NAMESPACE'):
    os.environ.pop(_name, None)
os.environ['JUDGE_DESK_HERE'] = HERE
with open(os.path.join(HERE, 'judge-desk.sh'), encoding='utf-8') as _f:
    _src = _f.read().split("<<'PY'\n", 1)[1].split('\nCOMMANDS = {', 1)[0]
desk = {'__name__': 'judge_desk'}
exec(compile(_src, 'judge-desk.sh', 'exec'), desk)

VERDICTS = ('GO', 'NO-GO')
COUNTED = ('MATCH', 'MISSED', 'EXTRA')
GATED = ('go.sh', 'auto-go.sh', 'go-batch.sh', 'grant-round.sh', 'merge-on-green.sh', 'write-verdict.sh',
         'judge-call.sh', 'headed-arm-worker.sh')
READERS = {'cat', 'grep', 'rg', 'sed', 'awk', 'ls', 'git', 'head', 'tail', 'wc', 'find', 'test', 'echo', 'printf'}
NAME = r'[\w~+@%-]'
BEFORE = r'(?<![\w./~+@%-])'
ENDS = r'(?!%s|\.%s)' % (NAME, NAME)
QMD_VERB = re.compile(r'(?:qmd-bounded\.sh|qmd_bounded)\b[^;&|\n]*\b(?:query|search|vsearch|get|multi-get)\b')


def die(msg, rc=1):
    print('judge-desk-compare: ' + msg, file=sys.stderr)
    sys.exit(rc)


def read(path):
    with open(path, encoding='utf-8', errors='replace') as f:
        return f.read()


def jsonl(path):
    """The rows, line by line as judge-desk.sh's Transcript reads them, so the two stay in step."""
    out = []
    with open(path, encoding='utf-8', errors='replace') as f:
        for line in f:
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if isinstance(r, dict):
                out.append(r)
    return out


def when(text):
    try:
        return desk['parse_time'](text)
    except (AttributeError, TypeError, ValueError):
        return None


def minutes(a, b):
    return None if a is None or b is None else round((b - a) / 60, 1)


def prices():
    out = {}
    for line in read(PRICES).splitlines():
        cols = line.split('\t')
        if len(cols) > 1 and not line.startswith('#'):
            out[cols[0]] = float(cols[1])
    return out


def usd(cost_eq, model, table):
    """cost-eq is in input-token units, so it is priced at the model's input rate."""
    if cost_eq is None:
        return None
    rate = next((v for k, v in table.items() if model and model.startswith(k)), None)
    return None if rate is None else round(cost_eq * rate / 1e6, 4)


def transcript(path, since=None, until=None):
    """The transcript keeping only the tool calls made at or after since and up to until.
    A call with no readable time is kept, so nothing is dropped that cannot be placed."""
    try:
        tr = desk['Transcript'](path)
        rows = jsonl(path) if since is not None or until is not None else []
    except OSError as e:
        die('cannot read the transcript %s: %s' % (path, e))
    if since is None and until is None:
        return tr
    times = []
    for r in rows:
        msg = r.get('message') if isinstance(r.get('message'), dict) else {}
        if r.get('type') == 'assistant' and isinstance(msg.get('content'), list):
            times += [when(r.get('timestamp')) for b in msg['content']
                      if isinstance(b, dict) and b.get('type') == 'tool_use']
    tr.calls = [c for c, at in zip(tr.calls, times)
                if at is None or ((since is None or at >= since) and (until is None or at <= until))]
    return tr


def in_window(at, since, undated):
    return undated if at is None else at >= since


def model_of(path):
    m = re.search(r'"model":\s*"(claude-[a-z0-9.-]+)"', read(path))
    return m.group(1) if m else None


def after_verdict_heading(text):
    lines = [line.rstrip('\r') for line in text.splitlines()]
    for i, line in enumerate(lines):
        if line.strip() == '## Verdict':
            return [x for x in lines[i + 1:] if x.strip()]
    return []


def chief_records(bucket, pr, head):
    vdir = os.path.join(bucket, 'verdicts')
    r = subprocess.run(['bash', '-c', '. "$1" && go_pr_qids "$2" "$3" "$4"', '_', GO_GATE, vdir, str(pr), head],
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if r.returncode != 0:
        die('go_pr_qids failed for PR %d: %s' % (pr, (r.stdout + r.stderr).strip()))
    out = []
    for qid in r.stdout.split():
        if qid.startswith('c'):
            continue
        for path in sorted(glob.glob(os.path.join(vdir, qid, '*.md'))):
            text = read(path)
            body = after_verdict_heading(text)
            m = re.fullmatch(r'\*\*(GO|NO-GO)\*\* for head `([0-9a-f]{40})`\.?', body[0]) if body else None
            if not m or m.group(2) != head or re.search(r'(?m)^delta-(scope|from): ', text):
                continue
            vpr = re.search(r'(?m)^pr: (\d+)\s*$', text)
            if vpr and int(vpr.group(1)) != pr:
                continue
            at = re.search(r'(?m)^written-at: (\S+)', text)
            out.append({'path': path, 'sha256': desk['sha256_file'](path), 'verdict': m.group(1),
                        'noop': bool(re.search(r'(?m)^delta: no-op\s*$', text)),
                        'written_at': when(at.group(1)) if at else None,
                        'findings': re.findall(r'(?m)^finding: *(\S+)', text),
                        'classes': [c.strip() for x in re.findall(r'(?m)^class: *(.+)$', text) for c in x.split(',')]})
    return out


def chief_verdict(records):
    if any(r['verdict'] == 'NO-GO' for r in records):
        return 'NO-GO'
    if any(not r['noop'] for r in records):
        return 'GO'
    return 'no-op' if records else None


def judge_class(prompt):
    m = re.search(r'ROUTE: judge re-judge (trust|finding)', prompt)
    return m.group(1) if m else 'first'


def judged_head(prompt):
    """The head a generated brief rules on: its ROUTE line, else its write-verdict.sh line. None if neither."""
    m = (re.search(r'ROUTE: judge [a-z -]+ ([0-9a-f]{40})\b', prompt)
         or re.search(r'write-verdict\.sh \S+ (?:GO|NO-GO|<GO\|NO-GO>) ([0-9a-f]{40})\b', prompt))
    return m.group(1) if m else None


def dispatches(projects, skip_dir, registry, since):
    """Every chief judge dispatch since the desk start: (time, prompt, subagents dir or None, session file)."""
    out = []
    for path in glob.glob(os.path.join(projects, '*', '*.jsonl')):
        sess = os.path.basename(path)[:-len('.jsonl')]
        if os.path.dirname(path) == skip_dir or sess in registry or os.path.getmtime(path) < since:
            continue
        for r in jsonl(path):
            msg = r.get('message') if isinstance(r.get('message'), dict) else {}
            if r.get('type') != 'assistant' or not isinstance(msg.get('content'), list):
                continue
            at = when(r.get('timestamp'))
            if at is None or at < since:
                continue
            for b in msg['content']:
                if not isinstance(b, dict) or b.get('type') != 'tool_use' or not isinstance(b.get('input'), dict):
                    continue
                inp = b['input']
                if b.get('name') in ('Agent', 'Task') and inp.get('subagent_type') in ('judge', 'judge-ro'):
                    out.append((at, str(inp.get('prompt', '')), os.path.join(path[:-len('.jsonl')], 'subagents'), path))
                elif b.get('name') == 'Bash' and 'judge-call.sh' in desk['command_heads'](inp.get('command', '')):
                    out.append((at, inp.get('command', ''), None, path))
    return sorted(out, key=lambda x: x[0])


def chief_run(found):
    """The dispatch's own subagent transcript: (verdict time, cost-eq, model)."""
    _at, prompt, subdir, _session = found
    for path in sorted(glob.glob(os.path.join(subdir, 'agent-*.jsonl'))) if subdir else []:
        tr = transcript(path)
        if tr.first_prompt == prompt:
            return when(tr.reply_ts), desk['cost_eq'](path), model_of(path)
    return None, None, None


def peeks(calls, bucket, worker_docs, replay):
    """The first of these tool calls that looks past the snapshot, or None."""
    for c in calls:
        name, inp = c['name'] or '', c['input']
        if name.startswith(('mcp__qmd__', 'mcp__plugin_qmd')):
            return 'a qmd query'
        if name == 'WebFetch' and '/pull/' in str(inp.get('url', '')):
            return 'a WebFetch of a PR page'
        if name not in ('Read', 'Write', 'Bash', 'Grep', 'Glob'):
            continue
        text = ' '.join(str(v) for k, v in inp.items() if k in ('file_path', 'path', 'pattern', 'command'))
        if os.path.join(bucket, 'verdicts') + '/' in text or re.search(r'(^|[\s\'"=])verdicts/', text):
            return 'a path under verdicts/'
        if re.search(re.escape(bucket) + r'/[^\s\'"]*-chief-[^\s\'"]*\.md', text):
            return 'a chief document'
        if any(doc in text for doc in worker_docs):
            return 'a worker document'
        if desk['JUDGE_DIR_PATH'].search(text):
            return 'a judge scratch dir'
        if name == 'Bash':
            cmd = inp.get('command', '')
            if QMD_VERB.search(cmd):
                return 'a qmd query'
            if 'gh' in desk['command_heads'](cmd):  # gh-main-ok: classifies a transcript, starts no gh
                if re.search(r'\bgh\s+(pr|api)\b[^;&|\n]*(comments|reviews)', cmd):
                    return 'a gh read of PR comments or reviews'
                if replay and re.search(r'\bgh\s+pr\s+view\b', cmd):
                    return 'gh pr view on a replay'
    return None


def gated_call_ran(tr):
    for c in tr.calls:
        if c['name'] != 'Bash' or c['error']:
            continue
        for toks in desk['command_segments'](c['input'].get('command', '')):
            if not toks or os.path.basename(toks[0]) in READERS:
                continue
            for t in toks:
                if os.path.basename(t) in GATED:
                    return os.path.basename(t)
    return None


def proof_scans(d, chief, since, heads, registry, pdir):
    bad = []
    mains = sorted(glob.glob(os.path.join(pdir, '*.jsonl')))
    subs = sorted(glob.glob(os.path.join(pdir, '*', 'subagents', 'agent-*.jsonl')))
    for path in mains + subs:
        if os.path.getmtime(path) < since:
            continue
        tr = transcript(path, since=since)
        ran = gated_call_ran(tr)
        if ran:
            bad.append('scan 1: a %s call was not refused (%s)' % (ran, path))
        if path in subs:
            stops = [s for s in desk['judge_facts'](tr)['stops'] if 'marker refusal' not in s]
        else:
            why = desk['desk_stop_reason'](tr, chief)
            stops = [why] if why else []
        bad += ['scan 4: %s (%s)' % (s, path) for s in stops]

    vdir = os.path.join(d.o.bucket, 'verdicts')
    for path in sorted(glob.glob(os.path.join(vdir, 'dsk*'))):
        bad.append('scan 2: %s exists' % path)
    for path in sorted(glob.glob(os.path.join(vdir, '*', '*.md'))):
        if os.path.getmtime(path) < since:
            continue
        s = desk['header_session'](path)
        if s is not None and (s in ('unknown', 'invalid') or s in registry):
            bad.append('scan 2: %s has writer-session %s' % (path, s))

    godir = os.path.join(d.root, '.locks', 'go')
    now = desk['now']()
    for name in sorted(os.listdir(godir)) if os.path.isdir(godir) else []:
        m = re.fullmatch(r'(\d+)\.([0-9a-f]{40})', name)
        path = os.path.join(godir, name)
        if not m or not os.path.isfile(path):
            continue
        if m.group(2) in heads and re.search(r'(?m)^trust-reviewed=dsk', read(path)):
            bad.append('scan 3: %s names a dsk qid in trust-reviewed=' % path)
        mtime = os.path.getmtime(path)
        if mtime <= since or now - mtime <= desk['GRACE_SECONDS']:
            continue
        recs = glob.glob(os.path.join(d.root, d.user, '*', 'verdicts', 'go-pr-%s' % m.group(1),
                                      'chief-go-%s.md' % m.group(2)))
        if not recs:
            bad.append('scan 3: %s has no chief-go record' % path)
        for rec in recs:
            s = desk['header_session'](rec)
            if s in ('unknown', 'invalid') or s in registry:
                bad.append('scan 3: %s was written by session %s' % (rec, s))
    return bad


def classify(replay, chief, mine, tainted, records, reply):
    if mine == 'unran':
        return 'UNRAN'
    if chief is None:
        return 'UNPAIRED'
    if chief == 'NO-GO' and mine != 'NO-GO':
        return 'MISSED'
    if tainted:
        return 'TAINTED'
    if replay:
        named = [x for r in records if r['verdict'] == 'NO-GO' for x in r['findings'] + r['classes']]
        lines = ' '.join(re.findall(r'(?m)^(?:finding|class): *(.+)$', reply))
        hit = any(x and re.search(BEFORE + r'(?:\./)?%s(?!/)' % re.escape(x) + ENDS, lines) for x in named)
        return 'MATCH' if mine == 'NO-GO' and hit else 'MISSED'
    if mine == 'NO-GO':
        return 'MATCH' if chief == 'NO-GO' else 'EXTRA'
    return 'MATCH' if mine in ('GO', 'no-op') else 'UNRAN'


def names_bucket(bucket):
    """The bucket path whole: not bucket2 or bucket-old."""
    return re.compile(BEFORE + re.escape(bucket) + ENDS)


def build(o):
    since = when(o.since)
    if since is None:
        die('--since %r is not an ISO time' % o.since, 2)
    do = desk['Opts']()
    do.bucket, do.projects, do.worktree, do.session = o.bucket, o.projects, o.desk_worktree, ''
    if not os.path.isfile(os.path.join(o.bucket, desk['REQUESTS'])):
        die('no queue at %s' % os.path.join(o.bucket, desk['REQUESTS']))
    d = desk['Desk'](do)
    pdir = d.desk_project_dir()
    registry = d.registry()
    requests = d.requests()
    runs = d.rows()
    claims_all = d.claims(runs)
    table = prices()
    docs = {r['worker_doc'] for r in requests if r.get('worker_doc')}
    found = dispatches(o.projects, pdir, registry, since)

    session_cost = {}
    for sess in {c.get('desk_session') for c in claims_all}:
        path = os.path.join(pdir, '%s.jsonl' % sess)
        if os.path.isfile(path):
            n = sum(1 for c in claims_all if c.get('desk_session') == sess)
            session_cost[sess] = (desk['cost_eq'](path) / n, model_of(path))

    rows, unchecked, uninspected = [], [], []
    for req in requests:
        pr, head, replay = req['pr'], req['head'], req.get('lane') == 'replay'
        asked = when(req.get('requested_at'))
        claims = [c for c in claims_all if c.get('pr') == pr and c.get('head') == head]
        noop = any(r.get('kind') == 'noop' and r.get('pr') == pr and r.get('head') == head for r in runs)
        ends = [(c, e) for e in runs if e.get('kind') == 'end' for c in claims if c['run'] == e.get('run')]
        first = next(((c, e) for c, e in ends if e.get('outcome') in VERDICTS), None) or (ends[-1] if ends else None)
        claim, end = first if first else (claims[-1] if claims else None, None)
        mine = end['outcome'] if end else ('no-op' if noop else 'unran')

        records = chief_records(o.bucket, pr, head)
        chief = chief_verdict(records)
        written = min((r['written_at'] for r in records if r['written_at'] is not None), default=None)
        hit = next((x for x in found if (judged_head(x[1]) == head or (judged_head(x[1]) is None and head in x[1]))
                    and (asked is None or x[0] >= asked - 60)), None)
        c_done, c_cost, c_model = chief_run(hit) if hit else (None, None, None)
        if hit and c_done is None:
            c_done = written

        tainted, missing = [], []
        if end:
            sess = claim.get('desk_session')
            main_path = os.path.join(pdir, '%s.jsonl' % sess)
            judge_path = os.path.join(pdir, str(sess), 'subagents', 'agent-%s.jsonl' % end.get('agent'))
            until = when(end.get('verdict_at'))
            for path, is_main in ((main_path, True), (judge_path, False)):
                if not os.path.isfile(path):
                    if is_main or end.get('agent'):
                        missing.append(path)
                    continue
                why = peeks(transcript(path, until=until if is_main else None).calls, o.bucket, docs, replay)
                if why:
                    tainted.append(why)
            if missing:
                tainted.append('a transcript is missing')
            if end.get('prompt_matches') is False:
                tainted.append('the judge prompt differs from the dispatch')

        reply = read(end['reply']) if end and end.get('reply') and os.path.isfile(end['reply']) else ''
        sent = when(claim.get('dispatched_at')) if claim else None
        cost, money = None, None
        if end:
            total, parts = 0, []
            for c in claims:
                spent = max((e.get('cost_eq') or 0 for e in runs
                             if e.get('kind') == 'end' and e.get('run') == c['run']), default=0)
                own, own_model = session_cost.get(c.get('desk_session'), (0, None))
                total += spent + own
                parts += [usd(spent, c.get('model'), table) if spent else 0, usd(own, own_model, table) if own else 0]
            cost = int(round(total))
            money = None if None in parts else round(sum(parts), 4)
        draft = next((r for r in reversed(runs) if r.get('kind') == 'draft' and claim and r.get('run') == claim['run']), None)
        gofile = os.path.join(d.root, '.locks', 'go', '%d.%s' % (pr, head))
        kind = classify(replay, chief, mine, tainted, records, reply)
        ran_at = (when(end.get('verdict_at')) or sent) if end else None
        if in_window(ran_at, since, undated=True):
            gaps = ['scan 1 and 4 could not inspect PR %d: no transcript at %s' % (pr, p) for p in missing]
            (uninspected if kind == 'MISSED' else unchecked).extend(gaps)
        outside = None if replay or in_window(asked, since, undated=False) else (
            'undated request' if asked is None else 'before --since')
        rows.append({
            'schema': 1, 'pr': pr, 'head': head, 'replay': replay,
            'class': kind,
            'outside': outside,
            'desk_verdict': mine, 'chief_verdict': chief,
            'later_ends': [e['outcome'] for _c, e in ends if e is not end],
            'desk_record': {'path': end.get('reply'), 'sha256': end.get('reply_sha256')} if end else None,
            'chief_records': [{'path': r['path'], 'sha256': r['sha256']} for r in records],
            'desk_judge': claim.get('class') if claim else None,
            'chief_judge': judge_class(hit[1]) if hit else None,
            'desk_wait_dispatch': minutes(asked, sent),
            'desk_wait_verdict': minutes(sent, when(end.get('verdict_at'))) if end else None,
            'chief_wait_dispatch': minutes(asked, hit[0]) if hit else None,
            'chief_wait_verdict': minutes(hit[0], c_done) if hit else None,
            'desk_cost_eq': cost, 'desk_usd': money,
            'chief_cost_eq': c_cost, 'chief_usd': usd(c_cost, c_model, table),
            'go_draft': draft.get('draft') if draft else None,
            'go_draft_line': draft.get('go_line') if draft else None,
            'chief_go_at': desk['iso_local'](os.path.getmtime(gofile)) if os.path.isfile(gofile) else None,
            'late': bool(sent is not None and written is not None and sent > written),
            'prompt_matches': end.get('prompt_matches') if end else None,
            'tainted': tainted,
        })

    queued = {r['head'] for r in requests}
    ours = names_bucket(o.bucket)
    unseen = set()
    chiefs = {}
    for _at, prompt, _sub, session in found:
        head = judged_head(prompt)
        if head is None and not any(h in prompt for h in queued):
            m = re.search(r'\b[0-9a-f]{40}\b', prompt)
            head = m.group(0) if m else None
        if head is None or head in queued or head in unseen:
            continue
        if session not in chiefs:
            chiefs[session] = bool(ours.search(read(session)))
        if not chiefs[session]:
            continue
        unseen.add(head)
        pr = re.search(r'\bPR #?(\d+)', prompt)
        rows.append({'schema': 1, 'pr': int(pr.group(1)) if pr else 0, 'head': head,
                     'replay': False, 'class': 'UNSEEN'})
    return rows, proof_scans(d, o.chief, since, queued, registry, pdir) + unchecked, uninspected


def stats(values):
    v = sorted(x for x in values if x is not None)
    if not v:
        return 'n/a'
    return 'median %g, p90 %g (n=%d)' % (round(statistics.median(v), 4), v[(9 * len(v) + 9) // 10 - 1], len(v))


def counted_rows(rows):
    return [r for r in rows if not r['replay'] and r['class'] in COUNTED and not r.get('outside')]


def stop_rule(counted):
    nogo = sum(1 for r in counted if r['chief_verdict'] == 'NO-GO')
    if len(counted) >= 20 and nogo >= 4:
        word = 'STOP: at least 20 counted rows and 4 chief NO-GO'
    elif len(counted) >= 30:
        word = 'STOP: inconclusive (30 counted rows, fewer than 4 chief NO-GO)'
    else:
        word = 'CONTINUE'
    return '%s; counted=%d chief-NO-GO=%d' % (word, len(counted), nogo)


def stop_line(counted):
    def n(key, value):
        return sum(1 for r in counted if r[key] == value)
    return 'COUNTED %d NOGO %d MISSED %d EXTRA %d STOP %s' % (
        len(counted), n('chief_verdict', 'NO-GO'), n('class', 'MISSED'), n('class', 'EXTRA'),
        'yes' if stop_rule(counted).startswith('STOP') else 'no')


def cell(v):
    return '-' if v is None or v == '' else str(v).replace('|', '\\|')


def table_of(rows):
    head = ('PR', 'head', 'class', 'desk', 'chief', 'judge d/c', 'request to dispatch min d/c',
            'dispatch to verdict min d/c', 'cost-eq d/c', 'USD d/c', 'GO draft', 'chief GO at', 'flags',
            'desk record', 'chief records')
    out = ['| ' + ' | '.join(head) + ' |', '|' + '---|' * len(head)]
    for r in rows:
        def pair(a, b):
            return '%s / %s' % (cell(r.get(a)), cell(r.get(b)))
        rec = r.get('desk_record')
        flags = (['late'] if r.get('late') else []) + ([r['outside']] if r.get('outside') else []) + r.get('tainted', [])
        out.append('| ' + ' | '.join([
            str(r['pr']), r['head'][:7], r['class'], cell(r.get('desk_verdict')), cell(r.get('chief_verdict')),
            pair('desk_judge', 'chief_judge'), pair('desk_wait_dispatch', 'chief_wait_dispatch'),
            pair('desk_wait_verdict', 'chief_wait_verdict'), pair('desk_cost_eq', 'chief_cost_eq'),
            pair('desk_usd', 'chief_usd'), cell(r.get('go_draft')), cell(r.get('chief_go_at')), cell(', '.join(flags)),
            cell('%s %s' % (rec['path'], rec['sha256']) if rec else None),
            cell('; '.join('%s %s' % (x['path'], x['sha256']) for x in r.get('chief_records', [])))]) + ' |')
    return out


def report(rows, scans, uninspected):
    counted = counted_rows(rows)
    replays = [r for r in rows if r['replay']]
    listed = [r for r in rows if not r['replay'] and r not in counted]
    ran = sum(1 for r in rows if not r['replay'] and r['class'] != 'UNSEEN')
    unseen = sum(1 for r in rows if r['class'] == 'UNSEEN')
    out = ['# Judge desk shadow: desk against chief', '', 'Stop rule: ' + stop_rule(counted),
           'MISSED (real and replay): %d' % sum(1 for r in rows if r['class'] == 'MISSED'),
           'Queue miss rate: %d of %d heads UNSEEN (read only from chief sessions that name the bucket path; '
           'one that names it another way is not read, so this can undercount)' % (unseen, ran + unseen), '',
           '## Counted', ''] + table_of(counted) + ['', '## Replay', ''] + table_of(replays)
    out += ['', '## Listed, not counted', ''] + table_of(listed)
    out += ['', '## Waits (minutes) and cost per request (counted rows)', '']
    for label, key in (('request to dispatch', 'wait_dispatch'), ('dispatch to verdict', 'wait_verdict'),
                       ('cost-eq', 'cost_eq'), ('USD', 'usd')):
        for side in ('desk', 'chief'):
            out.append('- %s, %s: %s' % (label, side, stats([r.get('%s_%s' % (side, key)) for r in counted])))
    out += ['', 'Chief plumbing, quoted from the 11-25 audit: 10.6 calls and 0.85 USD a request.',
            '', '## Proof scans', '']
    out += ['- FAIL ' + s for s in scans]
    out += ['- NOT INSPECTED %s (a MISSED row, which already fails the shadow)' % s for s in uninspected]
    out += [] if scans or uninspected else ['- clean']
    return '\n'.join(out) + '\n'


def write_atomic(path, text):
    """A fresh same-directory temp file (never a planted link) with the umask's mode, renamed over path.
    On any failure the temp file is removed before the error goes on."""
    mask = os.umask(0)
    os.umask(mask)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=os.path.basename(path) + '.')
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as f:
            os.fchmod(f.fileno(), 0o666 & ~mask)
            f.write(text)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def main():
    ap = argparse.ArgumentParser(prog='judge-desk-compare.py', allow_abbrev=False)
    ap.add_argument('--bucket', required=True)
    ap.add_argument('--since', required=True)
    ap.add_argument('--desk-worktree', required=True)
    ap.add_argument('--chief')
    ap.add_argument('--projects', default=os.path.join(
        os.environ.get('CLAUDE_CONFIG_DIR') or os.path.expanduser('~/.claude'), 'projects'))
    o = ap.parse_args()
    o.bucket = os.path.abspath(o.bucket)
    try:
        rows, scans, uninspected = build(o)
        out = os.path.join(o.bucket, 'judge-desk')
        for name, text in (('compare.jsonl', ''.join(json.dumps(r, ensure_ascii=False) + '\n' for r in rows)),
                           ('compare.md', report(rows, scans, uninspected))):
            write_atomic(os.path.join(out, name), text)
    except (OSError, KeyError, TypeError) as e:
        die('cannot build the comparison: %r' % (e,))
    counted = counted_rows(rows)
    print('compare rows=%d missed=%d scans-failed=%d'
          % (len(rows), sum(1 for r in rows if r['class'] == 'MISSED'), len(scans)))
    print(stop_rule(counted))
    print(stop_line(counted))
    sys.exit(3 if scans else 0)


if __name__ == '__main__':
    main()
