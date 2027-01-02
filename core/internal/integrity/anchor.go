package integrity

import (
	"errors"
	"maps"
)

func (c *Checker) onAnchorLine(r *Record, tip, rel, blob string) (bool, error) {
	atTip, ok, err := c.inRecorded(r, "rev-parse", "--verify", "--quiet", tip+":"+rel)
	if err != nil {
		return false, err
	}
	if ok && atTip == blob {
		return true, nil
	}
	hit, ok, err := c.inRecorded(r, "log", "--full-history", "--find-object="+blob, "--format=%H", "-n", "1", tip, "--", ":(top)"+rel)
	if err == nil && !ok {
		err = errors.New("git could not read the history of the file")
	}
	return err == nil && hit != "", err
}

// releaseHasBytes is the release-channel rule: the newest local release tag on
// the channel, itself on the anchor line, holds exactly these bytes.
func (c *Checker) releaseHasBytes(r *Record, tip, rel, actual string) bool {
	commit := c.releaseCommit(r)
	if commit == "" {
		return false
	}
	if _, ok, err := c.inRecorded(r, "merge-base", "--is-ancestor", commit, tip); err != nil || !ok {
		return false
	}
	got, ok, err := c.inRecorded(r, "rev-parse", "--verify", "--quiet", commit+":"+rel)
	return err == nil && ok && got == actual
}

// locked reloads the record under its lock. A reload that fails is a deny,
// never a silent fall back to the cached record.
func (c *Checker) locked(rel, actual string, no func(string) Verdict) (cur *Record, done *Verdict, unlock func()) {
	unlock, err := c.lock()
	if err != nil {
		fresh, ferr := c.load()
		if ferr == nil && fresh != nil && fresh.Pins[rel] == actual {
			c.record = fresh
			return nil, &Verdict{OK: true}, nil
		}
		v := no(err.Error())
		return nil, &v, nil
	}
	fresh, err := c.load()
	if err != nil || fresh == nil {
		unlock()
		why := "the record vanished under its lock"
		if err != nil {
			why = err.Error()
		}
		v := no(why)
		return nil, &v, nil
	}
	if fresh.Pins[rel] == actual {
		unlock()
		c.record = fresh
		return nil, &Verdict{OK: true}, nil
	}
	if !fresh.v2() {
		unlock()
		v := no("the record lost its anchor")
		return nil, &v, nil
	}
	return fresh, nil, unlock
}

// resolveMismatch re-pins a drifted file only to the anchor tip's bytes (or
// the channel release's), only while the session anchor is still on the
// line, and only when the old pin was on it too.
func (c *Checker) resolveMismatch(r *Record, rel, actual string) Verdict {
	if !r.v2() {
		return deny(rel, "")
	}
	cur, done, unlock := c.locked(rel, actual, func(why string) Verdict { return deny(rel, why) })
	if done != nil {
		return *done
	}
	defer unlock()
	pinnedBlob := cur.Pins[rel]
	if pinnedBlob == "" {
		return deny(rel, "")
	}
	tip, ok, err := c.inRecorded(cur, "rev-parse", "--verify", "--quiet", cur.AnchorRef)
	if err != nil {
		return deny(rel, err.Error())
	}
	if !ok || tip == "" {
		return deny(rel, "the anchor ref "+cur.AnchorRef+" could not be resolved")
	}
	atTip, _, err := c.inRecorded(cur, "rev-parse", "--verify", "--quiet", tip+":"+rel)
	if err != nil {
		return deny(rel, err.Error())
	}
	if atTip != actual && !c.releaseHasBytes(cur, tip, rel, actual) {
		return deny(rel, offAnchorTip)
	}
	if _, ok, err := c.inRecorded(cur, "merge-base", "--is-ancestor", cur.Anchor, tip); err != nil || !ok {
		return deny(rel, "anchor rewind")
	}
	if on, err := c.onAnchorLine(cur, tip, rel, pinnedBlob); err != nil {
		return deny(rel, err.Error())
	} else if !on {
		return deny(rel, pinOffLine)
	}
	next := *cur
	next.Pins = maps.Clone(cur.Pins)
	next.Pins[rel] = actual
	next.Anchor = tip
	if err := c.persist(&next); err != nil {
		return deny(rel, "could not persist the re-pin under "+c.Dir)
	}
	return Verdict{OK: true}
}

// adoptUnpinned accepts, and pins, a file outside the pinned set only when
// its bytes are on the anchor line.
func (c *Checker) adoptUnpinned(r *Record, rel, actual string) Verdict {
	no := func(why string) Verdict {
		return deny(rel, sourcedDeny+"no session pin vouches for this file ("+why+")")
	}
	if !r.v2() {
		return no("the session record has no anchor line")
	}
	cur, done, unlock := c.locked(rel, actual, no)
	if done != nil {
		return *done
	}
	defer unlock()
	if cur.Pins[rel] != "" {
		return no("a pin for it appeared with other bytes")
	}
	tip, ok, err := c.inRecorded(cur, "rev-parse", "--verify", "--quiet", cur.AnchorRef)
	if err != nil || !ok || tip == "" {
		return no("the anchor ref " + cur.AnchorRef + " could not be resolved")
	}
	if on, err := c.onAnchorLine(cur, tip, rel, actual); err != nil || !on {
		return no("it is on no commit of the anchor line")
	}
	next := *cur
	next.Pins = maps.Clone(cur.Pins)
	next.Pins[rel] = actual
	if err := c.persist(&next); err != nil {
		return no("could not persist its pin under " + c.Dir)
	}
	return Verdict{OK: true}
}
