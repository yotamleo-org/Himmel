type Args = Record<string, unknown>;
type Step = { id: string; argv: (args: Args) => string[] | { error: string } };

const word = (v: unknown): v is string => typeof v === "string" && v !== "" && !v.startsWith("-") && !/[\0\r\n]/.test(v);

function connect(args: Args): string[] | { error: string } {
  const { vault, read = [], also = [], bare = false, name, sessions = true, team = false, pull = false, weekly = false, search = false, ...rest } = args;
  if (Object.keys(rest).length > 0) return { error: `not a choice of this page: ${Object.keys(rest).join(", ")}` };
  if (vault !== undefined && !word(vault)) return { error: "the vault must be a path or an address" };
  if (name !== undefined && !word(name)) return { error: "the name of the folder cannot be used" };
  if (!Array.isArray(read) || !read.every(word)) return { error: "the folders to read must be a list of names" };
  if (!Array.isArray(also) || !also.every(word)) return { error: "the other projects must be a list of names" };
  if (![bare, sessions, team, pull, weekly, search].every((v) => typeof v === "boolean")) return { error: "a switch must be on or off" };
  return ["vault", "connect", ...(vault ? [vault] : []), ...read.flatMap((f) => ["--read", f]), ...also.flatMap((p) => ["--also", p]), ...(name ? ["--name", name] : []),
    ...(bare ? ["--bare"] : []), ...(sessions ? [] : ["--no-sessions"]), ...(team ? ["--team"] : []), ...(pull ? ["--pull"] : []), ...(weekly ? ["--weekly-check"] : []), ...(search ? ["--with-search"] : [])];
}

export const VAULT_STEPS: Step[] = [
  { id: "vault.connect", argv: connect },
  { id: "vault.disconnect", argv: (args) => (Object.keys(args).length > 0 ? { error: "disconnecting takes no choices" } : ["vault", "disconnect"]) },
];
