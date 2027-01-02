import { sanitizeDisplayText } from './utils/sanitize.ts';
import { truncateString } from './utils/truncate.ts';

const MAX_LABEL_LENGTH = 50;

// collector.mjs runs `--extra-cmd` (behind CLAUDE_HUD_ALLOW_EXTRA_CMD) and hands over its trimmed
// output. That is JSON `{ "label": "..." }`, or plain text whose last non-empty line is the label.
export function extraCmdLabel(output: unknown): string | null {
  if (typeof output !== 'string' || !output) return null;
  let label: unknown;
  try {
    const data: unknown = JSON.parse(output);
    label = data !== null && typeof data === 'object' ? (data as { label?: unknown }).label : undefined;
  } catch {
    label = output.split(/\r?\n/).map((line) => line.trim()).filter(Boolean).at(-1);
  }
  if (typeof label !== 'string') return null;
  const clean = sanitizeDisplayText(label);
  if (!clean) return null;
  return truncateString(clean, MAX_LABEL_LENGTH, '…');
}

const MAX_CUSTOM_LINES = 10;
const MAX_CUSTOM_LINE_LENGTH = 200;

/** himmel delta: the lines collector.mjs got from display.customLineCommand, cleaned and cut. */
export function customCommandLines(output: unknown): string[] {
  if (typeof output !== 'string') return [];
  return output.replace(/[\r\n]+$/, '').split(/\r?\n/).slice(0, MAX_CUSTOM_LINES)
    .map((line) => sanitizeDisplayText(line).slice(0, MAX_CUSTOM_LINE_LENGTH));
}
