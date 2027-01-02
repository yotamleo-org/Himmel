"""Throwaway: the migration says it took moved lines out, and leaves them in the file."""
p = "scripts/setup/migrate-env.sh"
s = open(p).read()
o = '''> "$work/scrub.new" && replace_file "$work/scrub.new" "$2"'''
assert s.count(o) >= 1
open(p, "w").write(s.replace(o, '> "$work/scrub.new"'))
