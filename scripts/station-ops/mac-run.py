#!/usr/bin/env python3
"""Test runs on a shared Mac take turns: the next one starts when the Mac has room, one per ticket, in the order they came.

  mac-run.py <ticket> -- <command...>   wait for the turn, run the command, give back its exit code
  mac-run.py --since <unix time> <ticket> -- <command...>   the same for a run that has waited elsewhere since then
  mac-run.py --auto <shell command>     the same for a command that came over ssh; the ticket is the folder it names
  mac-run.py --shell-line               the line for ~/.zshenv that sends test runs that come over ssh through --auto
  mac-run.py --list                     who runs and who waits
  mac-run.py --load-unsaid              the last --load line did not arrive: say it again at the next look
  mac-run.py --load                     asked once a minute: one line when memory is short, when no processor was free for ten minutes and a run
                                        has waited a quarter of an hour, or when work outside the line took a third of the processors for
                                        ten minutes; each of these reasons at most once an hour; it names the programs that work and those that hold the most memory

Room is: macOS does not call memory short, the system itself took at most 35 % of the processors over the last minute, and at least one
processor did nothing, both over that minute and since the last start. While fewer runs than a third of the processors work, only
memory counts: work outside the line would hold everyone back. The builders' ShellChecks, which do not wait in the line, count as one run there. One run may always go. Runs work in the class "utility", so a person's programs go first. A run ends with its ssh connection, and what it
started ends with the run, so nothing may be left behind on purpose. A place is a kernel lock: it is free again when its holder is gone.
"""
import collections
import fcntl
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import threading
import time

