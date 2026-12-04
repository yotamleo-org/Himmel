export const DEFAULT_REDACT_PATTERNS = [
  'Bearer\\s+[A-Za-z0-9._-]+',
  'eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}',
  '(?<=token=)[A-Za-z0-9._-]+',
  '(?<=password=)[^\\s&]+',
  '(?<=api[_-]?key=)[A-Za-z0-9._-]+',
];

const REDACT_MAX_BYTES = 1_048_576;

export function redact(text: string, patterns: string[]): string {
  if (Buffer.byteLength(text) > REDACT_MAX_BYTES) {
    return text + '\n[himmel-run: input too large for regex redaction, skipped]';
  }
  let out = text;
  for (const p of patterns) {
    try {
      out = out.replace(new RegExp(p, 'gi'), '[REDACTED]');
    } catch {
    }
  }
  return out;
}
