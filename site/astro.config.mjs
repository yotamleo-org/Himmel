import { defineConfig } from 'astro/config';
import starlight from '@astrojs/starlight';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { remarkDocs } from './src/plugins/remark-docs.mjs';
import { SITE_ORIGIN, REPO_URL } from './src/urls.mjs';
import { readAllowlist } from './src/loaders/docs-loader.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const DOCS = path.resolve(here, '../docs');
const BASE = '/Himmel';
const ALLOW = readAllowlist(path.join(here, 'allowlist.txt'));
const HTML_PASSTHROUGH = ['adoption-trail.html', 'adoption-trail-levels.html', 'adoption-trail-questions.html','guide/installer-journey.html', 'guide/loops-and-graphs.html', 'guide/how-a-change-ships.html', 'internals/page-design/example.html'];
const GUIDE_ASSETS = ['guide/how-a-change-ships/tokens.css', 'guide/how-a-change-ships/how-a-change-ships.js', 'guide/how-a-change-ships/how-a-change-ships.css', 'internals/page-design/page.js'];
const UI = path.join(DOCS, '../scripts/config-ui/public');

const RAW_FILES = [
  ...ALLOW,
  'setup/settings-template.json',
  ...fs.readdirSync(path.join(DOCS, 'setup/profiles')).filter((f) => f.endsWith('.json')).map((f) => `setup/profiles/${f}`),
];

const PICTURES = fs.readdirSync(path.join(DOCS, 'assets')).filter((f) => /^architecture-.*\.png$/.test(f));

const copyPassthrough = {
  name: 'copy-passthrough',
  hooks: {
    'astro:build:done': ({ dir }) => {
      for (const rel of [...HTML_PASSTHROUGH, ...GUIDE_ASSETS, ...RAW_FILES]) {
        const out = path.join(fileURLToPath(dir), rel);
        fs.mkdirSync(path.dirname(out), { recursive: true });
        fs.copyFileSync(path.join(DOCS, rel), out);
      }
      const example = path.join(fileURLToPath(dir), 'internals/page-design');
      fs.cpSync(path.join(UI, 'fonts'), path.join(example, 'ui/fonts'), { recursive: true });
      for (const [from, name] of [[UI, 'tokens.css'], [UI, 'theme.css'], [path.join(DOCS, 'internals/page-design'), 'page.css'], [path.join(DOCS, 'internals/page-design'), 'example.html']]) {
        const text = fs.readFileSync(path.join(from, name), 'utf8').replaceAll('../../../scripts/config-ui/public/', 'ui/').replaceAll('url("/fonts/', 'url("fonts/');
        fs.writeFileSync(path.join(example, from === UI ? 'ui' : '', name), text);
      }
      const pictures = path.join(fileURLToPath(dir), 'architecture/assets');
      fs.mkdirSync(pictures, { recursive: true });
      for (const f of PICTURES) fs.copyFileSync(path.join(DOCS, 'assets', f), path.join(pictures, f));
    },
  },
};

const PELE_THEME = [
  '--pele-bg: var(--sl-color-bg)',
  '--pele-fg: var(--sl-color-text)',
  '--pele-muted: var(--sl-color-gray-3)',
  '--pele-line: var(--sl-color-gray-3)',
  '--pele-surface: var(--sl-color-accent-low)',
  '--pele-surface-alt: var(--sl-color-gray-6)',
  '--pele-border: var(--sl-color-gray-5)',
  '--pele-accent: var(--sl-color-accent)',
  '--pele-font: var(--sl-font)',
  '--pele-radius: 6px',
].join(';');

const diagrams = {
  name: 'pele-inject',
  hooks: {
    'astro:config:setup': ({ injectScript }) => {
      injectScript('page', `
const blocks = document.querySelectorAll('pre.mermaid');
if (blocks.length) import('pele/lazy').then(({ mountAsync }) => {
  for (const pre of blocks) {
    const box = document.createElement('div');
    box.className = 'pele-diagram';
    box.style.cssText = ${JSON.stringify(PELE_THEME)};
    pre.replaceWith(box);
    mountAsync(box, pre.textContent).catch((e) => { box.replaceWith(pre); console.error(e); });
  }
});
`);
    },
  },
};

