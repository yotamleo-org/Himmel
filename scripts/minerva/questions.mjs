// The questions of `himmelctl minerva start`, and how a user changes them in himmel.conf.
const DOES = ['nothing', 'level2', 'level3', 'try', 'stop', 'off'];
const START_LINES = { large: 200, risky: 50 };

const START = [
  { name: 'same-time', does: 'level3', words: 'Can two things touch the same data at the same time, or must they come in a certain order?', help: 'two tabs save the same form; a second try sends the order twice; a page reads a half written list. Not meant: a page asks a server and waits' },
  { name: 'stays', does: 'level2', words: 'If this goes wrong and you put the old version back, does something stay wrong?', help: 'yes: a message is out, a column is deleted, a settings file was rewritten. no: a wrong word on a page' },
  { name: 'others', does: 'level2', words: 'Does it change what people get who change nothing themselves?', help: 'yes: another start value, a check that now refuses, another form of a file that others read. no: a repair that gives what was promised' },
  { name: 'basis', does: 'stop', answers: ['seen', 'read', 'assumed'], alarm: 'assumed', words: 'What is your idea of the cause, or of the way to build it, based on?', help: 'the weakest part counts. seen: you watched or measured it. read: in the code or the docs. assumed: neither, or somebody told you' },
  { name: 'new', does: 'try', words: 'Does it add something that stands on its own and has never run here before?', help: 'yes: a new screen, a background job, a first connection to a service. no: one more field or option' },
];

const OWN_NAME = /^[a-z][a-z0-9-]{1,30}$/;
const TAKEN = ['lines', 'check', 'today', 'docs', 'level', 'because', 'page', 'reading', 'reader', 'base'];

export function questionsOf(setting) {
  const wrong = [];
  const list = START.map((q) => ({ answers: ['yes', 'no'], alarm: 'yes', ...q }));
  for (const entry of (setting ?? '').split(';').map((e) => e.trim()).filter(Boolean)) {
    const [, name, does, words] = /^([^=:\s]+)\s*=\s*([a-z0-9]+)\s*(?::\s*(.+))?$/.exec(entry) ?? [];
    const at = list.findIndex((q) => q.name === name);
    if (!name) wrong.push(`"${entry}" is not name=what or name=what: words`);
    else if (!DOES.includes(does)) wrong.push(`"${entry}": "${does}" is none of ${DOES.join(', ')}`);
    else if (at >= 0) list[at] = { ...list[at], does, ...(words && { words, help: '' }) };
    else if (!OWN_NAME.test(name) || TAKEN.includes(name)) wrong.push(`"${entry}": the name "${name}" cannot be used`);
    else if (!words) wrong.push(`"${entry}": a question of your own needs its words after a colon`);
    else list.push({ name, does, words, answers: ['yes', 'no'], alarm: 'yes' });
  }
  return { questions: list.filter((q) => q.does !== 'off'), wrong };
}

export function limitsOf(setting) {
  const text = (setting ?? '').trim();
  const [large, risky] = /^\d{1,6}\s+\d{1,6}$/.test(text) ? text.split(/\s+/).map(Number) : [0, 0];
  if (!text) return { limits: START_LINES, wrong: [] };
  if (risky > 0 && risky <= large) return { limits: { large, risky }, wrong: [] };
  return { limits: START_LINES, wrong: [`"${text}" is not two numbers, the larger one first, like "${START_LINES.large} ${START_LINES.risky}"`] };
}
