// The T3 threads that are not settled, as JSON for `lines.mjs drift`; null when the store cannot be read.
import { join } from "node:path";
import { t3Nodes } from "../config-ui/agui/fleet";

const env = { ...process.env, T3_SEND_PROJECT: process.argv[2] };
console.log(JSON.stringify(t3Nodes({ script: join(import.meta.dir, "../config-ui/fleet.sh"), env }, (s) => s)));
