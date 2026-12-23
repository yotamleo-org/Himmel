// Timestamp every console.log/console.error line: supervisor.log carries none, so a Telegram-API outage showed as bare identical lines with no start or end time (2026-07-30 incident).
// Wraps `target.log`/`target.error` in place, prefixing an ISO-8601 timestamp arg, so every existing call site gets one unchanged.
// `target` defaults to the real `console`; tests pass a fake object.
export function installTimestampedLogging(target: Pick<Console, "log" | "error"> = console): void {
  const rawLog = target.log.bind(target);
  const rawError = target.error.bind(target);
  target.log = ((...args: unknown[]) => rawLog(`[${new Date().toISOString()}]`, ...args)) as Console["log"];
  target.error = ((...args: unknown[]) => rawError(`[${new Date().toISOString()}]`, ...args)) as Console["error"];
}
