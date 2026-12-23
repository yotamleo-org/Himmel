/**
 * test-evidence-kind.mjs — unit tests for inferEvidenceKind.
 *
 * Run: node tests/test-evidence-kind.mjs
 * (from marketplace/plugins/obsidian-triage/)
 *
 * No npm deps, no I/O: pure inference over plain objects.
 */
import { inferEvidenceKind } from "../tools/lib/evidence-kind.mjs";

let pass = 0;
let fail = 0;

function assert(desc, expected, actual) {
  const exp = JSON.stringify(expected);
  const act = JSON.stringify(actual);
  if (exp === act) {
    console.log(`  PASS  ${desc}`);
    pass++;
  } else {
    console.log(`  FAIL  ${desc}`);
    console.log(`         expected: ${exp}`);
    console.log(`         actual:   ${act}`);
    fail++;
  }
}

assert(
  "github+research+framework → ['concepts','tools'] (sorted, both present)",
  ["concepts", "tools"],
  inferEvidenceKind({ type: "research", url: "https://github.com/foo/bar", tags: ["framework", "rag"] })
);

assert(
  "type:tweet → ['authors']",
  ["authors"],
  inferEvidenceKind({ type: "tweet" })
);

assert(
  "type:article → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ type: "article" })
);

assert(
  "type:youtube → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ type: "youtube" })
);

assert(
  "type:newsletter → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ type: "newsletter" })
);

assert(
  "type:reddit → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ type: "reddit" })
);

assert(
  "url with github.com → ['tools']",
  ["tools"],
  inferEvidenceKind({ url: "https://github.com/owner/repo" })
);

assert(
  "url with GITHUB.COM (uppercase) → ['tools']",
  ["tools"],
  inferEvidenceKind({ url: "https://GITHUB.COM/owner/repo" })
);

assert(
  "tag 'tool' → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["tool"] })
);

assert(
  "tag 'cli' → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["cli"] })
);

assert(
  "tag 'plugin' → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["plugin"] })
);

assert(
  "tag 'concept' → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ tags: ["concept"] })
);

assert(
  "tag 'mental-model' → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ tags: ["mental-model"] })
);

assert(
  "tag 'author' → ['authors']",
  ["authors"],
  inferEvidenceKind({ tags: ["author"] })
);

assert(
  "tag 'person' → ['authors']",
  ["authors"],
  inferEvidenceKind({ tags: ["person"] })
);

assert(
  "tag 'question' → ['questions']",
  ["questions"],
  inferEvidenceKind({ tags: ["question"] })
);

assert(
  "tag 'open-question' → ['questions']",
  ["questions"],
  inferEvidenceKind({ tags: ["open-question"] })
);

assert(
  "tag 'pattern' → ['patterns']",
  ["patterns"],
  inferEvidenceKind({ tags: ["pattern"] })
);

assert(
  "tag 'patterns' → ['patterns']",
  ["patterns"],
  inferEvidenceKind({ tags: ["patterns"] })
);

assert(
  "clip matching nothing → ['misc']",
  ["misc"],
  inferEvidenceKind({ type: "note" })
);

assert(
  "inferEvidenceKind({}) → ['misc'], no throw",
  ["misc"],
  inferEvidenceKind({})
);

assert(
  "inferEvidenceKind({type:undefined, url:undefined, tags:undefined}) → ['misc']",
  ["misc"],
  inferEvidenceKind({ type: undefined, url: undefined, tags: undefined })
);

assert(
  "tool + cli tags both → tools (deduped, not doubled)",
  ["tools"],
  inferEvidenceKind({ tags: ["tool", "cli"] })
);

assert(
  "questions + patterns + concepts → sorted ['concepts','patterns','questions']",
  ["concepts", "patterns", "questions"],
  inferEvidenceKind({ type: "article", tags: ["pattern", "question"] })
);

assert(
  "tag 'TOOL' (uppercase) → ['tools'] (case-insensitive)",
  ["tools"],
  inferEvidenceKind({ tags: ["TOOL"] })
);

assert(
  "tag '  tool  ' (whitespace) → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["  tool  "] })
);

assert(
  "tag 'framework' alone → ['concepts','tools'] (maps to both)",
  ["concepts", "tools"],
  inferEvidenceKind({ tags: ["framework"] })
);

assert(
  "type:tweet + tag 'author' → ['authors'] (deduped)",
  ["authors"],
  inferEvidenceKind({ type: "tweet", tags: ["author"] })
);

assert(
  "when tools matched, misc absent",
  ["tools"],
  inferEvidenceKind({ url: "https://github.com/a/b" })
);

assert(
  "empty tags array, no type/url → ['misc']",
  ["misc"],
  inferEvidenceKind({ tags: [] })
);

assert(
  "tag 'repo' → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["repo"] })
);

assert(
  "tag 'sdk' → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["sdk"] })
);

assert(
  "tag 'library' → ['tools']",
  ["tools"],
  inferEvidenceKind({ tags: ["library"] })
);

assert(
  "tag 'idea' → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ tags: ["idea"] })
);

assert(
  "tag 'theory' → ['concepts']",
  ["concepts"],
  inferEvidenceKind({ tags: ["theory"] })
);

console.log("");
console.log(`Results: ${pass} passed, ${fail} failed`);
if (fail > 0) process.exit(1);
