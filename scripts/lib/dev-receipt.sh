#!/usr/bin/env bash
# standalone-cli: operator — verify saved proof against the proposed PR before pushing
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    here=$(cd "$(dirname "$0")" && pwd -P) || exit 2
    exec bash "$here/../ci/dev-contract.sh" --verify "$@"
fi

dev_receipt_library() {
cat <<'PY'
import fcntl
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
        self.key_path = directory / 'key'
        self.lock = os.open(directory, os.O_DIRECTORY | os.O_NOFOLLOW)
        fcntl.flock(self.lock, (fcntl.LOCK_EX if issue else fcntl.LOCK_SH) | fcntl.LOCK_NB)
        for path in (self.path, self.key_path):
            if os.path.lexists(path):
                private(path)
                if issue:
                    path.unlink()
        if not issue:
            self.key = read_private(self.key_path)
            if len(self.key) != 32:
                raise ValueError('invalid receipt key')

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
        self.key = os.urandom(32)
        with self.key_path.open('xb') as f:
            f.write(self.key)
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
