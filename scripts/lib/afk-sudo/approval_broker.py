"""approval_broker — one-shot operator approvals gated by a TOTP code.

The core afk_sudo.py uses, built to be reused by other approval kinds. It holds no executor: the
caller passes one to approve(). Every file it reads or writes must be owned by
`owner` (uid 0 in production) and not group- or world-writable; the seed must
not be group- or world-readable either. Anything else refuses `unsafe-perms`.

State (pending slots, replay step, lockout, request times, recent outcomes) is
one JSON file under a flock. The ledger is JSONL, one row per event, and never
holds the code or the seed.

At most MAX_SLOTS requests wait at once, each approved or denied by its own id. A session id
is self-asserted and every session runs as the operator's uid, so no caller identity holds:
requests filed without proof share MAX_SLOTS - 1 slots (one per session) and max_per_hour,
and only a request filed with a valid TOTP code (`proof`, spent at filing) may take the last
slot, past the hourly cap. One TOTP code approves one request: after a code is spent, the next
request needs the next step's code.

Approve and deny both need the request's nonce, which only root's notice carries. A wrong
nonce never ends a request and never counts towards the broker-wide lock (only a wrong code
sent with the right nonce does); it counts on that id, and past MAX_WRONG the id answers
`locked` to an approve or a deny short of the right nonce with a valid unspent code, so further
guesses learn nothing. Past MAX_WRONG an approve with a valid code and a wrong nonce ends the
request: one id takes at most MAX_WRONG + 1 nonce-and-code guesses, and requests are capped by
max_per_hour. Lockdown needs a nonce of its own (lockdown_challenge / lockdown_take).
"""
import base64
import fcntl
import hashlib
import hmac
import json
import os
import re
import secrets
import stat
import struct
import time

STEP_S = 30
DIGITS = 6
MAX_WRONG = 3
LOCK_S = 900
MAX_PER_HOUR = 6
BUSY_ROW_S = 600
KEEP_DONE = 20
MAX_SLOTS = 3
CLASSIFIER_PER_HOUR = 2
ID_ALPHABET = "abcdefghijklmnopqrstuvwxyz234567"
# How an approval reached root: the Telegram route (the default) or `himmelctl approve|deny` from an SSH shell.
VIAS = ("telegram", "ssh")
# Crockford base32: no I, L, O or U, so a nonce read off a phone screen has one spelling.
NONCE_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ"
NONCE_LEN = 4
LOCKDOWN_NONCE_LEN = 8
LOCKDOWN_S = 120


def valid_notice_chat(v):
    """The sudo chat: a JSON number with an integer value, read as JavaScript reads it (-1e3 and -7.0000000000000001 are integers), negative and at most 10**15 in magnitude; a string or anything else is unset."""
    if isinstance(v, bool) or not isinstance(v, (int, float)) or (isinstance(v, float) and not v.is_integer()):
        return None
    v = int(v)
    return v if re.fullmatch(r"-[1-9][0-9]{0,15}", str(v)) and v >= -(10**15) else None


def norm_nonce(s):
    """The nonce as typed, read the Crockford way: any case, O as 0, I and L as 1."""
    return (s or "").upper().replace("O", "0").replace("I", "1").replace("L", "1")


class Refused(Exception):
    def __init__(self, result, detail=""):
        super().__init__(result)
        self.result = result
        self.detail = detail


def totp(seed_b32, step):
    """RFC 6238 code (HMAC-SHA1, 6 digits) for a 30-second step index."""
    key = base64.b32decode(seed_b32.upper() + "=" * (-len(seed_b32) % 8))
    mac = hmac.new(key, struct.pack(">Q", step), hashlib.sha1).digest()
    off = mac[-1] & 0x0F
    n = (struct.unpack(">I", mac[off:off + 4])[0] & 0x7FFFFFFF) % 10 ** DIGITS
    return str(n).zfill(DIGITS)


def check_safe(path, owner, kind="file", secret=False):
    """Refuse unless path is a real file/dir owned by `owner`, no group/world write."""
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        raise Refused("unsafe-perms", f"{path} missing")
    want = stat.S_ISDIR if kind == "dir" else stat.S_ISREG
    bad = 0o077 if secret else 0o022
    if not want(st.st_mode) or st.st_uid != owner or st.st_mode & bad:
        raise Refused("unsafe-perms", path)


