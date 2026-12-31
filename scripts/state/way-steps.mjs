import { GO_STEPS } from './reducers.mjs';

export const CHIEF = 'the chief', MERGER = 'the agent or the chief', JUDGE = 'the independent reviewer (judge)', AGENT = 'the assigned agent';
const WORDS = {
  reviewed: { said: 'Changes reviewed', next: [AGENT, 'Run the checks'], again: [AGENT, 'Have the changes reviewed again'] },
  'checks-passed': { said: 'Checks passed', next: [AGENT, 'Report ready'], again: [AGENT, 'Run the checks again'] },
  'checks-refused': { said: 'Checks found a problem', next: [AGENT, 'Fix it and run the checks again'], again: [AGENT, 'Run the checks again'] },
  recorded: { said: 'Recording of the change published', next: [AGENT, 'Finish the checks and report ready'], again: [AGENT, 'Record the change again'] },
  ready: { said: 'Agent ready to merge', next: [CHIEF, 'Go through the final checklist'], again: [AGENT, 'Report ready again'] },
  checklist: { said: 'Final checklist done', next: [CHIEF, 'Decide on the go'], again: [CHIEF, 'Go through the final checklist again'] },
  judge: { said: 'Reviewed by the independent reviewer (judge)', next: [CHIEF, 'Sign the go'], again: [JUDGE, 'Review it again'] },
  chief: { said: 'Reviewed by the chief', next: [CHIEF, 'Sign the go'], again: [CHIEF, 'Review it again'] },
  'go-signed': { said: 'Go signed', next: [MERGER, 'Merge it'], again: [CHIEF, 'Sign the go again'] },
  'manual-merge': { said: 'Merged by hand' },
  merged: { said: 'Merged' },
};
const upper = (s) => s.slice(0, 1).toUpperCase() + s.slice(1);
export const wordsOf = (step) =>
  (Object.hasOwn(WORDS, step) && WORDS[step]) || { said: upper(step.replaceAll("-", " ")), next: [CHIEF, "Check what comes next"], again: [CHIEF, "Check what has to be repeated"] };
export function standing(steps) {
  const problem = steps.findLastIndex((s) => s.step === 'checks-refused'), since = steps.slice(problem + 1);
  return problem < 0 || since.some((s) => s.step === 'checks-passed') ? since : steps.slice(problem);
}
export const furthest = (steps) => standing(steps)
  .reduce((a, s) => (a && GO_STEPS.indexOf(a.step) >= GO_STEPS.indexOf(s.step) ? a : s), undefined);
