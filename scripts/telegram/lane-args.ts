// scripts/telegram/lane-args.ts — shared flag parser for the lane spawners.

export type LaneParseResult = { ok: true } | { ok: false; error: string };

export type ValueFlag<S> = {
  kind: "value";
  apply: (state: S, value: string) => string | undefined;
  missingValueError?: string;
};
export type BoolFlag<S> = { kind: "bool"; apply: (state: S) => void };
export type FlagSpec<S> = ValueFlag<S> | BoolFlag<S>;
export type FlagTable<S> = Record<string, FlagSpec<S>>;

export function parseLaneArgs<S>(argv: string[], table: FlagTable<S>, state: S, onPositional: (state: S, token: string) => void): LaneParseResult {
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    const spec = table[a];
    if (spec?.kind === "bool") { spec.apply(state); continue; }
    if (spec?.kind === "value") {
      const v = argv[++i];
      if (v === undefined) return { ok: false, error: spec.missingValueError ?? `${a} requires a value` };
      const err = spec.apply(state, v);
      if (err) return { ok: false, error: err };
      continue;
    }
    if (a.startsWith("-")) return { ok: false, error: `unrecognized flag "${a}" (--help for usage)` };
    onPositional(state, a);
  }
  return { ok: true };
}
