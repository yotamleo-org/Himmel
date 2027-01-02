#!/usr/bin/env python3
"""Hide lines that name a left-out folder or anything in it: a folder with a .salus
or .salus-profile mark, or one of the listed folders. Text on stdin and stdout.

left_out_paths.py <lists could be read: 1|0> <listed folders, one a line> <folder of the session> [drop|inside]
inside: no text, exit 0 when the folder of the session is left out, else 10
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
        self.goes_on = functools.lru_cache(maxsize=None)(self._goes_on)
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

    def _names_one(self, word):
        word = re.sub(r'\\+ ', ' ', word).rstrip('.,!?')
        if '\0' in word or not re.search(r'\w', word):
            return False
        word = os.path.expanduser(word)
        like_a_path = '/' in word or re.search(r'\w\.\w{1,8}$', word)
        if not self.known:
            return bool(like_a_path)
        for base in [''] if word.startswith('/') else self.bases:
            path = '/'.join(os.path.normpath(os.path.join(base, word)).split('/')[:100])
            if not like_a_path and not os.path.isdir(path):
                continue
            if self.left_out(path):
                return True
        return False

    def _spaced(self, folder):
        try:
            with os.scandir(folder) as found:
                return sorted((e.name for e in found if ' ' in e.name and e.is_dir()), key=len, reverse=True)
        except OSError:
            return []

    def _goes_on(self, word):
        """True when the word can be the start of a folder name with a space in it."""
        for base in [''] if word.startswith('/') else self.bases:
            folder, _, start = os.path.join(base, word).rpartition('/')
            if any(n.startswith(start) for n in self.spaced(os.path.normpath(folder or '/'))):
                return True
        return False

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
                if self.left_out(folder):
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
            words = {q[2] for q in QUOTED.finditer(text) if '/' in q[2]}
            words.update(TOKEN.findall(text))
            if any(self.names_one(w) for w in words):
                return True
            if any(self.goes_on(w) for w in words) and any(
                    self.starts_with_one(text, t.start()) for t in TOKEN.finditer(text) if self.goes_on(t[0])):
                return True
        return False


def main():
    folders = Folders(sys.argv[1] == '1', sys.argv[2], sys.argv[3])
    if sys.argv[4:] == ['inside']:
        sys.exit(0 if sys.argv[3] and folders.left_out(os.path.normpath(sys.argv[3])) else 10)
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
