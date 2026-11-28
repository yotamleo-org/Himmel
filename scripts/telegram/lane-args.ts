// scripts/telegram/lane-args.ts
// spawn-glm's parseArgs and spawn-claudex's parseClaudexArgs
// duplicated the same cwd/name/branch/timeout/profile/plugins/brief flag
// mechanics, a value-taking flag with a "requires a value" refusal on a
// trailing/missing value, an unrecognized-flag refusal, and a first-positional
// capture. This module is the ONE shared loop; each caller still declares its
// own flag table (spawn-glm.ts's GLM_FLAG_TABLE / spawn-claudex.ts's
// CLAUDEX_FLAG_TABLE) and its own cross-flag constraints explicitly. This is
// not a new validation layer, just the mechanical part factored out once.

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
