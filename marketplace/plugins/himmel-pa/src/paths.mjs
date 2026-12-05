import { userInfo } from 'node:os';
import { join } from 'node:path';

export function managedPaths(env = process.env) {
  const { homedir } = userInfo();
  const uid = process.getuid();
  const stateDefault = join(homedir, '.local', 'state');
  const stateEnv = env.XDG_STATE_HOME;
  if (stateEnv !== undefined && stateEnv !== '' && stateEnv !== stateDefault) return { refuse: 'state-dir-nondefault' };
  const runtimeBase = `/run/user/${uid}`;
  if (env.XDG_RUNTIME_DIR !== runtimeBase) return { refuse: 'runtime-dir-unsafe' };
  const registryDir = join(stateDefault, 'himmel', 'managed-runs');
  const runtimeDir = join(runtimeBase, 'himmel', 'pa-broker');
  return {
    registryDir,
    registryFile: join(registryDir, 'registry.json'),
    logFile: join(registryDir, 'registrations.log'),
    lockFile: join(registryDir, '.lock'),
    runtimeDir,
    socket: join(runtimeDir, 'broker.sock'),
    t3UserData: join(homedir, '.t3', 'userdata'),
  };
}
