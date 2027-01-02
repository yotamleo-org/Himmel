p = "scripts/cr/test-pr-check-offbox.sh"
with open(p, encoding="utf-8") as f:
    t = f.read()
old = '! mkdir "$WORK/taken/$c" 2>/dev/null'
assert t.count(old) == 1
with open(p, "w", encoding="utf-8") as f:
    f.write(t.replace(old, '{ [ "$c" = order ] || ! mkdir "$WORK/taken/$c" 2>/dev/null; }'))
