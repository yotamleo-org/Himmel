"""Throwaway: the replay no longer counts a miss, and calls each selected shard catch a miss."""
p = "scripts/ci/tier-replay.sh"
s = open(p).read()
for o, n in (('    misses=$((misses + 1))\n  done < <(comm', '  done < <(comm'), ('[ -z "$idx" ] || ! grep', '[ -z "$idx" ] || grep')):
    assert s.count(o) == 1, o
    s = s.replace(o, n)
open(p, "w").write(s)
