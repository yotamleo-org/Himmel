// shift-cli.ts — runs one shift poll from the command line, the helper the Morning report generator runs before it
// counts: a close pending since the last poll is written to shifts.jsonl first. Same poll, same writer and same
// settings as the Shift page route; it prints nothing on success. Run by bun: `bun shift-cli.ts`.
import { fileReader, liveBoards, readActiveChief, readMerged, shiftsFile, tick } from "./shift";
import { readT3Tree, t3StoreAbsent } from "./agui/fleet";
import { redact } from "../himmelctl/lib/redact.js";
import { optsOf, readReports } from "./report-settings";
import { readConfigVar } from "../himmelctl/lib/behaviour-config.js";

const env = { ...process.env } as Record<string, string | undefined>;
const handover = env.HANDOVER_DIR || readConfigVar("HANDOVER_DIR").value || "";
if (!handover) { console.error("shift-cli: no handover root is set (HANDOVER_DIR, in the env or ~/.himmel/himmel.conf)"); process.exit(2); }
env.HANDOVER_DIR = handover;
const reports = readReports();
const opts = "report_day" in reports.body ? optsOf(reports.body) : undefined;
await tick({ root: handover, file: shiftsFile(env), now: Date.now(), opts, chief: readActiveChief(env), merged: (a, b) => readMerged(env, process.cwd(), a, b), boards: async (locks, spans) => ({ ...(await liveBoards(handover, locks, spans, fileReader)), from: "file" }), t3: async () => t3StoreAbsent(env) ? undefined : readT3Tree({ script: `${import.meta.dir}/fleet.sh`, env, redact }) });
