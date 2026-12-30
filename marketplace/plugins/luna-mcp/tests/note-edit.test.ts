import assert from "node:assert/strict";
import { describe, it } from "node:test";
import { quickly } from "./helpers.js";
import { appendText, applyEdits, decodeUtf8, EditError, readStamp, replaceSection, sectionsReadDifferentlyBefore, setFrontmatter, stamp, toLf, type Stamp } from "../src/note-edit.js";

describe("table delimiter lines", () => {
  const unclear = "## One\nold\n\n\u00a0---|---\u00a0\nNext\n---\nkeep\n";

  it("trims only spaces and tabs", () => {
    assert.equal(replaceSection(unclear, "## One", "new\n"), "## One\nnew\n\n\u00a0---|---\u00a0\nNext\n---\nkeep\n");
    assert.equal(replaceSection("## One\nold\n\n \t---|--- \nNext\n---\n", "## One", "new\n"), "## One\nnew\n");
  });

  it("tells where the earlier rule read other sections", () => {
    assert.equal(sectionsReadDifferentlyBefore(unclear), true);
    assert.equal(sectionsReadDifferentlyBefore("## One\n\n---|---\nNext\n---\n"), false);
    assert.equal(sectionsReadDifferentlyBefore("plain\ntext\n"), false);
  });
});

const fails = (run: () => unknown, kind: EditError["kind"], count?: number): void => {
  assert.throws(run, (e: unknown) => e instanceof EditError && e.kind === kind && (count === undefined || e.count === count));
};

const STAMP: Stamp = { provider: "xai-grokbot", principal: "grokbot", keyId: "key-1", at: "2026-11-26T12:00:00.000Z", agent: "Sebas" };

describe("applyEdits", () => {
  it("replaces each oldText that occurs exactly once, in order, on the result of the one before", () => {
    const out = applyEdits("one two\n", [{ oldText: "one", newText: "three" }, { oldText: "three two", newText: "$& $1" }]);
    assert.equal(out, "$& $1\n");
  });

  it("refuses a missing or repeated oldText with the count", () => {
    fails(() => applyEdits("aaa\n", [{ oldText: "b", newText: "c" }]), "no-match", 0);
    fails(() => applyEdits("aaa\n", [{ oldText: "aa", newText: "c" }]), "many-matches", 2);
    fails(() => applyEdits("x x x\n", [{ oldText: "x", newText: "y" }]), "many-matches", 3);
  });

  it("applies none when one fails", () => {
    const text = "alpha beta\n";
    fails(() => applyEdits(text, [{ oldText: "alpha", newText: "gamma" }, { oldText: "delta", newText: "x" }]), "no-match", 0);
    assert.equal(text, "alpha beta\n");
  });
});

const DOC = "---\n# yaml comment\ntitle: t\n---\n# Top\n\nintro\n\n## A\n\nold a\n\n```\n# not a heading\n## A\n```\n\n### A child\n\nchild\n\n## B\n\nb\n";

