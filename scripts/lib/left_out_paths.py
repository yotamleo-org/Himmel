#!/usr/bin/env python3
"""Hide lines that name a left-out folder or anything in it: a folder with a .salus
or .salus-profile mark, or one of the listed folders. Text on stdin and stdout.

left_out_paths.py <lists could be read: 1|0> <listed folders, one a line> <folder of the session> [drop]
"""
import functools
import os
import re
import sys

GONE = '(folder left out)'
TOKEN = re.compile(r'(?:\\+ |[^\s"\'`()<>|;&=,\[\]{}:\\])+')
QUOTED = re.compile(r'(["\'`])(.+?)\1')
PLAIN = re.compile(r'[^/\s"\'`\\]{1,255}')
PREFIX = re.compile(r'(?:> |- )*(?:(?:date|repo|branch|worktree|session_id|source): )?')
HOME = os.path.expanduser('~')


class Folders:
    def __init__(self, known, listed, session):
        self.known = known
        self.left_out = functools.lru_cache(maxsize=None)(self._left_out)
        self.names_one = functools.lru_cache(maxsize=None)(self._names_one)
        self.spaced = functools.lru_cache(maxsize=None)(self._spaced)
        self.is_folder = functools.lru_cache(maxsize=None)(os.path.isdir)
        listed = [os.path.expanduser(line) for line in listed.split('\n') if line]
        self.listed = {f for line in listed for f in (line, os.path.realpath(line))}
        self.in_text = [re.compile(re.escape(f) + r'(?![\w-]|\.\w)') for f in self.listed if f != '/']
        self.bases = [session] if session else []
        top = session
        while top and not os.path.lexists(os.path.join(top, '.git')):
            top = os.path.dirname(top) if os.path.dirname(top) != top else ''
        if top and top != session:
            self.bases.append(top)

    def _left_out(self, folder):
        if folder in self.listed or any(os.path.lexists(os.path.join(folder, m)) for m in ('.salus', '.salus-profile')):
            return True
        git = os.path.join(folder, '.git')
        if os.path.isfile(git):
            with open(git, encoding='utf-8', errors='replace') as link:
                main, found, _ = link.read().partition('/.git/worktrees/')
            if found and self.left_out(os.path.normpath(main.removeprefix('gitdir: '))):
                return True
        up = os.path.dirname(folder)
        return up != folder and self.left_out(up)

    def _names_one(self, word):
        word = re.sub(r'\\+ ', ' ', word).rstrip('.,!?')
        if '\0' in word or not re.search(r'\w', word):
            return False
        word = os.path.expanduser(word)
        like_a_path = '/' in word or re.search(r'\w\.\w{1,8}$', word)
        if not self.known:
            return bool(like_a_path)
        for base in [''] if word.startswith('/') else self.bases:
            path = os.path.normpath(os.path.join(base, word))
            if not like_a_path and not os.path.isdir(path):
                continue
            if self.left_out(path) or self.left_out(os.path.realpath(path)):
                return True
        return False

    def _spaced(self, folder):
        try:
            with os.scandir(folder) as found:
                return sorted((e.name for e in found if ' ' in e.name and e.is_dir()), key=len, reverse=True)
        except OSError:
            return []

    def starts_with_one(self, text, start):
        """True when a path through a left-out folder starts there; its names may hold spaces."""
        for folder in ['/'] if text.startswith('/', start) else self.bases:
            at = start
            while True:
                while text.startswith('/', at):
                    at += 1
                plain = PLAIN.match(text, at)
                name = next((n for n in self.spaced(folder) if text.startswith(n, at)
                             and not re.match(r'[\w-]', text[at + len(n):at + len(n) + 1])), plain and plain[0])
                if not name:
                    break
                folder = os.path.normpath(os.path.join(folder, name))
                at += len(name)
                if not self.is_folder(folder):
                    break
                if self.left_out(folder) or self.left_out(os.path.realpath(folder)):
                    return True
                if not text.startswith('/', at):
                    break
        return False

    def in_line(self, line):
        line = line.replace('${HOME}', HOME).replace('$HOME', HOME)
        line = re.sub(r'(?<![\w/])~(?=/)', lambda _: HOME, line)
        for text in {line, re.sub(r'\\+[nrt]', ' ', line), re.sub(r'\\+', '/', line)}:
            if any(f.search(text) for f in self.in_text):
                return True
            words = TOKEN.findall(text) + [q[2] for q in QUOTED.finditer(text) if '/' in q[2]]
            if any(self.names_one(w) for w in words):
                return True
            if ' ' in text and any(self.starts_with_one(text, t.start()) for t in TOKEN.finditer(text)):
                return True
        return False


def main():
    folders = Folders(sys.argv[1] == '1', sys.argv[2], sys.argv[3])
    drop = sys.argv[4:] == ['drop']
    for stream in (sys.stdin, sys.stdout):
        stream.reconfigure(encoding='utf-8', errors='surrogateescape', newline='')
    last = ''
    for line in sys.stdin:
        if folders.in_line(line) or (drop and folders.names_one(line.rstrip('\r\n'))):
            if drop:
                continue
            line = PREFIX.match(line)[0] + GONE + '\n'
            if line == last:
                continue
        last = line
        sys.stdout.write(line)


main()
