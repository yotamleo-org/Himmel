export const DEFAULT_REDACT_PATTERNS = [
  'Bearer\\s+[A-Za-z0-9._-]+',
  'eyJ(?<!eyJ[A-Za-z0-9_-]*?eyJ)[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}',
  '(?<=token=)[A-Za-z0-9._-]+',
  '(?<=password=)[^\\s&]+',
  '(?<=api[_-]?key=)[A-Za-z0-9._-]+',
];

export function redact(text: string, patterns: string[]): string {
  let out = text;
  for (const p of patterns) {
    let re: RegExp;
    try {
      re = new RegExp(p, 'gi');
    } catch {
      continue;
    }
    try {
      out = out.replace(re, '[REDACTED]');
    } catch {
      return '[himmel-run: output withheld, redaction failed]';
    }
  }
  return out;
}
