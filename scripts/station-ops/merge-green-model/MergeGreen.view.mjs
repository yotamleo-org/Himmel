export const title = 'One change in the merge service';
export const state = (v) => {
  if (v.merged) return v.late ? 'On main in spite of a hold' : 'On main';
  if (v.pc !== 'idle') return v.hold ? 'Being looked at, on hold' : 'Being looked at';
  if (v.note) return v.hold ? 'Handed in, on hold' : 'Handed in';
  return 'Given back';
};
export const group = (v) => (v.merged ? 'main' : v.hold ? 'hold' : v.note ? 'waits' : 'back');
export const colors = { main: 'teal', hold: 'yellow', waits: 'blue', back: 'tan' };
export const step = (action, from, to) => ({ Push: 'the builder pushes a new version', Add: 'handed in again', Hold: 'somebody sets a hold', Start: to.note ? 'a round begins' : 'the round gives it back',
  Ask: 'GitHub answers', GiveBack: 'the round gives it back', Merge: to.merged ? 'the round merges it' : 'the round does not merge' })[action];
