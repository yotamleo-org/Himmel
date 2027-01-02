#!/usr/bin/env python3
"""Hide lines that name a left-out folder or anything in it, in any spelling: a folder with a .salus
or .salus-profile mark, or one of the listed folders. Text on stdin and stdout.

left_out_paths.py <lists could be read: 1|0> <listed folders, one a line> <folder of the session> [drop|inside|note]
inside: no text, exit 0 when the folder of the session is left out, else 10
note: also say once that a folder was left out; 'note 1' when a line was dropped before
"""
import functools
import html
import os
import re
import sys
import unicodedata
from urllib.parse import unquote

GONE = '(folder left out)'
SAID = 'This session also worked in a private folder. Its name is left out here on purpose.'
PREFIX = re.compile(r'(?:> |- )*(?:(?:date|repo|branch|worktree|session_id|source): )?')
IN_EVERY_NOTE = re.compile(
    r'## (?:Summary|Decisions|Files Touched|Commands|Follow-ups|Raw Conversation|Lessons)|_None\._|```(?:bash|jsonl)'
    r'|type: session|tags:|  - (?:session|autocapture)|> \[!note\]- Raw conversation|> _Transcript unavailable\._'
    r'|(?:ai-first|crystallized|crystallized_at|duration_minutes|files_touched): ?(?:true|false|[0-9TZ:.-]*)|'
    + re.escape(SAID))
HOME = os.path.expanduser('~')
BEFORE = r'(?<![^\W_])(?<![^\W_][-_])'
AFTER = r'(?![^\W_]|[-_.][^\W_])'
NOTHING = re.compile(r'(?!)')
LIKE_A_PATH = re.compile(r'[^\W_]/|/[^\W_]|[^\W_]\.[^\W_]{1,8}' + AFTER)
SAME = {ord(a): b for group, b in (('\u2044\u2215', '/'), ('\u2010\u2011\u2012\u2013\u2014', '-'), ('\u2018\u2019', "'"),
                                   ('\u00ad\u200b\u200c\u200d\u200e\u200f\u2060\ufeff', '')) for a in group}


def plain(text):
    """One spelling for what looks the same: letters, dashes, quotes, spaces, large and small."""
    text = re.sub('[\0\ud800-\udfff]', '\ufffd', text)
    if not text.isascii():
        text = unicodedata.normalize('NFKC', text.translate(SAME))
    return re.sub(r'\s+', ' ', text).casefold()


def from_bytes(found):
    return bytes(int(n, 8) for n in re.findall(r'[0-7]{3}', found[0])).decode('utf-8', 'replace')


def at_home(text):
    text = text.replace('${HOME}', HOME).replace('$HOME', HOME)
    return re.sub(r'(?<![\w/])~(?=/)', lambda _: HOME, text)


def readings(line):
    """The line as it stands, and as a shell, git, JSON, a web address or a page would read it."""
    found = {line}
    if '%' in line or '&' in line:
        found.add(unquote(html.unescape(line)))
    for text in list(found):
        if '\\' in text:
            found.add(re.sub(r'\\+', '/', text))
            text = re.sub(r'(?:\\+[0-3][0-7]{2})+', from_bytes, text)
            text = re.sub(r'\\+u([0-9a-fA-F]{4})', lambda c: chr(int(c[1], 16)), text)
            text = text.encode('utf-16', 'surrogatepass').decode('utf-16', 'replace')
            text = re.sub(r'\\+[nrt]', ' ', text)
            found.update((re.sub(r'\\+', '/', text), re.sub(r'\\+', '', text)))
    for text in list(found):
        if '*' in text or '`' in text:
            found.add(re.sub(r'[*`]+', '', text))
    return {plain(at_home(text)) for text in found}


def one_of(names):
    """A pattern for any of the names that stays fast with thousands of them."""
    def branch(words):
        first, last = words[0], words[-1]
        start = first[:next((i for i, (a, b) in enumerate(zip(first, last)) if a != b), len(first))]
        rest, ends = {}, False
        for word in words:
            word = word[len(start):]
            if word:
                rest.setdefault(word[0], []).append(word)
            else:
                ends = True
        if not rest:
            return re.escape(start)
        return re.escape(start) + '(?:' + '|'.join(branch(w) for w in rest.values()) + ')' + ('?' if ends else '')
    names = sorted({n for n in names if n})
    return '(?:' + branch(names) + ')' if names else '(?!)'


