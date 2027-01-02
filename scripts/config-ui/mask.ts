// Hides secrets in the texts of an answer. Most texts of one answer stand in the next one too, so each is searched once for the secrets known now.
const KEPT_CHARS = 20_000_000;

/** known: changes whenever a secret is added, and everything is searched again then. */
export function createMask(known: () => number, hide: (text: string) => string): (text: string) => string {
  let done = new Map<string, string>(), chars = 0, of = known();
  return (text) => {
    if (of !== known() || chars > KEPT_CHARS) { done = new Map(); chars = 0; of = known(); }
    let out = done.get(text);
    if (out === undefined) {
      done.set(text, out = hide(text));
      chars += text.length;
    }
    return out;
  };
}
