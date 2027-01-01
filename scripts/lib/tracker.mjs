#!/usr/bin/env node
// tracker.mjs — JS mirror of the tracker seam's normalisation.
import fs from 'node:fs';
import { fileURLToPath } from 'node:url';

export function normalizeJiraIssue(d) {
    const f = d.fields || {};
    const fv = Array.isArray(f.fixVersions) && f.fixVersions.length ? f.fixVersions[0].name : '';
    return {
        id: d.key || '',
        title: f.summary || '',
        status: (f.status && f.status.name) || '',
        type: (f.issuetype && f.issuetype.name) || '',
        fix_version: fv || '',
        epic: (f.parent && f.parent.key) || '',
    };
}

const STATUS_WORDS = {
    'In Progress': ['in progress', 'doing', 'wip', 'work in progress'],
    'In Review': ['in review', 'review', 'needs review', 'ready for review', 'under review'],
};

export function githubLabelStatus(name) {
    const words = String(name).toLowerCase().replace(/[^a-z]+/g, ' ').trim().replace(/^(status|state) /, '');
    return Object.keys(STATUS_WORDS).find((s) => STATUS_WORDS[s].includes(words)) || '';
}

const labelNames = (d) => (d.labels || []).map((l) => l.name);

export function normalizeGithubIssue(d) {
    const marks = labelNames(d).map(githubLabelStatus);
    const open = ['In Review', 'In Progress'].find((s) => marks.includes(s)) || 'To Do';
    return {
        id: `#${d.number}`,
        title: d.title || '',
        status: d.state === 'CLOSED' ? 'Done' : open,
        type: 'Issue',
        fix_version: (d.milestone && d.milestone.title) || '',
        epic: '',
        body: d.body || '',
    };
}

export function githubLabelPlan(issue, projectLabels, target) {
    const has = labelNames(issue).filter(githubLabelStatus);
    const drop = has.filter((n) => githubLabelStatus(n) !== target);
    if (!(target in STATUS_WORDS) || has.length > drop.length) return { add: '', make: '', drop };
    const known = projectLabels.map((l) => l.name).find((n) => githubLabelStatus(n) === target);
    const add = known || target.toLowerCase();
    return { add, make: known ? '' : add, drop };
}

export function githubRows(issues, filters) {
    return issues.map(normalizeGithubIssue)
        .filter((i) => filters.every((f) => i[f.slice(0, f.indexOf('='))] === f.slice(f.indexOf('=') + 1)))
        .sort((a, b) => Number(a.id.slice(1)) - Number(b.id.slice(1)));
}

export function parseLocalItem(text) {
    const lines = text.split('\n');
    const out = { id: '', title: '', status: '', type: '', fix_version: '', epic: '', sector: '' };
    if (lines[0] !== '---') return out;
    for (let i = 1; i < lines.length && lines[i] !== '---'; i++) {
        const m = /^([a-z_]+):(?: (.*))?$/.exec(lines[i]);
        if (m && m[1] in out) {
            let v = m[2] === undefined ? '' : m[2];
            if (/^".*"$/.test(v)) { try { v = JSON.parse(v); } catch {} }
            out[m[1]] = v;
        }
    }
    return out;
}

function main(argv) {
    const [cmd, arg, ...rest] = argv;
    const stdin = () => fs.readFileSync(0, 'utf8');
    if (cmd === 'normalize-jira') {
        process.stdout.write(JSON.stringify(normalizeJiraIssue(JSON.parse(stdin()))) + '\n');
    } else if (cmd === 'normalize-github') {
        process.stdout.write(JSON.stringify(normalizeGithubIssue(JSON.parse(stdin()))) + '\n');
    } else if (cmd === 'github-is-issue') {
        process.exit(/\/issues\/\d+$/.test(JSON.parse(stdin()).url) ? 0 : 1);
    } else if (cmd === 'github-labels') {
        const [issue, labels] = stdin().trim().split('\n').map((l) => JSON.parse(l));
        const { add, make, drop } = githubLabelPlan(issue, labels, arg);
        process.stdout.write(`${add}\n${make}\n${drop.join(',')}\n`);
    } else if (cmd === 'github-rows') {
        const filters = [arg, ...rest].filter(Boolean);
        for (const i of githubRows(JSON.parse(stdin()), filters)) process.stdout.write(`${i.id}\t${i.status}\t${i.title}\n`);
    } else if (cmd === 'local-get') {
        process.stdout.write(JSON.stringify(parseLocalItem(fs.readFileSync(arg, 'utf8'))) + '\n');
    } else if (cmd === 'field') {
        const v = JSON.parse(stdin())[arg];
        process.stdout.write(v === undefined || v === null ? '' : String(v));
    } else {
        process.stderr.write('usage: tracker.mjs normalize-jira | normalize-github | github-is-issue | github-labels <status> | github-rows [filter...] | local-get <file> | field <name>\n');
        process.exit(2);
    }
}

if (process.argv[1] === fileURLToPath(import.meta.url)) main(process.argv.slice(2));
