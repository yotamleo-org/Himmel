// redact.mjs — The one redactor for text that leaves the console:
// board.mjs (published page) and himmel-bus lib/agui.mjs (AG-UI fleet feed) both
// import it, so there is a single copy to keep current. board.mjs is a CLI and
// cannot be imported, which is why this lives in its own module.
//
// Nonces (`V-N255-93f72f64`, `AA-N1-abcdef12`, a worker stem
// `V-TICKET-N1-alpha-cafe0123`), the canonical RETASK token
// `R-<32 hex>` (mintRetaskNonce, scripts/telegram/brief-blocks.ts), lock tokens
// (`cachyos-x8664-pid909468`), key-shaped strings and a `token \`...\`` span are
// replaced. Chief letters run A-Z then AA-ZZ. Runs BEFORE escaping and BEFORE
// any clip: a clip that cuts a token in half leaves a fragment no pattern matches.
// The key pattern runs first: a dashed key body can contain a nonce-shaped run, and
// cutting it there would leave the rest of the key behind.
const MORE = '\uFDD0';
const MARK = '\\[(?:key|nonce|lock|pid|redacted)\\]';
const PART = `(?:[A-Za-z0-9._~+/=-]|${MARK})`;
const SETTING = '(?:--[a-z]|[a-z]+://|(?:[A-Z][A-Z0-9]*|[a-z]{1,11})=[\\w\\[$/.]|(?:[A-Z][A-Z0-9]*(?:_[A-Z0-9]+)+|[a-z]+(?:_[a-z]+)+)\\s*[:=])';
const SECRET_VALUE = /\b[A-Za-z0-9_]*(?:TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|COOKIE|CREDENTIAL)[A-Za-z0-9_]*\s*[=:]\s*["']?[^\s"',;)]*/gi;
const NAMED_VALUE = /\b(?=[A-Za-z0-9_]*?(?:TOKEN|SECRET|PASSWORD|PASSWD|API_?KEY|COOKIE|CREDENTIAL))[A-Za-z0-9_]+\\*["']?\s*[=:]\s*\\*["']?[^\s"',;)]*/gi;
const marked = (m) => (/(?:Bearer|Basic)$/i.test(m) ? m + MORE : m);
const shorten = (_m, gap) => (gap ? `${gap}[key]` : '');
const REST = new RegExp(`${MORE}(\\s+)(?!${SETTING})(?=${PART}{12}|${PART}*${MARK}|(?=${PART}{4})${PART}*(?:[0-9+/~]|[a-z][A-Z]))${PART}+`, 'g');
const REST_LATE = new RegExp(`(?<![A-Za-z])((?:[Bb]earer|BEARER|[Bb]asic|BASIC)\\s+)(?!${SETTING})(?=${PART}{12}|${PART}*${MARK}${PART})(?=${PART}*(?:[0-9+]|[a-z][A-Z]|${MARK})|[A-Za-z]{16})${PART}+`, 'g');
const NAME = `${SETTING}|[A-Za-z][\\w.-]*(?:\\s*:\\s|\\s+=\\s|=[\\w\\[$/])`;
const PROSE = `(?:(?:tokens?|auth|header|scheme)|(?<=[\\r\\n]\\s*)[A-Za-z][a-z]+|[A-Za-z][a-z]+(?=[.,:!?]?[^\\S\\r\\n]+[a-z]+(?:[\\s.,:;!?]|$)))[.,:;!?]?(?!${PART})`;
const KEPT = new RegExp(`${MORE}([^\\S\\r\\n]+(?![A-Z][A-Z0-9_]*=)[A-Za-z][\\w.-]*=)(?=\\w)${PART}{4,}`, 'g');
const REST_SHORT = new RegExp(`${MORE}(?:(\\s+)(?=${PART}{4})(?!${NAME}|${PROSE})${PART}+)?`, 'g');
const WORDY = '[A-Za-z][a-z]+(?:tions?|ments?|ings?|ness|[ai]ble|ally|ity|ities|tures?|[ae]nces?|ical|ships?|graphy|ated|ized)(?![A-Za-z])';
const REST_WIDE = new RegExp(`(?<![A-Za-z])((?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\\s+)(?!${SETTING})(?=${PART}{12}|${PART}*${MARK}${PART})(?=${PART}*(?:[0-9+]|[a-z][A-Z]|${MARK})|[A-Za-z]{16}|(?!${WORDY})[A-Za-z]{12,15}(?![\\w+/~-]))${PART}+`, 'g');
const DASHED_SCHEME = new RegExp(`(\\b[A-Za-z0-9_]*[Aa][Pp][Ii]-[Kk][Ee][Yy][A-Za-z0-9_]*\\\\*["']?\\s*[=:]\\s*\\\\*["']?[\\w-]{0,64}(?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\\s+)(?=${PART}{4})(?!${NAME}|${PROSE})${PART}+`, 'g');
const QUOTED_NEXT = new RegExp(`(${MORE}\\s+\\\\*(["']))(?!${SETTING})[^\\s"'\\\\${MORE}]{4,}(?=\\\\*\\2(?!\\s*[:=]))`, 'g');
const HELD = '\\b[A-Za-z0-9_]{0,64}(?:[Tt][Oo][Kk][Ee][Nn]|[Ss][Ee][Cc][Rr][Ee][Tt]|[Pp][Aa][Ss][Ss][Ww](?:[Oo][Rr])?[Dd]|[Aa][Pp][Ii][_-]?[Kk][Ee][Yy]|[Cc][Oo][Oo][Kk][Ii][Ee]|[Cc][Rr][Ee][Dd][Ee][Nn][Tt][Ii][Aa][Ll])[A-Za-z0-9_]{0,64}';
const TAILED_SCHEME = new RegExp(`((?:${HELD}(?:-[A-Za-z0-9_]{1,64}){1,8}\\\\*["']?\\s*(?:=>|[=:])|${HELD}\\\\*["']?\\s*=>)\\s*\\\\*["']?[\\w-]{0,64}(?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\\s+)(?=${PART}{4})(?!${NAME}|${PROSE})${PART}+`, 'g');
const TWICE = /((?<![A-Za-z])(?:bearer|basic)\s+[\w-]{0,64}(?:bearer|basic)\s+)(?![A-Za-z0-9._~+/-]*(?:bearer|basic))(?![A-Za-z0-9._~+/-]*(?:token|secret|passw(?:or)?d|api[_-]?key|credential|auth))(?=[^\s"'=:]*[0-9])(?=[^\s"'=:]*[A-Za-z])[A-Za-z0-9._~+/-]{8,}={0,2}(?![A-Za-z0-9._~+/=:-]|[\x22\x27]?\s*[=:])/gi;
const SIGNED = /(\[(?:key|redacted)\]\s+\\*(["']))(?=[^"'\s\\]{16})[^0-9"'\s\\]*(?:[0-9]+[^0-9"'\s\\]+){2}[0-9]+[^0-9"'\s\\][^"'\s\\]*(?=\\*\2\s*[:=])/g;
const VOICED = /((?<![A-Za-z])(?:[Bb][Ee][Aa][Rr][Ee][Rr]|[Bb][Aa][Ss][Ii][Cc])\s+\\*(["']))(?=[^"'\s\\]*(?:[0-9+]|[a-z][A-Z]|=\\*["']))(?=[^"'\s\\]*[A-Za-z])[^"'\s\\]{12,}(?=\\*\2)/g;

export const redact = (s) => s
    .replace(/ghs_[A-Za-z0-9_.-]{100,}|(?:(?<![A-Z])AKIA|(?<![A-Za-z])sk-|\bgh[pour]_|gh[pousr]_(?=[A-Za-z0-9]{36}|(?=[A-Za-z]{0,19}[0-9])[A-Za-z0-9]{20})|\bgithub_pat_|github_pat_(?=[A-Za-z0-9]{20})|xox[a-z]-)[A-Za-z0-9_-]{16,}/g, '[key]')
    .replace(/\b[A-Z]{1,2}-[A-Za-z0-9][A-Za-z0-9._-]*-[0-9a-f]{6,}\b/g, '[nonce]')
    .replace(/\bR-[0-9a-f]{16,}/g, '[nonce]')
    .replace(/\b[A-Za-z0-9_]+-[A-Za-z0-9_]+-pid\d+\b/g, '[lock]')
    .replace(/\bpid\d{4,}\b/g, '[pid]')
    .replace(/\b(tokens?|nonces?)(\s*[:=]?\s*)`[^`]*`/gi, '$1$2[redacted]')
    .replace(TWICE, '$1[key]')
    .replace(SECRET_VALUE, marked)
    .replace(REST, '$1[key]')
    .replace(REST_LATE, '$1[key]')
    .replace(QUOTED_NEXT, '$1[key]')
    .replace(REST_SHORT, shorten)
    .replace(REST_WIDE, '$1[key]')
    .replace(NAMED_VALUE, marked)
    .replace(KEPT, '$1[key]')
    .replace(REST_SHORT, shorten)
    .replace(DASHED_SCHEME, '$1[key]')
    .replace(TAILED_SCHEME, '$1[key]')
    .replace(SIGNED, '$1[key]')
    .replace(VOICED, '$1[key]');

export const goalOf = (title) => redact(String(title || '').replace(/^[a-z]+(?:\([^)]*\))?!?:\s*/i, '').replace(/\[[A-Z][A-Z0-9]*-\d+\]\s*/g, ''));
