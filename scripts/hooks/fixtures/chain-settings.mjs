// Build the short form in a test project from the current ordered chains.
import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { CHAIN_LAUNCHERS, renderLauncher } from '../wire-hook-bash.mjs';

export function launcherFixture(project, direct) {
  const settings = JSON.parse(direct);
  const hooks = join(project, 'scripts', 'hooks');
  mkdirSync(hooks, { recursive: true });
  for (const [matcher, name] of Object.entries(CHAIN_LAUNCHERS)) {
    const group = settings.hooks.PreToolUse.find((g) => g.matcher === matcher);
    const hook = group.hooks.find((h) => h.command.includes(' --chain '));
    const suffix = hook.command.match(/ (--chain .+?); else node /)[1];
    writeFileSync(join(hooks, name), renderLauncher(name, suffix), { mode: 0o755 });
    hook.command = `command -p sh "$CLAUDE_PROJECT_DIR/scripts/hooks/${name}"`;
  }
  return JSON.stringify(settings, null, 2) + '\n';
}
