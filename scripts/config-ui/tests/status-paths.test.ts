import { expect, test } from "bun:test";
import { noPaths } from "../status-reader";

test("a path on an external Mac disk is shown as (file), and a route stays", () => {
  expect(noPaths("Read /Volumes/Disk/a/b.txt, then /api/status")).toBe("Read (file), then /api/status");
});

test("a path under /data is shown as (file), and a route ending in data stays", () => {
  expect(noPaths("Read /data/home/run/a.txt, then /api/data")).toBe("Read (file), then /api/data");
});

test("a disk name with a space is hidden with its path, and a route after a bare disk stays", () => {
  expect(noPaths("Read /Volumes/Backup SSD/Finance/payroll.pdf now")).toBe("Read (file) now");
  expect(noPaths("Read /Volumes/This is Mine/Finance/payroll.pdf now")).toBe("Read (file) now");
  expect(noPaths("Open /Volumes/Disk then /api/status")).toBe("Open (file) then /api/status");
  expect(noPaths("Open /Volumes/Disk (/api/status) and /Volumes/Disk [/api/status]")).toBe("Open (file) (/api/status) and (file) [/api/status]");
});

const each = (rows: [string, string][]) => { for (const [text, shown] of rows) expect([text, noPaths(text)]).toEqual([text, shown]); };

test("13420: a path is hidden whole when a folder or file name in it has a space", () => {
  each([
    ["Read /home/me/My Docs/a.pdf now", "Read (file) now"],
    ["Read ~/My Docs/Tax 2025/a b/c.pdf, then /api/status", "Read (file), then /api/status"],
    ["Read /Users/me/My Old Docs/plan.md and /opt/x y/z.txt", "Read (file) and (file)"],
    ["Read /Volumes/Anna's SSD/Finance/payroll.pdf", "Read (file)"],
    ["Read /home/me/Zoé's files/a.pdf", "Read (file)"],
    ["Read /Volumes/Backup (2)/Finance/payroll.pdf", "Read (file)"],
    ["Read /Volumes/Backup [old]/Finance/payroll.pdf", "Read (file)"],
    ["Read /Volumes/Backup, old/Finance/payroll.pdf", "Read (file)"],
    ["Open /Volumes/This is Mine/Finance", "Open (file)"],
    ["Open /Volumes/Backup.zip SSD/Finance/payroll.pdf", "Open (file)"],
    ["Open /Volumes/Backup\u00a0SSD/Finance/payroll.pdf", "Open (file)"],
  ]);
  for (const end of ["(", "[", "{", "<", "=", "|"]) each([[`Read /Volumes/Backup SSD${end}/Finance/payroll.pdf now`, "Read (file) now"]]);
});

test("13420: a route, a quoted path and the words after a file stay (control)", () => {
  each([
    ["Open /api/status and read it", "Open /api/status and read it"],
    ["Open /home/me/notes then /api/status", "Open (file) then /api/status"],
    ["Open /home/me/notes (/api/status) and /home/me/notes [/api/status]", "Open (file) (/api/status) and (file) [/api/status]"],
    ["Open '/home/me/notes' and CPU/RAM", "Open '(file)' and CPU/RAM"],
    ["See (/home/me/notes) and CPU/RAM", "See ((file)) and CPU/RAM"],
    ["Read /home/me/a.txt and CPU/RAM", "Read (file) and CPU/RAM"],
    ["Read /home/me/a.txt. Then open the page and/or the log", "Read (file) Then open the page and/or the log"],
    ["Read /home/me/notes; then CPU/RAM\nand/or", "Read (file); then CPU/RAM\nand/or"],
  ]);
});

test("13420: a sentence about a folder keeps its words, one about a disk is hidden up to its next slash word", () => {
  each([
    ["Open /home/me/notes is full and CPU/RAM", "Open (file) is full and CPU/RAM"],
    ["/Volumes/Disk is 95% full and CPU/RAM is high", "(file) is high"],
  ]);
});

test("13420: a web address that ends in a file name stays, and a path beside or inside it is hidden", () => {
  each([
    ["Read https://github.com/acme/project/blob/main/README.md", "Read https://github.com/acme/project/blob/main/README.md"],
    ["Read https://docs.my-site.example:8080/a-b/plan.md, then docs/plan.md", "Read https://docs.my-site.example:8080/a-b/plan.md, then (file)"],
    ["Read https://x.example/@me/a+b/~you/plan.md", "Read https://x.example/@me/a+b/~you/plan.md"],
    ["Open https://x.example/?f=docs/plan.md or https://x.example/?f=/home/me/plan.md", "Open https://x.example/?f=(file) or https://x.example/?f=(file)"],
  ]);
});

test("unquoted, the words behind the last slash stay: they can't be told from a sentence", () => {
  each([
    ["Open /Volumes/Backup SSD", "Open (file) SSD"],
    ["Open /home/me/My Docs", "Open (file) Docs"],
    ["Open /Volumes/Backup (/Finance", "Open (file) (/Finance"],
  ]);
});