class Folders:
    def __init__(self, known, listed, session):
        self.known = known
        self.left_out = functools.lru_cache(maxsize=None)(self._left_out)
        self.inside = functools.lru_cache(maxsize=None)(self._inside)
        self.is_folder = functools.lru_cache(maxsize=None)(os.path.isdir)
        listed = [os.path.expanduser(line) for line in listed.split('\n') if line]
        self.listed = {os.path.normpath(f) for line in listed for f in (line, os.path.realpath(line))}
        self.session = os.path.normpath(session) if session else ''
        top = self.session
        while top and not os.path.lexists(os.path.join(top, '.git')):
            top = os.path.dirname(top) if os.path.dirname(top) != top else ''
        self.project = top if top != HOME else ''
        self.bases = list(dict.fromkeys(b for b in (self.session, top) if b))
        self.names = NOTHING
        self.starts = []

    def look_around(self):
        """The names of the left-out folders in the project, and where a path can start."""
        names = []
        for folder, below, _ in os.walk(self.project) if self.project else ():
            here = [n for n in below if self.left_out(os.path.join(folder, n))]
            names += here
            below[:] = [n for n in below if n not in here and n not in ('.git', 'node_modules')
                        and not os.path.islink(os.path.join(folder, n))]
        tails = []
        for folder in (f for f in self.listed if f.startswith('/') and f != '/'):
            if any(folder.startswith(base + '/') for base in self.bases):
                names.append(os.path.basename(folder))
            tails += [folder, '/'.join(folder.split('/')[-2:])]
        names = [n for n in map(plain, names) if re.search(r'[^\W_]', n)]
        self.names = re.compile(BEFORE + one_of(names + [plain(t) for t in tails]) + AFTER)
        for base in dict.fromkeys([*self.bases, HOME]):
            first = one_of(self.inside(base)[1])
            need = '(?=/)' if base == HOME and base not in self.bases else ''
            self.starts.append((base, re.compile(BEFORE + '(?=' + first + AFTER + need + ')')))
        self.starts.append(('/', re.compile('(?=/' + one_of(self.inside('/')[1]) + AFTER + ')')))

    def _left_out(self, folder):
        up = os.path.dirname(folder)
        if folder in self.listed or (up != folder and self.left_out(up)):
            return True
        if not self.is_folder(up):
            return False
        if any(os.path.lexists(os.path.join(folder, mark)) for mark in ('.salus', '.salus-profile')):
            return True
        if os.path.islink(folder):
            real = os.path.realpath(folder)
            return not os.path.islink(real) and self.left_out(real)
        git = os.path.join(folder, '.git')
        if os.path.isfile(git):
            with open(git, encoding='utf-8', errors='replace') as link:
                main_folder, found, _ = link.read().partition('/.git/worktrees/')
            return bool(found) and self.left_out(os.path.normpath(main_folder.removeprefix('gitdir: ')))
        return False

    def _inside(self, folder):
        """The folders in a folder: a pattern for their names, and their real names."""
        real = {}
        try:
            with os.scandir(folder) as found:
                for entry in found:
                    if entry.is_dir():
                        real.setdefault(plain(entry.name), []).append(entry.name)
        except OSError:
            pass
        return re.compile(one_of(real) + AFTER), real

    def leads_to_one(self, text, at, folder):
        """True when the path that starts there goes through a left-out folder."""
        here = [folder]
        while True:
            while text.startswith('/', at):
                at += 1
            step = re.compile(r'\.\.?(?=/|$)').match(text, at)
            if step:
                here = [os.path.dirname(f) for f in here] if step[0] == '..' else here
                at = step.end()
                continue
            found = [(m, [os.path.join(f, n) for n in self.inside(f)[1][m[0]]])
                     for f in here for m in [self.inside(f)[0].match(text, at)] if m]
            if not found:
                name = re.compile(r'[^/\s"\'`]{1,255}').match(text, at)
                return bool(name) and any(self.left_out(os.path.join(f, name[0])) for f in here)
            at = max(m.end() for m, _ in found)
            here = [f for m, folders in found if m.end() == at for f in folders]
            if any(self.left_out(f) for f in here):
                return True
            if not text.startswith('/', at):
                return False

    def in_line(self, line):
        for text in readings(line):
            if not self.known and LIKE_A_PATH.search(text):
                return True
            if self.names.search(text):
                return True
            if any(self.leads_to_one(text, m.start(), base) for base, start in self.starts for m in start.finditer(text)):
                return True
            if any(self.leads_to_one(text, m.start(), base) for base in self.bases
                   for m in re.finditer(r'(?<![^\W_])\.\./', text)):
                return True
        return False


def main():
    folders = Folders(sys.argv[1] == '1', sys.argv[2], sys.argv[3])
    if sys.argv[4:] == ['inside']:
        sys.exit(0 if sys.argv[3] and folders.left_out(os.path.normpath(sys.argv[3])) else 10)
    folders.look_around()
    drop = sys.argv[4:] == ['drop']
    for stream in (sys.stdin, sys.stdout):
        stream.reconfigure(encoding='utf-8', errors='surrogateescape', newline='')
    last = ''
    lines = []
    hidden = sys.argv[5:] == ['1']
    for line in sys.stdin:
        start = PREFIX.match(line)[0]
        if not IN_EVERY_NOTE.fullmatch(line.rstrip('\r\n')) and folders.in_line(line[len(start):]):
            hidden = True
            if drop:
                continue
            line = start + GONE + '\n'
            if line == last:
                continue
        last = line
        lines.append(line)
    if sys.argv[4:5] == ['note'] and hidden and folders.known and SAID + '\n' not in lines and '## Summary\n' in lines:
        at = lines.index('## Summary\n')
        lines[at:at] = [SAID + '\n', '\n']
    sys.stdout.writelines(lines)


main()
