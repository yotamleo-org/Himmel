/** Order of two record times as times: below 0 when a is earlier. A time without milliseconds is the start of its second. */
export const byTime = (a: string, b: string): number => Date.parse(a) - Date.parse(b);
