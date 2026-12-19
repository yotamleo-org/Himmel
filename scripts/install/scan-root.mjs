import { lstatSync } from 'node:fs';

export const NONCANONICAL = 'scan-root-noncanonical';

export function checkScanRoot(root) {
  const refused = { ok: false, reason: NONCANONICAL, root };
  if (typeof root !== 'string' || !root.startsWith('/') || root.includes('\0')) return refused;
  const components = root.slice(1).split('/');
  if (components.some((c) => c === '' || c === '.' || c === '..')) return refused;

  let path = '';
  for (const component of components) {
    path += `/${component}`;
    let stat;
    try {
      stat = lstatSync(path);
    } catch {
      return { ok: false, reason: 'skipped: unreadable', root };
    }
    if (stat.isSymbolicLink()) return { ok: false, reason: 'skipped: symlink', root };
  }
  return { ok: true, root, components };
}
