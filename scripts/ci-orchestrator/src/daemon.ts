// scripts/ci-orchestrator/src/daemon.ts
// The daemon supervisor loop harness.
//
// Loops tick() every intervalMs, honoring a stop-marker file (the loop exits as
// soon as the marker exists). All I/O is injected (tickFn, sleep, existsFn,
// clock) so the loop MECHANISM is hermetically testable without a real timer or
// a real scheduler pass. The production wiring (assembling real adapters + git
// discovery into a tick) is layered on top by the CLI; this file owns only the
// loop + stop-marker contract.
export type DaemonOptions = {
  tickFn: () => Promise<unknown>;
  intervalMs: number;
  stopMarkerPath: string;
  sleep: (ms: number) => Promise<void>;
  existsFn: (p: string) => boolean;
  maxTicks?: number;
  onError?: (e: unknown) => void;
};

export async function runDaemon(opts: DaemonOptions): Promise<number> {
  let ticks = 0;
  while (!opts.existsFn(opts.stopMarkerPath)) {
    try {
      await opts.tickFn();
    } catch (e) {
      if (opts.onError) opts.onError(e);
    }
    ticks += 1;
    if (opts.maxTicks !== undefined && ticks >= opts.maxTicks) break;
    if (opts.existsFn(opts.stopMarkerPath)) break;
    await opts.sleep(opts.intervalMs);
  }
  return ticks;
}
