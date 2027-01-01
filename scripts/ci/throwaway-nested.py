import collections
import re
import sys

own = sys.argv[2]
at = re.compile(r'\++@([\d.]+) (\S*):(\d+) (\d*) ?@ (.*)')
by_line, by_file, by_block = collections.Counter(), collections.Counter(), collections.Counter()
count, text = collections.Counter(), {}
last = None
block = 0
for row in open(sys.argv[1], errors='replace'):
    m = at.match(row)
    if not m:
        continue
    now = float(m[1])
    if last:
        gap = max(0.0, now - last[0])
        by_line[last[1]] += gap
        by_file[last[1][0]] += gap
        by_block[block] += gap
    key = (m[2], int(m[3]))
    count[key] += 1
    text.setdefault(key, m[5][:110])
    if m[2] == own:
        block = (int(m[4]) if m[4] not in ('', '0') else int(m[3])) // 50 * 50
    last = (now, key)
print('FILES ' + ' | '.join(f'{k} {v:.0f}s' for k, v in by_file.most_common(14)))
for k, v in by_line.most_common(30):
    print(f'L {v:7.1f}s {count[k]:6}x {k[0]}:{k[1]} {text[k]}')
print('BLOCKS ' + ' '.join(f'{k}:{v:.0f}' for k, v in sorted(by_block.items()) if v >= 2))