def append_row(path, row, owner):
    """Append one JSON row to an append-only ledger (the shared row writer)."""
    fd = os.open(path, os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW, 0o644)
    try:
        st = os.fstat(fd)
        if st.st_uid != owner or st.st_mode & 0o022:
            raise Refused("unsafe-perms", path)
        fcntl.flock(fd, fcntl.LOCK_EX)
        os.write(fd, (json.dumps(row, sort_keys=True) + "\n").encode())
        os.fsync(fd)
    finally:
        os.close(fd)


class Broker:
    def __init__(self, state_dir, ledger, seed_path, operator_id, window_s=120, owner=0, now=time.time,
                 max_per_hour=MAX_PER_HOUR, notice_chat=None):
        self.state_dir, self.ledger, self.seed_path = state_dir, ledger, seed_path
        self.operator_id, self.window_s, self.owner, self.now = int(operator_id), int(window_s), owner, now
        self.max_per_hour = int(max_per_hour)
        self.notice_chat = valid_notice_chat(notice_chat)
        self.retain = None  # called under the lock with the ids still live, after a request opens
        self.state_path = os.path.join(state_dir, "state.json")
        for d in (state_dir, os.path.dirname(ledger), os.path.dirname(seed_path)):
            check_safe(d, owner, kind="dir")
        check_safe(seed_path, owner, secret=True)
        if os.path.lexists(ledger):
            check_safe(ledger, owner)

    # --- state under one flock ---
    def _locked(self):
        fd = os.open(os.path.join(self.state_dir, "lock"), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
        fcntl.flock(fd, fcntl.LOCK_EX)
        return fd

    def _load(self):
        if os.path.lexists(self.state_path):
            check_safe(self.state_path, self.owner)
            with open(self.state_path) as f:
                s = json.load(f)
            # A state file written before the slots (one "pending" request or None) reads as a list.
            if "slots" not in s:
                old = s.pop("pending", None)
                s["slots"] = [old] if old else []
            return s
        return {"slots": [], "last_step": -1, "wrong": 0, "locked_until": 0, "requests": [], "done": {}}

    @staticmethod
    def _slot(s, rid):
        return next((p for p in s["slots"] if p["id"] == rid), None)

    @staticmethod
    def _drop(s, rid):
        s["slots"] = [p for p in s["slots"] if p["id"] != rid]

    def _save(self, s):
        tmp = self.state_path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(s, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, self.state_path)

    def _row(self, event, result, meta=None, **extra):
        row = {"ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(self.now())), "event": event, "result": result}
        row.update(meta or {})
        row.update(extra)
        append_row(self.ledger, row, self.owner)

    def _finish(self, s, rid, outcome):
        s["done"][rid] = outcome
        for old in list(s["done"])[:-KEEP_DONE]:
            del s["done"][old]

    @staticmethod
    def _bump(s, step):
        s["last_step"] = max(s["last_step"], int(step))

    def _spend(self, s, t):
        """A request that ends without running spends the current step: a code the operator
        may have typed for it can never approve the next request."""
        self._bump(s, t // STEP_S)

    def _expire(self, s, t):
        for p in [p for p in s["slots"] if t > p["expires"]]:
            self._finish(s, p["id"], "expired")
            self._drop(s, p["id"])
            # The step the request ran out in, not the (lazy) detection time.
            self._bump(s, p["expires"] // STEP_S)
            self._row("expire", "expired", p["meta"], id=p["id"])

    def _refuse(self, event, result, meta, **extra):
        self._row(event, result, meta, **extra)
        raise Refused(result)

    # --- API ---
    def _busy_quiet(self, s, meta, t):
        """True when this session already has a `busy` ledger row in the last BUSY_ROW_S."""
        rows = {k: v for k, v in s.get("busy_rows", {}).items() if t - v < BUSY_ROW_S}
        sess = str(meta.get("session", ""))
        quiet = sess in rows
        if not quiet:
            rows[sess] = t
        s["busy_rows"] = rows
        return quiet

    def _hit(self, t, code):
        if not re.fullmatch(r"[0-9]{%d}" % DIGITS, code or ""):
            return None
        seed = open(self.seed_path).read().strip()
        step = int(t // STEP_S)
        hit = None
        for cand in (step - 1, step):
            if hmac.compare_digest(totp(seed, cand), code):
                hit = cand
        return hit

    @staticmethod
    def _unproven(s):
        return [p for p in s["slots"] if not p.get("proven")]

    def _classifier_gate(self, s, meta, t, key):
        """A request filed for a classifier refusal (`key` set: a digest of the session and the argv bytes).
        Refused `duplicate` while an earlier request for the same key is pending or inside its window, and
        `classifier-rate-limited` past CLASSIFIER_PER_HOUR an hour or when it would take the last free hourly
        request or the last free unproven slot, so these never crowd out a request filed on purpose."""
        recent = {k: v for k, v in s.get("classifier_keys", {}).items() if v > t}
        s["classifier_keys"] = recent
        s["classifier"] = [r for r in s.get("classifier", []) if t - r < 3600]
        if key in recent:
            self._save(s)
            self._refuse("request", "duplicate", meta)
        if (len(s["classifier"]) >= CLASSIFIER_PER_HOUR or len(s["requests"]) + 1 >= self.max_per_hour
                or len(self._unproven(s)) + 1 >= MAX_SLOTS - 1):
            self._save(s)
            self._refuse("request", "classifier-rate-limited", meta)

    def request(self, kind, display, payload, meta, window_s=None, classifier_key=None, proof=None):
        """Open a pending slot; returns (id, expires, nonce). Raises Refused (`busy` when this session
        already has one or the unproven slots are taken). `classifier_key` marks a request filed for a
        classifier refusal (see _classifier_gate).

        `proof` is a TOTP code the operator typed with the request. A valid unspent one is spent here (the
        approval then needs the next step's code) and the request may take the last slot, skips the
        one-per-session rule and is not counted against max_per_hour; anything else is refused `bad-proof`.

        The nonce is held in the state file only (never a ledger row, never the requester's output):
        the caller sends it to the operator through the root-only notice bot, and approve() needs it
        beside the code, so a code typed in reply to a look-alike message approves nothing.

        `payload` may be a callable f(rid, created, expires) -> (payload, meta_extra), run once the id
        and the window are known and before anything is saved."""
        fd = self._locked()
        try:
            s, t = self._load(), self.now()
            window = int(window_s or self.window_s)
            meta = dict(meta, kind=kind)
            if t < s["locked_until"]:
                self._refuse("request", "locked", meta)
            self._expire(s, t)
            proven = False
            if proof is not None:
                hit = self._hit(t, proof)
                if hit is None or hit <= s["last_step"]:
                    self._save(s)
                    self._refuse("request", "bad-proof", meta)
                self._bump(s, hit)
                proven = True
            sess = str(meta.get("session", ""))
            if len(s["slots"]) >= MAX_SLOTS or not proven and (
                    len(self._unproven(s)) >= MAX_SLOTS - 1
                    or any(str(p["meta"].get("session", "")) == sess for p in s["slots"])):
                quiet = self._busy_quiet(s, meta, t)
                self._save(s)
                if quiet:
                    raise Refused("busy")
                self._refuse("request", "busy", meta)
            s["requests"] = [r for r in s["requests"] if t - r < 3600]
            if not proven and len(s["requests"]) >= self.max_per_hour:
                self._save(s)
                self._refuse("request", "rate-limited", meta)
            if classifier_key:
                self._classifier_gate(s, meta, t, classifier_key)
            rid = "".join(secrets.choice(ID_ALPHABET) for _ in range(8))
            if callable(payload):
                payload, extra = payload(rid, int(t), int(t + window))
                meta.update(extra)
            nonce = "".join(secrets.choice(NONCE_ALPHABET) for _ in range(NONCE_LEN))
            if not proven:
                s["requests"].append(t)
            if classifier_key:
                s["classifier"].append(t)
                s["classifier_keys"][classifier_key] = t + window
            s["slots"].append({"id": rid, "kind": kind, "display": display, "payload": payload, "meta": meta,
                               "expires": t + window, "nonce": nonce, "proven": proven})
            self._save(s)
            self._row("request", "pending", meta, id=rid, **({"proven": True} if proven else {}))
            if self.retain:
                self.retain(set(s["done"]) | {p["id"] for p in s["slots"]})
            return rid, int(t + window), nonce
        finally:
            os.close(fd)

    def withdraw(self, rid, result, reason=None):
        """End a pending request the operator was never shown (its notice could not be sent). `reason`
        is a short error kind for the ledger row, never a secret."""
        fd = self._locked()
        try:
            s = self._load()
            p = self._slot(s, rid)
            if p:
                self._finish(s, rid, result)
                self._drop(s, rid)
                self._spend(s, self.now())
                self._save(s)
                self._row("notice", result, p["meta"], id=rid, **({"reason": reason} if reason else {}))
        finally:
            os.close(fd)

    @staticmethod
    def _nonce_ok(p, nonce):
        """A pending request with no nonce fails closed."""
        want = p.get("nonce") or ""
        return bool(want) and hmac.compare_digest(want.encode(), norm_nonce(nonce).encode())

    @staticmethod
    def _who(via, approver, sender):
        """The ledger's who-and-how for an approve or deny: `via` (telegram|ssh) and `approver` (the sender id
        unless the caller names one). An unknown `via` is refused before any state is read or any row written."""
        if via not in VIAS:
            raise Refused("bad-via")
        return {"via": via, "approver": str(approver) if approver else str(int(sender))}

    def _sender_ok(self, rid, sender, chat, meta, who):
        if int(sender) != self.operator_id or int(chat) not in (self.operator_id, self.notice_chat):
            self._refuse("code-check", "not-operator", meta, id=rid, sender=int(sender), chat=int(chat), **who)

    def approve(self, rid, code, sender, chat, executor, nonce="", via="telegram", approver=None):
        """Check the nonce and the code; on success run executor(payload) once. Returns (pending, result).
        A wrong nonce is refused `bad-nonce` and the request stays pending (past MAX_WRONG on that id, a wrong
        nonce sent with a valid code ends it); it counts on that id only (see the module doc), and a valid code
        sent with it is spent, since it was typed where a look-alike may
        have read it. With the right nonce, a missing or wrong code ends the request and counts towards the
        broker-wide lock. A replayed code (one already spent, e.g. on another slot) is refused and the
        request stays pending. An unknown id ends no request. `via` and `approver` go on every row this
        writes."""
        who = self._who(via, approver, sender)
        fd = self._locked()
        try:
            s, t = self._load(), self.now()
            p = self._slot(s, rid)
            meta = p["meta"] if p else {}
            self._sender_ok(rid, sender, chat, meta, who)
            if t < s["locked_until"]:
                self._refuse("code-check", "locked", meta, id=rid, **who)
            hit = self._hit(t, code)
            # A valid code sent to an expired or unknown id is spent all the
            # same, so it can never approve the next request.
            spend = hit is not None and hit > s["last_step"]
            if p and t > p["expires"]:
                self._expire(s, t)
                if spend:
                    self._bump(s, hit)
                self._save(s)
                self._refuse("code-check", "expired", meta, id=rid, **who)
            self._expire(s, t)
            if not p:
                if spend:
                    self._bump(s, hit)
                self._save(s)
                self._refuse("code-check", "no-pending", meta, id=rid, **who)
            if p.get("wrong", 0) >= MAX_WRONG and not spend:
                self._save(s)
                self._refuse("code-check", "locked", p["meta"], id=rid, **who)
            if not self._nonce_ok(p, nonce):
                capped = p.get("wrong", 0) >= MAX_WRONG
                p["wrong"] = p.get("wrong", 0) + 1
                if spend:
                    self._bump(s, hit)
                if capped:
                    self._finish(s, rid, "denied:bad-nonce")
                    self._drop(s, rid)
                    self._spend(s, t)
                self._save(s)
                self._refuse("code-check", "bad-nonce", p["meta"], id=rid, **who)
            result = None
            if hit is None or hit <= s["last_step"]:
                result = "no-code" if not code else "replay" if hit is not None else "wrong-code"
            if result == "replay":
                self._save(s)
                self._refuse("code-check", result, p["meta"], id=rid, **who)
            if result:
                s["wrong"] += 1
                if s["wrong"] >= MAX_WRONG:
                    s["locked_until"], s["wrong"] = t + LOCK_S, 0
                self._finish(s, rid, "denied:" + result)
                self._drop(s, rid)
                self._spend(s, t)
                if spend:
                    self._bump(s, hit)
                self._save(s)
                self._refuse("code-check", result, p["meta"], id=rid, **who)
            s["wrong"] = 0
            self._drop(s, rid)
            self._bump(s, max(hit, t // STEP_S))
            self._finish(s, rid, "running")
            self._save(s)
            self._row("code-check", "approved", p["meta"], id=rid, sender=int(sender), **who)
        finally:
            os.close(fd)
        res = executor(p["payload"])
        # An executor returns the exit status (int), or a dict {"result", "exit", ...ledger extras}:
        # "ran" is a run, "granted" a grant written (the grant kind runs nothing), anything else a refusal made
        # after the code was accepted.
        if not isinstance(res, dict):
            res = {"result": "ran", "exit": res}
        extra = {k: v for k, v in res.items() if k not in ("result", "exit")}
        fd = self._locked()
        try:
            s = self._load()
            if res["result"] == "ran":
                self._finish(s, rid, f"ran:{res['exit']}")
                self._save(s)
                self._row("run", "ran", p["meta"], id=rid, exit=res["exit"], **who, **extra)
            elif res["result"] == "granted":
                self._finish(s, rid, "granted")
                self._save(s)
                self._row("grant", "granted", p["meta"], id=rid, **who, **extra)
            else:
                self._finish(s, rid, "refused:" + res["result"])
                self._save(s)
                self._row("run", res["result"], p["meta"], id=rid, **who, **extra)
        finally:
            os.close(fd)
        return p, res

    def deny(self, rid, sender, chat, nonce="", via="telegram", approver=None, code=""):
        """End a pending request; needs its nonce. A wrong nonce leaves it pending and counts on the id; past
        MAX_WRONG on that id a deny also needs a valid unspent `code` (spent here), as an approve does, so further
        guesses learn nothing and the operator can still deny."""
        who = self._who(via, approver, sender)
        fd = self._locked()
        try:
            s, t = self._load(), self.now()
            p = self._slot(s, rid)
            meta = p["meta"] if p else {}
            self._sender_ok(rid, sender, chat, meta, who)
            if not p:
                self._refuse("deny", "no-pending", meta, id=rid, **who)
            hit = self._hit(t, code)
            fresh = hit is not None and hit > s["last_step"]
            if fresh:
                self._bump(s, hit)
            if p.get("wrong", 0) >= MAX_WRONG and not fresh:
                self._save(s)
                self._refuse("deny", "locked", meta, id=rid, **who)
            if not self._nonce_ok(p, nonce):
                p["wrong"] = p.get("wrong", 0) + 1
                self._save(s)
                self._refuse("deny", "bad-nonce", meta, id=rid, **who)
            self._finish(s, rid, "denied")
            self._drop(s, rid)
            self._spend(s, t)
            self._save(s)
            self._row("deny", "denied", meta, id=rid, sender=int(sender), **who)
        finally:
            os.close(fd)

    def deny_all(self, sender):
        """Deny every pending request under one lock (the lockdown); returns their ids in slot order.
        The caller has already checked the sender. The lockdown comes through the Telegram route only,
        so its deny rows say via telegram."""
        who = self._who("telegram", None, sender)
        fd = self._locked()
        try:
            s = self._load()
            slots = s["slots"]
            if slots:
                for p in slots:
                    self._finish(s, p["id"], "denied")
                s["slots"] = []
                self._spend(s, self.now())
                self._save(s)
                for p in slots:
                    self._row("deny", "denied", p["meta"], id=p["id"], sender=int(sender), **who)
            return [p["id"] for p in slots]
        finally:
            os.close(fd)

    def lockdown_challenge(self):
        """Open the one live lockdown nonce; returns (nonce, expires), the nonce None while one is already live
        (it was sent then, so nothing new is sent: at most one lockdown notice per LOCKDOWN_S)."""
        fd = self._locked()
        try:
            s, t = self._load(), self.now()
            c = s.get("lockdown")
            if c and t <= c["expires"]:
                return None, int(c["expires"])
            nonce = "".join(secrets.choice(NONCE_ALPHABET) for _ in range(LOCKDOWN_NONCE_LEN))
            s["lockdown"] = {"nonce": nonce, "expires": t + LOCKDOWN_S}
            self._save(s)
            return nonce, int(t + LOCKDOWN_S)
        finally:
            os.close(fd)

    def lockdown_drop(self):
        fd = self._locked()
        try:
            s = self._load()
            if s.pop("lockdown", None):
                self._save(s)
        finally:
            os.close(fd)

    def lockdown_take(self, nonce):
        """True, and the nonce spent, when `nonce` is the live lockdown nonce."""
        fd = self._locked()
        try:
            s, t = self._load(), self.now()
            c = s.get("lockdown")
            ok = bool(c) and t <= c["expires"] and hmac.compare_digest(c["nonce"].encode(), norm_nonce(nonce).encode())
            if ok:
                del s["lockdown"]
                self._save(s)
            return ok
        finally:
            os.close(fd)

    def status(self, rid):
        fd = self._locked()
        try:
            s = self._load()
            self._expire(s, self.now())
            self._save(s)
            if self._slot(s, rid):
                return "pending"
            return s["done"].get(rid, "unknown")
        finally:
            os.close(fd)
