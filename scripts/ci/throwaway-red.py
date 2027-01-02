p = "scripts/cr/test-pr-check-offbox.sh"
with open(p, encoding="utf-8") as f:
    t = f.read()
assert t.count("cat <&0 >") == 1
with open(p, "w", encoding="utf-8") as f:
    f.write(t.replace("cat <&0 >", "cat >"))
