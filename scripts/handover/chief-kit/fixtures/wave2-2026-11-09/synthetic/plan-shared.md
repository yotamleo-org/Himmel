<!-- synthetic: a Files-block plan whose two tasks share every path but one, so only the unshared path decides (R4s) -->
# Shared-path fixture plan

## Task 1 — first pass

**Files:**
- Modify: `scripts/config-ui/a.py`
- Test: `scripts/config-ui/t.sh`

## Task 2 — second pass

**Files:**
- Modify: `scripts/config-ui/a.py`
- Create: `scripts/config-ui/b.py`
- Test: `scripts/config-ui/t.sh`
