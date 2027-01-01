import { main } from "../critic-policy";
export * from "../critic-policy";
if (import.meta.main) process.exitCode = await main(process.argv.slice(2));