export default defineConfig({
  site: SITE_ORIGIN,
  base: BASE,
  redirects: { '/adoption-trail': `${BASE}/adoption-trail.html`, '/guide/dev-graph': `${BASE}/guide/how-a-change-ships.html`, '/guide/how-a-change-ships': `${BASE}/guide/how-a-change-ships.html`, '/why-himmel': `${BASE}/`, '/jarvis-subsystems': `${BASE}/handover/running-a-chief/` },
  markdown: { remarkPlugins: [[remarkDocs, { base: BASE, allow: ALLOW, html: HTML_PASSTHROUGH }]] },
  integrations: [
    starlight({
      title: 'himmel',
      customCss: ['./src/styles/tokens.css', './src/styles/starlight-map.css'],
      sidebar: [
        {
          label: 'Start',
          items: [
            { label: 'First steps', slug: 'getting-started' },
            { label: 'Install on your project', slug: 'setup/install' },
            { label: 'What holds for your agent', slug: 'what-holds-for-your-agent' },
            { label: 'Settings', slug: 'guide/settings' },
            { label: 'Update', slug: 'setup/update' },
            { label: 'Take himmel out', slug: 'setup/uninstall' },
            { label: 'Something is wrong', slug: 'troubleshooting' },
          ],
        },
        {
          label: 'Guardrails',
          items: [
            { label: 'The daily loop', slug: 'daily-loop' },
            { label: 'Cross-family code review', slug: 'guide/second-model-review' },
            { label: 'How a change ships', link: '/guide/how-a-change-ships.html' },
            { label: 'Every guardrail', slug: 'every-guardrail' },
            { label: 'When a guardrail stops you', slug: 'internals/stuck-playbook' },
          ],
        },
        {
          label: 'Many agents in T3 Code',
          items: [
            { label: 'Lead agent and workers', slug: 'guide/lead-and-worker' },
            { label: 'The chief and its workers', slug: 'handover/running-a-chief' },
            { label: 'Unattended runs', slug: 'handover/afk-mode' },
            { label: 'Meet the team', slug: 'team' },
            { label: 'Usage and cost', slug: 'token-economy' },
            { label: 'The local dashboard', slug: 'ui' },
            { label: 'Scheduled jobs', slug: 'cadences' },
          ],
        },
        {
          label: 'Second brain',
          items: [
            { label: 'Overview', slug: 'luna' },
            { label: 'Compounding loop', slug: 'luna/compounding' },
            { label: 'End-session wiki', slug: 'luna/end-session-wiki' },
            { label: 'Session note schema', slug: 'luna/end-session-wiki-schema' },
            { label: 'Google Health connector', slug: 'luna/google-health-connector-setup' },
            { label: 'PR-lane guard', slug: 'luna/pr-lane-guard' },
            { label: 'Handover notes', slug: 'internals/handover-system' },
          ],
        },
        {
          label: 'Look things up',
          items: [
            { label: 'Slash commands', slug: 'commands-catalog' },
            { label: 'The himmelctl command', slug: 'himmelctl' },
            { label: 'Every setting', slug: 'config-settings' },
            { label: 'Settings & configuration', slug: 'configuration' },
            { label: 'Jira integration', slug: 'internals/jira-plugin' },
            { label: 'What changes on your machine', slug: 'setup/footprint' },
            { label: 'Install profiles', slug: 'setup/profiles' },
            { label: 'Profiles for a session', slug: 'profiles' },
            { label: 'Updating, or undoing the install', slug: 'setup/updating' },
            { label: 'Moving from an older install', slug: 'setup/migrating' },
            { label: 'What data leaves your machine', slug: 'internals/egress-matrix' },
            { label: 'Running without a terminal', slug: 'internals/headless-modes' },
            {
              label: 'Plugins',
              items: [
                { label: 'himmel-guard', link: `${REPO_URL}/tree/main/marketplace/plugins/himmel-guard` },
                { label: 'handover', link: `${REPO_URL}/tree/main/marketplace/plugins/handover` },
              ],
            },
            { label: 'The adoption trail', link: '/adoption-trail.html' },
            { label: 'Evals', slug: 'evals' },
            { label: 'Glossary', slug: 'glossary' },
          ],
        },
        {
          label: 'For contributors',
          items: [
            { label: 'Contributing', slug: 'contributing' },
            { label: 'How himmel is built', slug: 'system-design' },
            { label: 'Security review', slug: 'security-review' },
            { label: 'Testing', slug: 'internals/testing' },
            { label: 'How the agents compare', slug: 'internals/harness-compat' },
            {
              label: 'Releases & licenses',
              items: [
                { label: 'v1.1.3-pre.4 notes', slug: 'release/v1.1.3-pre.4-notes' },
                { label: 'v1.0.0 notes', slug: 'release/v1.0.0-notes' },
                { label: 'Versioning scheme', slug: 'release/versioning-scheme' },
              ],
            },
            { label: 'Credits', slug: 'credits' },
            {
              label: 'Internals…',
              collapsed: true,
              items: [
                { label: 'Architecture diagrams', slug: 'architecture' },
                { label: 'Context architecture', slug: 'internals/context-architecture' },
                { label: 'Environment gotchas', slug: 'internals/environment-gotchas' },
                { label: 'Lane calibration', slug: 'internals/lane-calibration' },
                { label: 'Lane parity', slug: 'internals/lane-parity' },
                { label: 'RETASK channel', slug: 'internals/retask-channel' },
                { label: 'Prompt cache', slug: 'internals/prompt-cache' },
                { label: 'Config layers', slug: 'internals/config-layers' },
                { label: 'MCP servers', slug: 'internals/mcp-servers' },
                { label: 'Code comments and ceilings', slug: 'internals/code-comments' },
                'setup/new-machine',
                {
                  label: 'Lanes & launchers',
                  items: [
                    { label: 'Launchers and lanes', slug: 'launchers' },
                    { label: 'Running under Codex', slug: 'setup/codex' },
                  ],
                },
                { label: 'Orchestration patterns', slug: 'orchestration-patterns' },
                {
                  label: 'Security policies',
                  items: [
                    { label: 'npm policy', slug: 'security/npm-policy' },
                    { label: 'Python policy', slug: 'security/python-policy' },
                  ],
                },
                {
                  label: 'Tool adoption',
                  items: [
                    { label: 'Rubric', slug: 'tool-adoption/rubric' },
                    { label: 'Lane adoption playbook', slug: 'tool-adoption/lane-adoption-playbook' },
                  ],
                },
                {
                  label: 'Evals',
                  items: [
                    { label: 'Review panel', slug: 'evals/review-panel' },
                  ],
                },
              ],
            },
          ],
        },
      ],
    }),
    diagrams,
    copyPassthrough,
  ],
});