STATE = os.environ.get("HIMMEL_MAC_RUN_DIR") or os.path.expanduser("~/.himmel/state/mac-run")
LINE = os.path.join(STATE, "line")
STEP_S = float(os.environ.get("HIMMEL_MAC_RUN_STEP_S", 5))
LOOKS_BACK, LOOKS_SINCE_START = 12, 2
MAX_SYSTEM_PERCENT = 35
FEW = int(os.environ.get("HIMMEL_MAC_RUN_FEW") or os.cpu_count() // 3)
NOTE_S = 300
ALERT_S = 3600
LONG_S = 600
LONG_WAIT_S = 900
MIN_OUTSIDE_PERCENT = 20
GRACE_S = 5
SHELL_LINE = ("[[ -n $SSH_CONNECTION && -z $HIMMEL_MAC_RUN && ! $ZSH_EXECUTION_STRING =~ '(^|[ /;&|])tart ' && $ZSH_EXECUTION_STRING =~ "
              "'(^|[^a-z.])(bash|sh|zsh|node|bun|bunx|npm|go|make|cargo) [^;|&]*(test|prove|suite|lint|mut)"
              "|(^|[;&|[:cntrl:]]) *([A-Za-z0-9_]+=[^ ;|&[:cntrl:]]* +|(env|nice|timeout|gtimeout|caffeinate|exec)( +(-[a-z]+|[0-9]+[smh]?))* +)*"
              "([^ ;|&]*(test|prove|suite|lint|mut)[^ /;|&]*[.](sh|py|mjs)|([^ ;|&]*/)?(py|vi)test|([^ ;|&]*/)?python[0-9.]* -m (pytest|unittest))([ ;|&[:cntrl:]]|$)' ]] && "
              "exec /usr/bin/python3 -I %s --auto $ZSH_EXECUTION_STRING  # test runs take turns: mac-run.py")
GUEST = re.compile(r"/\.?tart/vms/([^/]+)/")
FOLDER = re.compile(r"/(?:inner_tmp|himmel_tmp)(?:\.noindex)?/([^/\s'\";]+)")
NAMED = re.compile(r"mac-run(?:\.py)?\s+(?:--since\s+(\d+)\s+)?([^-\s]\S*)\s+--\s")


def table():
    out = subprocess.run(["ps", "-Ao", "pid=,ppid=,pcpu=,comm="], stdout=subprocess.PIPE, universal_newlines=True).stdout
    rows = {}
    for line in out.splitlines():
        f = line.split(None, 3)
        if len(f) == 4:
            rows[int(f[0])] = (int(f[1]), float(f[2].replace(",", ".")), os.path.basename(f[3]))
    return rows


def caller():
    """the sshd process this run hangs on, 0 when that is gone already, or None for a run that was not started over ssh"""
    given = os.environ.get("HIMMEL_MAC_RUN_CALLER")
    if given:
        return int(given)
    rows, only_shells = table(), True
    pid = rows[os.getpid()][0]
    while pid in rows and pid != 1:
        if rows[pid][2].startswith("sshd"):
            return pid
        only_shells = only_shells and rows[pid][2].lstrip("-") in ("sh", "bash", "zsh")
        pid = rows[pid][0]
    return 0 if only_shells and pid == 1 and os.environ.get("SSH_CONNECTION") else None


def alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def memory_short():
    """what macOS itself says: 1 is normal, 2 a warning, 4 critical"""
    return subprocess.run(["sysctl", "-n", "kern.memorystatus_vm_pressure_level"], stdout=subprocess.PIPE, universal_newlines=True).stdout.strip() != "1"


def shares(line):
    """(user, system, idle) in percent of all processors, from one of top's lines"""
    m = re.match(r"CPU usage: ([\d.]+)% user, ([\d.]+)% sys, ([\d.]+)% idle", line)
    return tuple(float(x) for x in m.groups()) if m else None


def mean(looks, column):
    return sum(x[column] for x in looks) / len(looks)


class Idle:
    """what the processors did while this run waits at the head of the line"""

    def __init__(self):
        self.top, self.looks = None, collections.deque(maxlen=LOOKS_BACK)

    def read(self):
        found = filter(None, map(shares, self.top.stdout))
        _since_boot = next(found, None)
        for s in found:
            self.looks.append((time.time(), s[1], s[2]))

    def room(self, runs, inside):
        if not self.top:
            self.top = subprocess.Popen(["top", "-l", "0", "-n", "0", "-s", "%g" % STEP_S], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True)
            threading.Thread(target=self.read, daemon=True).start()
        every = list(self.looks)
        since = [x for x in every if x[0] - STEP_S >= max(e["began"] for e in runs)]
        if len(since) < LOOKS_SINCE_START or memory_short():
            return False
        rows = table()
        short_checks = any(rows[p][2] == "shellcheck" for p in set(rows) - below(inside, rows))
        if len(runs) + short_checks < FEW:
            return True
        return mean(every, 1) <= MAX_SYSTEM_PERCENT and all(mean(x, 2) * os.cpu_count() >= 100 for x in (every, since))

    def stop(self):
        if self.top:
            self.top.kill()
            self.top.wait()


def entries():
    """[(file, entry)] of everyone in the line, the oldest first; what its holder left behind is removed. The caller holds locked()"""
    found = []
    for name in sorted(os.listdir(LINE)):
        path = os.path.join(LINE, name)
        with open(path) as f:
            try:
                fcntl.flock(f, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                found.append((name, json.load(f)))
                continue
        os.unlink(path)
    return found


def holders(line):
    return {int(name.split("-")[1]) for name, e in line if e["runs"]}


def locked():
    lock = open(os.path.join(STATE, "lock"), "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    return lock


class Turn:
    def __init__(self, ticket, since):
        os.makedirs(LINE, mode=0o700, exist_ok=True)
        self.idle = Idle()
        self.me = {"ticket": ticket, "came": since, "runs": False}
        with locked():
            self.name = "%019d-%d" % (since * 1e9, os.getpid())
            self.file = open(os.path.join(LINE, self.name), "w")
            fcntl.flock(self.file, fcntl.LOCK_EX)
            self.write()

    def write(self):
        self.file.seek(0)
        self.file.truncate()
        json.dump(self.me, self.file)
        self.file.flush()

    def mine_now(self):
        """True once it is my turn: the first in the line whose ticket does not run yet, when nothing runs or the Mac has room"""
        with locked():
            line = entries()
            runs = [e for _, e in line if e["runs"]]
            busy = {e["ticket"] for e in runs}
            first = next((n for n, e in line if not e["runs"] and e["ticket"] not in busy), None)
            if first != self.name or runs and not self.idle.room(runs, holders(line)):
                return False
            self.me.update(runs=True, began=time.time())
            self.write()
            return True

    def leave(self, rc):
        with locked():
            os.unlink(os.path.join(LINE, self.name))
            if self.me["runs"]:
                row = {"ticket": self.me["ticket"], "waited_s": round(self.me["began"] - self.me["came"]), "ran_s": round(time.time() - self.me["began"]),
                       "rc": rc, "load1": round(os.getloadavg()[0], 1), "ended": round(time.time())}
                with open(os.path.join(STATE, "runs.jsonl"), "a") as f:
                    f.write(json.dumps(row) + "\n")


def end_tree(child, known):
    """ends what the run started and is still there, also what moved to a group of its own"""
    for sig in (signal.SIGTERM, signal.SIGKILL):
        known = followed({**dict.fromkeys(group_left(child.pid)), **known})
        for pid in known:
            try:
                os.kill(pid, sig)
            except (ProcessLookupError, PermissionError):
                pass
        until = time.time() + GRACE_S
        while time.time() < until:
            child.poll()
            if not any(alive(p) for p in known):
                break
            time.sleep(0.1)


def followed(known):
    """{pid: when it started} of those in known that still live, and of all below them; a number that another process got since is not the same process"""
    out = subprocess.run(["ps", "-Ao", "pid=,ppid=,lstart="], stdout=subprocess.PIPE, universal_newlines=True).stdout
    rows = {int(pid): (int(parent), when) for pid, parent, when in (line.split(None, 2) for line in out.splitlines())}
    same = {p for p, when in known.items() if p in rows and when in (None, rows[p][1])}
    return {p: rows[p][1] for p in below(same, rows)}


def below(roots, rows):
    found, grew = set(roots), True
    while grew:
        more = {p for p, r in rows.items() if r[0] in found} - found
        found |= more
        grew = bool(more)
    return found & set(rows)


def group_left(pgid):
    out = subprocess.run(["ps", "-Ao", "pid=,pgid="], stdout=subprocess.PIPE, universal_newlines=True).stdout
    return {int(p) for p, g in (line.split() for line in out.splitlines()) if int(g) == pgid}


class Ended(Exception):
    pass


def run(ticket, argv, since=None):
    if os.environ.get("HIMMEL_MAC_RUN"):
        os.execvp(argv[0], argv)

    asked = []
    for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        signal.signal(s, lambda signum, _frame: asked.append(signum))
    boss = caller()

    def go_on():
        if asked:
            raise Ended("signal %d" % asked[0])
        if boss is not None and not (boss and alive(boss)):
            raise Ended("the ssh connection is gone")

    turn, child, known, rc = Turn(ticket, min(since or time.time(), time.time())), None, {}, 143
    try:
        said = -NOTE_S
        while not turn.mine_now():
            waited = time.time() - turn.me["came"]
            if waited - said >= NOTE_S:
                said = waited
                print("mac-run: %s waits for its turn, %d s so far; %s" % (ticket, waited, summary()), file=sys.stderr, flush=True)
            time.sleep(1)
            go_on()
        turn.idle.stop()
        go_on()
        if shutil.which("taskpolicy"):
            argv = ["taskpolicy", "-c", "utility"] + argv
        child = subprocess.Popen(argv, start_new_session=True, env=dict(os.environ, HIMMEL_MAC_RUN=ticket))
        known = {child.pid: None}
        while rc == 143:
            go_on()
            try:
                code = child.wait(timeout=1)
                rc = code if code >= 0 else 128 - code
                break
            except subprocess.TimeoutExpired:
                known = followed(known)
    except Ended as e:
        try:
            print("mac-run: %s ended: %s" % (ticket, e), file=sys.stderr, flush=True)
        except OSError:
            pass
    finally:
        for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(s, signal.SIG_IGN)
        turn.idle.stop()
        if child:
            end_tree(child, known)
        turn.leave(rc)
    return rc


def summary():
    with locked():
        line = entries()
    runs = [e["ticket"] for _, e in line if e["runs"]]
    return "%d at work (%s), %d waiting" % (len(runs), ", ".join(runs), len(line) - len(runs))


def show():
    with locked():
        line = entries()
    out = subprocess.run(["ps", "-wwAo", "pid=,args="], stdout=subprocess.PIPE, universal_newlines=True).stdout
    args = dict(x.split(None, 1) for x in out.splitlines() if len(x.split(None, 1)) == 2)
    for name, e in line:
        began = e.get("began", e["came"])
        print("%-7s %6d s  %s  %s" % ("runs" if e["runs"] else "waits", time.time() - began, e["ticket"], re.sub(r"^.*?(--auto|--) ", "", args.get(name.split("-")[1], ""))[:200]))


def in_line():
    """the processes of the runs that have a place"""
    with locked():
        inside = holders(entries())
    return below(inside, table())


def folders():
    """{True: work folders of the runs that have a place, False: all others}, each {name: [percent of a processor, processes]}"""
    inside, rows = in_line(), table()
    where = {True: collections.defaultdict(lambda: [0.0, 0]), False: collections.defaultdict(lambda: [0.0, 0])}
    out = subprocess.run(["lsof", "-a", "-d", "cwd", "-u", str(os.getuid()), "-Fpn"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True).stdout
    pid = None
    for line in out.splitlines():
        if line[0] == "p":
            pid = int(line[1:])
        elif line[0] == "n" and pid in rows:
            m = FOLDER.search(line[1:] + "/")
            if m:
                one = where[pid in inside][m.group(1)]
                one[0] += rows[pid][1]
                one[1] += 1
    return where


def longest_wait(now):
    """seconds; a run whose own ticket is at work waits for that, not for the Mac"""
    with locked():
        line = entries()
    busy = {e["ticket"] for _, e in line if e["runs"]}
    return max([now - e["came"] for _, e in line if not e["runs"] and e["ticket"] not in busy] or [0])


def kept(name, empty):
    try:
        with open(os.path.join(STATE, name)) as f:
            return json.load(f)
    except (OSError, ValueError):
        return empty


def keep(name, what):
    with open(os.path.join(STATE, name), "w") as f:
        json.dump(what, f)


def most_memory(top):
    """the programs in top's last list: name, gigabytes, and the guest, the work folder or the first file they belong to"""
    held = {int(pid): float(n) / {"K": 1 << 20, "M": 1 << 10, "G": 1}[unit] for pid, n, unit in re.findall(r"^(\d+) +([\d.]+)([KMG])", top, re.M)}
    pids = ",".join(map(str, held))

    def told(*argv):
        return subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, universal_newlines=True, errors="replace").stdout.splitlines()

    path, args = (dict(x.split(None, 1) for x in told("ps", "-wwo", "pid=,%s=" % what, "-p", pids)) for what in ("comm", "args"))
    opened = collections.defaultdict(str)
    for line in told("lsof", "-p", pids, "-Fpn"):
        if line[0] == "p":
            pid = line[1:]
        elif line[0] == "n":
            opened[pid] += line[1:] + "/\n"

    def whose(pid):
        given = args.get(pid, "")[len(path[pid]):].split()
        owner = GUEST.search(opened[pid]) or FOLDER.search(opened[pid])
        return owner.group(1) if owner else next((a for a in given if re.fullmatch(r"(?=.*[./])/?[\w.][\w.-]*(/[\w.-]+)*", a)), "process " + pid)

    return ", ".join("%s %.1f GB (%s)" % (os.path.basename(path[p]), gb, whose(p)) for p, gb in ((str(p), gb) for p, gb in held.items()) if p in path) or "unknown"


def load_line():
    cpus, now, where = os.cpu_count(), time.time(), folders()
    top = subprocess.run(["top", "-l", "2", "-n", "4", "-o", "mem", "-s", "2", "-stats", "pid,mem"], stdout=subprocess.PIPE, universal_newlines=True).stdout
    used = [s for s in map(shares, top.splitlines()) if s][-1]
    looks = [x for x in kept("looks", []) if now - x[0] <= LONG_S + 30] + [[now, used[2], sum(c[0] for c in where[False].values())]]
    keep("looks", looks)
    why = {}
    if memory_short():
        why["memory"] = "memory is short"
    if now - looks[0][0] >= LONG_S - 60 and len(looks) >= LONG_S / 120:
        waited, outside = longest_wait(now), mean(looks, 2) / 100
        if mean(looks, 1) * cpus < 100 and waited >= LONG_WAIT_S:
            why["wait"] = "no processor was free for ten minutes and a run has waited %d minutes for its turn" % (waited // 60)
        if outside >= FEW:
            why["outside"] = "work outside the waiting line took %d of %d processors for ten minutes" % (outside, cpus)
    said = kept("said", {})
    why = {w: text for w, text in why.items() if now - said.get(w, 0) >= ALERT_S}
    if not why:
        return

    def names(of):
        first = sorted(of.items(), key=lambda x: x[1], reverse=True)[:4]
        return ", ".join("%s (%d %% of a processor, %d processes)" % (n, cpu, count) for n, (cpu, count) in first) or "none"

    print("The Mac is overloaded: %s. Right now %d %% of the processors work for programs, %d %% for the system (starting and ending programs, files), %d %% do nothing."
          " Most memory: %s. Outside the waiting line: %s. In it: %s. Turns: %s."
          % ("; ".join(why.values()), *used, most_memory(top.rpartition("CPU usage")[2]), names({n: c for n, c in where[False].items() if c[0] >= MIN_OUTSIDE_PERCENT}), names(where[True]), summary()))
    keep("said", {**said, **dict.fromkeys(why, now)})


def main(words):
    os.makedirs(LINE, mode=0o700, exist_ok=True)
    since = None
    if words[:1] == ["--since"] and len(words) > 1 and words[1].isdigit():
        since, words = int(words[1]), words[2:]
    if words == ["--list"]:
        show()
    elif words == ["--shell-line"]:
        print(SHELL_LINE % os.path.realpath(__file__))
    elif words == ["--load"]:
        load_line()
    elif words == ["--load-unsaid"]:
        said = kept("said", {})
        keep("said", {w: when for w, when in said.items() if when < max(said.values())})
    elif len(words) == 2 and words[0] == "--auto":
        named, folder = NAMED.search(words[1]), FOLDER.search(words[1])
        ticket = named.group(2) if named else folder.group(1) if folder else "ssh-%d" % os.getpid()
        return run(ticket, ["/bin/zsh", "-c", words[1]], int(named.group(1)) if named and named.group(1) else since)
    elif len(words) > 2 and words[1] == "--" and not words[0].startswith("-"):
        return run(words[0], words[2:], since)
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
