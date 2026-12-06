// Pure helpers for scripts/lanes/codex-usage-probe.ts. Kept in a
// plain .mjs — importable by node --test — so the framing parser and the
// rateLimits normalizer are unit-testable without ever spawning `codex`.

// takeJsonRpcMessage(buf) -> { text, rest } | null
// Extract ONE JSON-RPC message from a byte buffer, tolerating BOTH stdio
// JSON-RPC framings on the INBOUND side:
//   - newline-delimited JSON (the MCP stdio shape — requests are SENT in this
//     framing; codex's own rollout files are NDJSON too), and
//   - LSP-style `Content-Length: N\r\n\r\n<bytes>` frames.
// Which one a message uses is decided per message start, not per stream, and
// non-`{` banner lines are skipped, so a chatty server preamble cannot wedge
// the parser. Returns null when no COMPLETE message is in the buffer yet
// (the caller keeps the buffer and waits for more bytes). Never throws.
export function takeJsonRpcMessage(buf) {
  let b = buf;
  for (;;) {
    if (!b || b.length === 0) return null;
    let start = 0;
    while (start < b.length && (b[start] === 0x0d || b[start] === 0x0a)) start++;
    if (start === b.length) return null;
    b = b.subarray(start);

    const head = b.toString('latin1', 0, Math.min(b.length, 64));
    if (/^content-length[ \t]*:/i.test(head)) {
      const headerEnd = b.indexOf('\r\n\r\n');
      if (headerEnd === -1) return null;
      const headerText = b.toString('latin1', 0, headerEnd).toLowerCase();
      const m = /content-length[ \t]*:[ \t]*([0-9]+)/.exec(headerText);
      if (!m) return null;
      const bodyStart = headerEnd + 4;
      const bodyEnd = bodyStart + Number(m[1]);
      if (b.length < bodyEnd) return null;
      return { text: b.toString('utf8', bodyStart, bodyEnd), rest: b.subarray(bodyEnd) };
    }

    const nl = b.indexOf(0x0a);
    if (nl === -1) return null;
    let line = b.toString('utf8', 0, nl);
    if (line.endsWith('\r')) line = line.slice(0, -1);
    if (!line.startsWith('{')) {
      b = b.subarray(nl + 1);
      continue;
    }
    return { text: line, rest: b.subarray(nl + 1) };
  }
}

export function encodeJsonRpcLine(message) {
  return `${JSON.stringify(message)}\n`;
}

const WINDOW_SLOTS = ['primary', 'secondary'];

export function normalizeRateLimits(result) {
  const out = { limits: [], planType: null };
  if (!result || typeof result !== 'object') return out;
  const byId = result.rateLimitsByLimitId;
  const buckets = byId && typeof byId === 'object' && !Array.isArray(byId)
    ? Object.entries(byId)
    : [[null, result.rateLimits && typeof result.rateLimits === 'object' ? result.rateLimits : result]];
  for (const [key, bucket] of buckets) {
    if (!bucket || typeof bucket !== 'object' || Array.isArray(bucket)) continue;
    if (out.planType === null && typeof bucket.planType === 'string') out.planType = bucket.planType;
    const id = typeof bucket.limitId === 'string' && bucket.limitId !== '' ? bucket.limitId : key;
    for (const slot of WINDOW_SLOTS) {
      const window = bucket[slot];
      if (!window || typeof window !== 'object') continue;
      const { usedPercent, windowDurationMins, resetsAt } = window;
      if (typeof usedPercent !== 'number' || !Number.isFinite(usedPercent)) continue;
      if (typeof windowDurationMins !== 'number' || !Number.isFinite(windowDurationMins) || windowDurationMins <= 0) continue;
      out.limits.push({
        limitId: id === null ? slot : `${id}/${slot}`,
        usedPercent: Math.min(100, Math.max(0, usedPercent)),
        windowDurationMins,
        resetsAt: typeof resetsAt === 'number' && Number.isFinite(resetsAt) && resetsAt > 0 ? resetsAt : null,
      });
    }
  }
  return out;
}
