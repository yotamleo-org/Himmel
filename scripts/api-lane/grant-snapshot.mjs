// operator snapshot refresh for one account from a Console reading.
// Usage: node grant-snapshot.mjs <letter> <remaining-usd> [<grant-usd> <starts YYYY-MM-DD> <expires YYYY-MM-DD>] --read-at <when the page showed it, 2027-01-01T06:40+01:00>
// The short form refreshes an existing row; the long form (re)writes the grant itself,
// dates read as 00:00 UTC (the earlier side of the Console's local date). Secret-free.
// `grant-snapshot.mjs --pull <letter>` derives the remaining credit from the
// Admin API cost report instead (key ANTHROPIC_ORG_<letter>_KEY, read inside the library only).
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const { ACCOUNTS, refreshSnapshot, pullSnapshot } = await import(pathToFileURL(`${HERE}/../lib/api-credit-state.mjs`).href);
const args = process.argv.slice(2);
const at = args.indexOf('--read-at');
const readAt = at < 0 ? undefined : args.splice(at, 2)[1] ?? '';
let result;
if (args[0] === '--pull' && args.length === 2) {
  result = await pullSnapshot(process.env, args[1]);
} else if ([2, 5].includes(args.length) && args[0] !== '--pull') {
  const [account, remaining, grant, starts, expires] = args;
  result = refreshSnapshot(process.env, account, { remaining, grant, starts, expires, readAt });
} else {
  console.error('usage: grant-snapshot.mjs <letter> <remaining-usd> [<grant-usd> <starts YYYY-MM-DD> <expires YYYY-MM-DD>] --read-at <when the page showed it, 2027-01-01T06:40+01:00>');
  console.error('       grant-snapshot.mjs --pull <letter>');
  console.error(`       <letter> is one of ${ACCOUNTS.join(', ')}`);
  process.exit(2);
}
console.log(JSON.stringify(result));
process.exit(result.verdict === 'PROCEED' ? 0 : 1);