describe("sections", () => {
  it("a section ends at the next heading of the same or a higher level, and the heading line stays", () => {
    assert.equal(replaceSection(DOC, "## A", "new a\n"), "---\n# yaml comment\ntitle: t\n---\n# Top\n\nintro\n\n## A\nnew a\n## B\n\nb\n");
    assert.equal(replaceSection("## A\nx\n# H\ny\n", "## A", "z"), "## A\nz\n# H\ny\n");
  });

  it("replaces the last section, and one with no line break after its heading", () => {
    assert.equal(replaceSection("## A\nx\n", "## A", "y\n"), "## A\ny\n");
    assert.equal(replaceSection("## A", "## A", "y"), "## A\ny\n");
  });

  it("refuses a heading that is missing or occurs twice, for replace and append", () => {
    for (const edit of [(t: string, h: string) => replaceSection(t, h, "x"), (t: string, h: string) => appendText(t, "x", h)]) {
      fails(() => edit(DOC, "## C"), "no-match", 0);
      fails(() => edit("## A\n\n## A\n", "## A"), "many-matches", 2);
      fails(() => edit(DOC, "# not a heading"), "no-match", 0);
      fails(() => edit(DOC, "# yaml comment"), "no-match", 0);
      fails(() => edit("~~~\n## A\n~~~\n", "## A"), "no-match", 0);
      fails(() => edit("plain line\n", "plain line"), "no-match", 0);
    }
  });

  it("ends a section at an underlined heading of the same or a higher level, and keeps that heading", () => {
    for (const underline of ["---", "===", "  ------  "]) {
      const rest = `Next\nstill the heading\n${underline}\nkeep\n`;
      assert.equal(replaceSection(`## A\nx\n\n${rest}`, "## A", "y\n"), `## A\ny\n\n${rest}`, underline);
      assert.equal(appendText(`## A\nx\n\n${rest}`, "y", "## A"), `## A\nx\ny\n\n${rest}`, underline);
      assert.equal(replaceSection(`## A\n\`\`\`\nx\n\`\`\`\n${rest}`, "## A", "y"), `## A\ny\n\n${rest}`, underline);
      assert.equal(appendText(`## A\n***\n${rest}`, "y\n", "## A"), `## A\n***\ny\n\n${rest}`, underline);
    }
    assert.equal(replaceSection("# A\nx\n\nSub\n---\ny\n\nTop\n===\nz\n", "# A", "n\n"), "# A\nn\n\nTop\n===\nz\n");
    fails(() => replaceSection("Title\n===\nx\n", "Title", "y"), "no-match", 0);
  });

  it("does not take a rule, a table, a list, a quote, a fence or code for an underlined heading", () => {
    for (const body of [
      "x\n\n---\ny\n",
      "| a | b |\n|---|---|\n| 1 | 2 |\n---\n",
      "a | b\n--- | ---\n1 | 2\n---\n",
      "- item\n---\n",
      "- item\nlazy line\n---\n",
      "- item\n\n  its second paragraph\n---\n",
      "1. item\n===\n---\n",
      "> quoted\n---\n",
      "> quoted\nlazy line\n---\n",
      "```\ntext\n---\n```\n",
      "    code\n---\n",
      "***\n---\n",
    ]) {
      assert.equal(replaceSection(`## A\n${body}## B\n`, "## A", "new\n"), "## A\nnew\n## B\n", JSON.stringify(body));
    }
    assert.equal(replaceSection("---\ntitle\n---\n## A\nx\n", "## A", "y\n"), "---\ntitle\n---\n## A\ny\n");
  });

  it("sees an underlined heading after a fence that ends a quote or a list", () => {
    const rest = "Next\n---\nkeep\n";
    for (const before of ["> quoted\n", "- item\n", "| a |\n"]) {
      assert.equal(replaceSection(`## A\n${before}\`\`\`\nx\n\`\`\`\n${rest}`, "## A", "y"), `## A\ny\n\n${rest}`, before);
    }
  });

  it("takes a row with a cell that holds no dash for text, not a table delimiter", () => {
    for (const row of ["--- | :", "--- |    | ---", "--- | x |"]) {
      const rest = `Next | x\n${row}\n---\nkeep\n`;
      assert.equal(replaceSection(`## A\nx\n\n${rest}`, "## A", "y\n"), `## A\ny\n\n${rest}`, row);
    }
  });

  it("takes no underlined heading from inside an HTML block, until the next blank line", () => {
    for (const body of [
      "<details>\ntext\n---\n",
      "<details>\n<summary>s</summary>\ntext\n---\n",
      "text\n</div>\nmore\n===\n",
      '<DIV class="x">\n***\ntext\n---\n',
      "<table>\n```\nx\n```\ntext\n---\n",
      "<hr/>\ntext\n---\n",
    ]) {
      assert.equal(replaceSection(`## A\n${body}## B\n`, "## A", "new\n"), "## A\nnew\n## B\n", JSON.stringify(body));
    }
    for (const line of ["<span>inline</span>", "<https://example.com>", "<p:x>", "<divider>", "<div/path>"]) {
      assert.equal(replaceSection(`## A\nx\n\n${line}\n---\nkeep\n`, "## A", "y\n"), `## A\ny\n\n${line}\n---\nkeep\n`, line);
    }
    for (const body of ["<div>\n\n", "<div>\ntext\n\n"]) {
      assert.equal(replaceSection(`## A\n${body}Next\n---\n`, "## A", "y"), "## A\ny\n\nNext\n---\n", JSON.stringify(body));
    }
  });
});

describe("long runs in a note", () => {
  it("reads a delimiter-like row of 200 cells at once", () => {
    const row = `--- |${"    |".repeat(200)} x`;
    quickly("row", () => assert.equal(replaceSection(`## A\n${row}\n## B\n`, "## A", "new\n"), "## A\nnew\n## B\n"));
  });

  it("counts a long oldText that overlaps itself at once", () => {
    const text = "a".repeat(524_288);
    quickly("overlap", () => fails(() => applyEdits(text, [{ oldText: "a".repeat(204_800), newText: "" }]), "many-matches", 319_489));
    quickly("miss", () => fails(() => applyEdits(text, [{ oldText: `${"a".repeat(102_400)}b${"a".repeat(102_400)}`, newText: "" }]), "no-match", 0));
  });

  it("reads a header line with a long run of spaces at once", () => {
    const line = `x${" ".repeat(60_000)}y`;
    quickly("header", () => fails(() => stamp(`---\n${line}\n---\n`, { provider: "p", principal: "q", keyId: "k", at: "t" }), "bad-frontmatter", 0));
  });

  it("refuses front matter over the size cap without parsing it", () => {
    const note = `---\n${'"'.repeat(200_000)}: 1\n---\n`;
    quickly("stamp", () => fails(() => stamp(note, { provider: "p", principal: "q", keyId: "k", at: "t" }), "bad-frontmatter", 0));
    quickly("set", () => fails(() => setFrontmatter(note, { a: 1 }, []), "bad-frontmatter", 0));
    quickly("new header", () => fails(() => setFrontmatter("body\n", { a: "x".repeat(70_000) }, []), "bad-frontmatter", 0));
  });

  it("appends after a long run of line breaks at once", () => {
    const breaks = "\n".repeat(200_000);
    quickly("breaks", () => assert.equal(appendText(`${breaks}x`, "y"), `${breaks}x\ny`));
  });

  it("reads a long run of fence marks at once", () => {
    const marks = `## A\n${"`".repeat(200_000)}\u2028\n`;
    quickly("marks", () => assert.equal(appendText(marks, "y", "## A"), `${marks}y\n`));
  });
});

