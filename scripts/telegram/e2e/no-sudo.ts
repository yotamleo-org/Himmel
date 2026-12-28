import { basename } from "node:path";

export function refuseSudo(): string[][] {
  const refused: string[][] = [];
  const spawn = Bun.spawn;
  Bun.spawn = ((cmd: any, opts?: any) => {
    const argv: string[] = Array.isArray(cmd) ? cmd : cmd.cmd;
    if (basename(argv[0]) !== "sudo") return spawn(cmd, opts);
    refused.push(argv);
    return spawn(["/bin/sh", "-c", "cat >/dev/null; exit 1"], Array.isArray(cmd) ? opts : cmd);
  }) as typeof Bun.spawn;
  return refused;
}
