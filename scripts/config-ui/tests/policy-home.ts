import { join } from "node:path";

// The VM, report and agent setup readers use process.env even when startServer
// receives a separate environment. Scope those reads to the caller's fixture.
export function usePolicyHome(home: string) {
  const keys = ["HOME", "HIMMEL_POLICY_FOLLOWS_HOME", "HIMMEL_LUNA_CONFIG_PATH"];
  const saved = keys.map(key => [key, process.env[key]] as const);
  process.env.HOME = home;
  process.env.HIMMEL_POLICY_FOLLOWS_HOME = "1";
  process.env.HIMMEL_LUNA_CONFIG_PATH = join(home, ".himmel", "config.json");
  return () => {
    for (const [key, value] of saved) {
      if (value === undefined) delete process.env[key];
      else process.env[key] = value;
    }
  };
}