describe("appendText", () => {
  it("appends at the end of the note with exactly one line break before the new text", () => {
    assert.equal(appendText("a\n", "b"), "a\nb\n");
    assert.equal(appendText("a\n\n\n", "b\n"), "a\nb\n\n\n");
    assert.equal(appendText("a", "b"), "a\nb");
    assert.equal(appendText("", "b\n"), "b\n");
  });

  it("appends at the end of a section, keeping the space before the next heading", () => {
    assert.equal(appendText("## A\nfoo\n\n## B\nbar\n", "new", "## A"), "## A\nfoo\nnew\n\n## B\nbar\n");
    assert.equal(appendText("## A\nfoo\n## B\n", "new\n", "## A"), "## A\nfoo\nnew\n## B\n");
  });
});

describe("setFrontmatter", () => {
  const NOTE = "---\n# keep me\ntitle:  'Old'   # trailing\ntags:\n- one\n- two\n\nstatus: open\nblock: |\n  line\n\n  more\nlast: 1\n---\nbody\n";

  it("leaves other lines, comments and order byte for byte", () => {
    assert.equal(
      setFrontmatter(NOTE, { status: "done" }, []),
      NOTE.replace("status: open\n", "status: done\n"),
    );
    assert.equal(setFrontmatter(NOTE, {}, ["tags", "block"]), "---\n# keep me\ntitle:  'Old'   # trailing\n\nstatus: open\nlast: 1\n---\nbody\n");
    assert.equal(setFrontmatter(NOTE, { added: ["x", "y"] }, []), NOTE.replace("last: 1\n", "last: 1\nadded:\n  - x\n  - y\n"));
  });

  it("gives a note without a header one, and leaves it alone when nothing is set", () => {
    assert.equal(setFrontmatter("body\n", { title: "true" }, []), '---\ntitle: "true"\n---\nbody\n');
    assert.equal(setFrontmatter("body\n", {}, ["title"]), "body\n");
  });

  it("refuses a header that does not close or does not parse", () => {
    fails(() => setFrontmatter("---\ntitle: x\n", { a: 1 }, []), "bad-frontmatter");
    fails(() => setFrontmatter("---\ntitle: [x\n---\n", { a: 1 }, []), "bad-frontmatter");
    fails(() => setFrontmatter("---\n- a\n---\n", { a: 1 }, []), "bad-frontmatter");
    fails(() => setFrontmatter("---\n{a: 1}\n---\n", { b: 2 }, []), "bad-frontmatter");
  });
});

describe("stamp", () => {
  it("replaces old pa_* lines, leaves the rest alone and reads back", () => {
    const before = "---\ntitle: t # c\npa_written_by: someone\npa_key_id: |\n  forged\npa_extra: 1\n---\nbody\n";
    const out = stamp(before, STAMP);
    assert.ok(out.startsWith("---\ntitle: t # c\npa_written_by: xai-grokbot\n"), out);
    assert.ok(out.endsWith("---\nbody\n"));
    assert.ok(!out.includes("forged") && !out.includes("someone") && !out.includes("pa_extra"));
    assert.deepEqual(readStamp(out), STAMP);
    const bare: Stamp = { provider: STAMP.provider, principal: STAMP.principal, keyId: STAMP.keyId, at: STAMP.at };
    assert.deepEqual(readStamp(stamp(out, bare)), bare);
    assert.deepEqual(readStamp(stamp("body\n", STAMP)), STAMP);
    assert.equal(readStamp("body\n"), null);
  });

  it("refuses another YAML spelling of a pa_ key", () => {
    for (const line of ['"pa_written_by": x', "'pa_principal': x", "? pa_key_id\n: x", "PA_written_at: x", "a: &k pa_x\n*k : y"]) {
      fails(() => stamp(`---\n${line}\n---\nbody\n`, STAMP), "bad-frontmatter");
    }
  });
});

describe("text handling", () => {
  it("CRLF input becomes LF and nothing else moves", () => {
    assert.equal(toLf("﻿a\r\nb\rc\r\n\r\nd"), "﻿a\nb\rc\n\nd");
    assert.equal(applyEdits(toLf("x\r\ny"), [{ oldText: "y", newText: "z" }]), "x\nz");
  });

  it("refuses invalid UTF-8 as bad-text", () => {
    assert.equal(decodeUtf8(Buffer.from("﻿שלום", "utf8")), "﻿שלום");
    fails(() => decodeUtf8(Uint8Array.from([0x61, 0xff, 0x62])), "bad-text");
  });
});
