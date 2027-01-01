import { GO_STEPS } from './reducers.mjs';
import { loadGlossary, uiWordName } from '../lib/ui-names.mjs';

/** The words of a role and of a step come from the one list, scripts/lib/ui-names.json. */
const NAMES = loadGlossary(), LABEL = NAMES.stepLabels, role = (word) => `the ${uiWordName(word, NAMES)}`;
export const CHIEF = role('chief'), MERGER = `the agent or ${CHIEF}`, JUDGE = role('judge'), AGENT = role('worker');
const WORDS = {
  reviewed: { said: 'Changes reviewed', next: [AGENT, 'Run the checks'], again: [AGENT, 'Have the changes reviewed again'] },
  'checks-passed': { said: 'Checks passed', next: [AGENT, 'Report ready'], again: [AGENT, 'Run the checks again'] },
  'checks-refused': { said: 'Checks found a problem', next: [AGENT, 'Fix it and run the checks again'], again: [AGENT, 'Run the checks again'] },
  recorded: { said: 'Recording of the change published', next: [AGENT, 'Finish the checks and report ready'], again: [AGENT, 'Record the change again'] },
  ready: { said: LABEL['go/ready'], next: [CHIEF, 'Go through the final checklist'], again: [AGENT, 'Report ready again'] },
  checklist: { said: `${LABEL['go/check']} done`, next: [CHIEF, 'Decide on the go'], again: [CHIEF, 'Go through the final checklist again'] },
  judge: { said: `Reviewed by ${JUDGE}`, next: [CHIEF, 'Sign the go'], again: [JUDGE, 'Review it again'] },
  chief: { said: `Reviewed by ${CHIEF}`, next: [CHIEF, 'Sign the go'], again: [CHIEF, 'Review it again'] },
  'go-signed': { said: LABEL['go/signed'], next: [MERGER, 'Merge it'], again: [CHIEF, 'Sign the go again'] },
  'manual-merge': { said: 'Merged by hand' },
  merged: { said: LABEL['done/merged'] },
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
