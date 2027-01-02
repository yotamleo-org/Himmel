#!/usr/bin/env node
// Draws a statechart (.mmd) as an SVG in the colours of the statechart skill, light and dark.
// usage: node scripts/draw-chart.mjs <chart.mmd> [<picture.svg>]   default: the same name beside the chart
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const LIB = join(process.env.HIMMEL_SITE_DIR || join(ROOT, 'site'), 'node_modules/pele/dist/pele.js');
const COLOURS = join(ROOT, 'marketplace/plugins/pstack/skills/statechart/references/render.md');
const [chart, picture = chart?.replace(/\.mmd$/, '.svg')] = process.argv.slice(2);
const stop = (why) => { console.error(`draw-chart: ${why}`); process.exit(2); };

if (!chart?.endsWith('.mmd')) stop('usage: node scripts/draw-chart.mjs <chart.mmd> [<picture.svg>]');
if (!existsSync(LIB)) stop('Pele, which draws the chart, is not installed: bash scripts/machine-setup/setup-statechart.sh --install');
const { render } = await import(pathToFileURL(LIB).href);
const { svg } = render(readFileSync(chart, 'utf8'), { limit: 1_000_000, outputLimit: 8_000_000, maxEdges: 10_000 });
const css = readFileSync(COLOURS, 'utf8').match(/```css\n([\s\S]*?)```/)[1];
writeFileSync(picture, svg.replace('>', () => `><style>${css}.pele { background: var(--pele-bg); }</style>`));
console.log(picture);
