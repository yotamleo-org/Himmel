import { Buffer } from "node:buffer";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { inspect } from "node:util";
import { checkView } from "./frontends/view.ts";
import { compile } from "./pipeline.ts";
import { check, messageOf } from "./run.ts";

const [stage, specFile, configFile, viewFile] = process.argv.slice(2);

async function loadView(file: string) {
  const url = pathToFileURL(path.resolve(file)).href;
  const onNode = !process.versions.bun && !process.versions.deno;
  if (!onNode || !fs.statSync(file, { throwIfNoEntry: false })?.isFile()) return import(url);
  const source = `import * as view from ${JSON.stringify(url)}; await 0; export default view;`;
  return (await import(`data:text/javascript,${encodeURIComponent(source)}`)).default;
}

try {
  const view = checkView(viewFile ? await loadView(viewFile) : {}, inspect);
  const { files, exit } = compile(await check(specFile, configFile), view);
  const draft = path.join(stage, "draft");
  fs.mkdirSync(draft);
  for (const [name, parts] of files) {
    const fd = fs.openSync(path.join(draft, name), "wx");
    try {
      for (const part of parts)
        fs.writeSync(fd, typeof part === "string" ? Buffer.from(part) : part);
      fs.writeSync(fd, "\n");
    } finally {
      fs.closeSync(fd);
    }
  }
  fs.renameSync(draft, path.join(stage, "done"));
  process.exit(exit);
} catch (error) {
  console.error(messageOf(error));
  process.exit(2);
}
