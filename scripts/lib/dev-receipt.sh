#!/usr/bin/env bash
# Source from the trusted anchor. Keep issuance and execution in one isolated
# Python process. There is deliberately no "sign this JSON" command.
dev_receipt_library() {
cat <<'PY'
import hashlib
import hmac
import json
import os
from pathlib import Path
import stat
import tempfile


def digest(data):
    return hashlib.sha256(data).hexdigest()


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(',', ':')).encode()


def private(path, directory=False):
    st = path.lstat()
    mode = stat.S_IFDIR | 0o700 if directory else stat.S_IFREG | 0o600
    if (st.st_uid != os.getuid() or st.st_mode != mode or
            (not directory and st.st_nlink != 1)):
        raise ValueError(f'expected private receipt storage, remove unsafe {path}')


def read_private(path):
    private(path)
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), 'rb') as f:
        return f.read()


class Receipt:
    def __init__(self, gitdir, issue):
        directory = gitdir / 'dev-contract'
        if issue:
            directory.mkdir(mode=0o700, exist_ok=True)
        private(directory, True)
        self.path = directory / 'receipt.json'
        key = directory / 'key'
        if issue and not os.path.lexists(key):
            with key.open('xb') as f:
                f.write(os.urandom(32))
        self.key = read_private(key)
        if len(self.key) != 32:
            raise ValueError('invalid receipt key')
        if os.path.lexists(self.path):
            private(self.path)
            if issue:
                self.path.unlink()  # a failed repeat cannot leave a green result

    def seal(self, inputs, completed):
        if sorted(completed) != sorted(inputs['required']):
            raise ValueError('missing mandatory checks, rerun the contract')
        for name, row in completed.items():
            if row['exit'] != 0 or row['head'] != inputs['H'] or row['status'] != 'passed':
                raise ValueError(f'incomplete receipt for {name}')
        payload = dict(inputs=inputs, completed=completed)
        mac = hmac.digest(self.key, encode(payload), 'sha256').hex()
        return encode(dict(payload, mac=mac)) + b'\n'

    def issue(self, inputs, completed):
        data = self.seal(inputs, completed)
        with tempfile.NamedTemporaryFile(dir=self.path.parent, delete=False) as f:
            f.write(data)
        os.replace(f.name, self.path)

    def verify(self, inputs):
        data = read_private(self.path)
        expected = self.seal(inputs, json.loads(data)['completed'])
        if not hmac.compare_digest(data, expected):
            raise ValueError('stale or tampered receipt, rerun without --verify')
PY
}
