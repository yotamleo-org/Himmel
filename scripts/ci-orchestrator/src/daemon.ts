// scripts/ci-orchestrator/src/daemon.ts
// The daemon supervisor loop harness: loops tick() every intervalMs and exits once the stop-marker file exists.
// All I/O is injected, so the loop MECHANISM is testable without a real timer; production wiring is layered on by the CLI.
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
