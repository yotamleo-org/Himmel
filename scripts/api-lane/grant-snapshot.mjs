// operator snapshot refresh for one account from a Console reading.
import { dirname } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const { ACCOUNTS, refreshSnapshot, pullSnapshot } = await import(pathToFileURL(`${HERE}/../lib/api-credit-state.mjs`).href);
if ((process.argv[2] === '-h' || process.argv[2] === '--help')) {
  process.stdout.write(`grant-snapshot.mjs: refresh the remaining API credit of one account.
Usage: node grant-snapshot.mjs <letter> <remaining-usd> [<grant-usd> <starts YYYY-MM-DD> <expires YYYY-MM-DD>] --read-at <time>
       node grant-snapshot.mjs --pull <letter>   (from the Admin API cost report, key ANTHROPIC_ORG_<letter>_KEY)
The long form rewrites the grant; dates are 00:00 UTC.
--read-at is when the billing page showed the figure, like 2027-01-01T06:40+01:00; a reading without it is refused.
Exit: 0 verdict PROCEED, 1 any other verdict, 2 usage.
`);
  process.exit(2);
}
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