test("unquoted, the words behind a file ending or a sentence word stay: they can't be told from a sentence", () => {
  each([
    ["Open /home/me/a.txt old/b.pdf", "Open (file) old/b.pdf"],
    ["Open /home/me/This is Mine/Old", "Open (file) is Mine/Old"],
  ]);
});

test("13420: hidden too by design: the words between a bare folder and the next name with a slash", () => {
  each([
    ["Open /home/me/notes and check CPU/RAM", "Open (file)"],
    ["Open /Volumes/Disk then check docs/api/v2", "Open (file)"],
  ]);
});

test("a quoted path with a space is hidden whole, and /srv is masked", () => {
  each([
    ['Read "/home/me/Salary Letter" first', 'Read "(file)" first'],
    ["Read '/home/me/Salary Letter' first", "Read '(file)' first"],
    ["Read `/home/me/Salary Letter` first", "Read `(file)` first"],
    ["Read '/Volumes/Anna's SSD/a b' now", "Read '(file)' now"],
    ['Open "/home/me/Client Payroll.pdf"', 'Open "(file)"'],
    ['Send "/home/me/Private Payroll.xlsx" to the office', 'Send "(file)" to the office'],
    ["Read '/home/me/Files (Clients' copies)/a.pdf' now", "Read '(file)' now"],
    ['Read "/home/me/Project \\"Atlas\\"/budget.pdf" first', 'Read "(file)" first'],
    ['Read \\"/home/me/Salary Letter.pdf\\"', 'Read \\"(file)\\"'],
    ['Read \\"/home/me/Project \\\\\\"Atlas\\\\\\"/budget.pdf\\"', 'Read \\"(file)\\"'],
    ['{"cmd":"Read \\"/home/me/Project \\\\\\"Atlas\\\\\\"/budget.pdf\\"","ok":true}', '{"cmd":"Read \\"(file)\\"","ok":true}'],
    ['{"cmd":"Read \\"/home/me/Salary Letter.pdf","ok":true}', '{"cmd":"Read \\"(file)","ok":true}'],
    ['Read \\"/home/me/Project \\\\\\"Atlas\\\\\\"/budget.pdf', 'Read \\"(file)'],
    ['{"a":"Read \\"/home/me/a b.pdf\\"","b":"Read \\"/home/me/c d.pdf\\""}', '{"a":"Read \\"(file)\\"","b":"Read \\"(file)\\""}'],
    ['Compare \\"/home/me/a b.pdf\\" and \\"/home/me/c d.pdf\\"', 'Compare \\"(file)\\"'],
    ["Read \\'/home/me/Salary Letter.pdf\\'", "Read \\'(file)\\'"],
    ["Read \\'/Volumes/Anna\\'s SSD/Finance/payroll.pdf\\'", "Read \\'(file)\\'"],
    ["Read \\'/Volumes/Clients\\' SSD/Finance/payroll.pdf\\'", "Read \\'(file)\\'"],
    ["Read \\`/home/me/Salary Letter.pdf\\`", "Read \\`(file)\\`"],
    ["Read \\`/home/me/Project \\\\\\`Atlas\\\\\\`/budget.pdf\\`", "Read \\`(file)\\`"],
    ["Read '/home/me/Project \\'Atlas\\'/budget.pdf' first", "Read '(file)' first"],
    ["Read `/home/me/Project \\`Atlas\\`/budget.pdf` first", "Read `(file)` first"],
    ['Read "/home/me/dir\\\\" now', 'Read "(file)" now'],
    ['Compare "/home/me/Project \\"Atlas\\"/a.pdf" and "/home/me/b c"', 'Compare "(file)" and "(file)"'],
    ['Compare "/home/me/a b" and "/home/me/c d"', 'Compare "(file)" and "(file)"'],
    ["Compare '/home/me/a b' and '/home/me/c d'", "Compare '(file)' and '(file)'"],
    ['Read "~/My Docs/Salary Letter" now', 'Read "(file)" now'],
    ["Read /srv/app/config.yaml now", "Read (file) now"],
    ['Read "/srv/app/Salary Letter" now', 'Read "(file)" now'],
  ]);
});

test("an unquoted path before a quoted one is hidden as without it", () => { each([['Open /home/me/This is Mine/Old, then "/home/me/Salary Letter"', 'Open (file), then "(file)"']]); });

test("an unclosed quoted path falls back to the unquoted rule and never crosses lines", () => {
  each([
    ['Read "/home/me/Salary Letter', 'Read "(file) Letter'],
    ['Read "/home/me/Project \\"Atlas', 'Read "(file) \\"Atlas'],
    ["Read '/Volumes/Anna's SSD/a b", "Read '(file) b"],
    ['Read "/home/me/a.txt\nand "/home/me/b.txt"', 'Read "(file)\nand "(file)"'],
  ]);
});
