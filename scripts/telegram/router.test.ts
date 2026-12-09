import { expect, test } from "bun:test";
import { brakeClaim, classify } from "./router";

test("classifies approve <pr> <hex> and routes a malformed line nowhere", () => {
  expect(classify("approve 7 a1a1a1a")).toEqual({ kind: "approve", pr: 7, prefix: "a1a1a1a" });
  expect(classify("  Approve #123 A1B2C3D4  ")).toEqual({ kind: "approve", pr: 123, prefix: "a1b2c3d4" });
  expect(classify(`approve 7 ${"a".repeat(40)}`)).toEqual({ kind: "approve", pr: 7, prefix: "a".repeat(40) });
  expect(classify("approve 7 abc")).toEqual({ kind: "approve", pr: 7, prefix: "abc" });
  for (const t of ["approve", "approve 7", "approve seven a1a1a1a", "approve 7 zzzzzzz", "approve 0 a1a1a1a", "approve 1234567 a1a1a1a", `approve 7 ${"a".repeat(41)}`, "approve 7 a1a1a1a now", "approve 7\na1a1a1a x", "please approve 7 a1a1a1a", "approved 7 a1a1a1a", "/approve 7 a1a1a1a"]) {
    expect(classify(t).kind, t).toBe("chat");
  }
});

test("classifies control/dispatch/followup/chat + validates key", () => {
  expect(classify("status")).toEqual({ kind: "control", verb: "status" });
  expect(classify("stop ACME-9")).toEqual({ kind: "control", verb: "stop", ticket: "ACME-9" });
  expect(classify("work on ACME-216")).toEqual({ kind: "dispatch", ticket: "ACME-216" });
  expect(classify("ABC-216: also do Z")).toEqual({ kind: "followup", ticket: "ABC-216", text: "also do Z" });
  expect(classify("hello there")).toEqual({ kind: "chat", text: "hello there" });
  expect(classify("work on lol-rm -rf")).toEqual({ kind: "chat", text: "work on lol-rm -rf" });
});

test("classifies /arm auto-commands (ticket|path + optional time), default smart", () => {
  expect(classify("/arm ACME-389")).toEqual({ kind: "auto", op: "arm-resume", arg: "ACME-389", time: "smart" });
  expect(classify("/arm handovers/yotam/x.md")).toEqual({ kind: "auto", op: "arm-resume", arg: "handovers/yotam/x.md", time: "smart" });
  expect(classify("/arm ACME-389 at 02:00")).toEqual({ kind: "auto", op: "arm-resume", arg: "ACME-389", time: "02:00" });
  expect(classify("/arm ACME-389 auto")).toEqual({ kind: "auto", op: "arm-resume", arg: "ACME-389", time: "auto" });
  expect(classify("/arm ACME-389 smart")).toEqual({ kind: "auto", op: "arm-resume", arg: "ACME-389", time: "smart" });
  expect(classify("  /arm ACME-389  ")).toEqual({ kind: "auto", op: "arm-resume", arg: "ACME-389", time: "smart" });
});

test("/arm with bad/missing pieces or mid-text falls through to chat (never auto)", () => {
  expect(classify("/arm ACME-389 at 99:99")).toEqual({ kind: "chat", text: "/arm ACME-389 at 99:99" });
  expect(classify("/arm ACME-389 at 2pm")).toEqual({ kind: "chat", text: "/arm ACME-389 at 2pm" });
  expect(classify("/arm ACME-389 now")).toEqual({ kind: "chat", text: "/arm ACME-389 now" });
  expect(classify("/arm")).toEqual({ kind: "chat", text: "/arm" });
  expect(classify("please /arm ACME-389")).toEqual({ kind: "chat", text: "please /arm ACME-389" });
});

test("classifies /mergepub <pr> <sha12> auto-commands", () => {
  expect(classify("/mergepub 123 abcdef123456")).toEqual({ kind: "auto", op: "merge-public", arg: "123", time: "abcdef123456" });
  expect(classify("/mergepub #123 abcdef123456")).toEqual({ kind: "auto", op: "merge-public", arg: "123", time: "abcdef123456" });
  const sha40 = "0123456789abcdef0123456789abcdef01234567".slice(0, 40);
  expect(classify(`/mergepub 9 ${sha40}`)).toEqual({ kind: "auto", op: "merge-public", arg: "9", time: sha40 });
  expect(classify("/MERGEPUB 123 ABCDEF123456")).toEqual({ kind: "auto", op: "merge-public", arg: "123", time: "abcdef123456" });
  expect(classify("  /mergepub 123 abcdef123456  ")).toEqual({ kind: "auto", op: "merge-public", arg: "123", time: "abcdef123456" });
});

test("/mergepub with bad/missing pieces or mid-text falls through to chat (never auto)", () => {
  expect(classify("/mergepub 123 abcdef12345")).toEqual({ kind: "chat", text: "/mergepub 123 abcdef12345" });
  const sha41 = "0123456789abcdef0123456789abcdef012345678";
  expect(classify(`/mergepub 123 ${sha41}`)).toEqual({ kind: "chat", text: `/mergepub 123 ${sha41}` });
  expect(classify("/mergepub 123 not-a-sha")).toEqual({ kind: "chat", text: "/mergepub 123 not-a-sha" });
  expect(classify("/mergepub abc abcdef123456")).toEqual({ kind: "chat", text: "/mergepub abc abcdef123456" });
  expect(classify("/mergepub 1234567 abcdef123456")).toEqual({ kind: "chat", text: "/mergepub 1234567 abcdef123456" });
  expect(classify("/mergepub 123")).toEqual({ kind: "chat", text: "/mergepub 123" });
  expect(classify("/mergepub")).toEqual({ kind: "chat", text: "/mergepub" });
  expect(classify("please /mergepub 123 abcdef123456")).toEqual({ kind: "chat", text: "please /mergepub 123 abcdef123456" });
  expect(classify("/mergepub 123 abcdef123456 please")).toEqual({ kind: "chat", text: "/mergepub 123 abcdef123456 please" });
});

test("/restart classifies as the restart auto-op, rung in arg", () => {
  expect(classify("/restart")).toEqual({ kind: "auto", op: "restart", arg: "poller", time: "-" });
  expect(classify("  /restart  ")).toEqual({ kind: "auto", op: "restart", arg: "poller", time: "-" });
  expect(classify("/RESTART")).toEqual({ kind: "auto", op: "restart", arg: "poller", time: "-" });
  expect(classify("/restart full")).toEqual({ kind: "auto", op: "restart", arg: "full", time: "-" });
  expect(classify("/restart FULL")).toEqual({ kind: "auto", op: "restart", arg: "full", time: "-" });
});

test("/restart is anchored on the WHOLE message — anything else is chat", () => {
  for (const t of [
    "please /restart the bridge",
    "/restart now",
    "/restart full please",
    "/restarted",
    "/restart --hard",
    "/restart poller",
  ]) {
    expect(classify(t).kind).toBe("chat");
  }
});

test("/chief is case-insensitive and accepts /chief@<bot>", () => {
  expect(classify("/Chief foo bar baz")).toEqual({ kind: "console", name: "foo", text: "bar baz" });
  expect(classify("/CHIEF@MyBot foo bar")).toEqual({ kind: "console", name: "foo", text: "bar" });
  expect(classify("/chief@mybot hello there", "MyBot")).toEqual({ kind: "console", name: "hello", text: "there" });
  expect(classify("/chief@mybot\nfoo bar")).toEqual({ kind: "console", name: "foo", text: "bar" });
  expect(classify("/chief@mybot just text")).toEqual({ kind: "console", name: "just", text: "text" });
  expect(classify("/Chiefs")).toEqual({ kind: "consoles" });
  expect(classify("/chiefs@mybot", "mybot")).toEqual({ kind: "consoles" });
});

test("a mid-text, trailing, or other-bot /chief stays chat", () => {
  for (const t of [
    "Note that we had the issue when console is in queue again /chief. Let's also use the cloud",
    "please /chief foo bar",
    "again /chief",
    "/consolex foo bar",
    "/chiefs foo",
    "/chief@",
    "/chief@bad-bot foo bar",
  ]) expect(classify(t).kind).toBe("chat");
  expect(classify("/chief@otherbot foo bar", "mybot").kind).toBe("chat");
  expect(classify("/chiefs@otherbot", "mybot").kind).toBe("chat");
});

test("/chief and /chiefs route like /console and /consoles", () => {
  expect(classify("/chief foo bar baz")).toEqual({ kind: "console", name: "foo", text: "bar baz" });
  expect(classify("/Chief@mybot just text", "mybot")).toEqual({ kind: "console", name: "just", text: "text" });
  expect(classify("/chiefs")).toEqual({ kind: "consoles" });
  for (const t of ["/chiefx foo bar", "/chiefs foo", "please /chief foo bar"]) expect(classify(t).kind).toBe("chat");
});

test("the old /console and /consoles aliases are gone and classify as chat", () => {
  for (const t of ["/console x", "/console foo bar baz", "/console@mybot foo bar", "/consoles"]) {
    expect(classify(t, "mybot").kind).toBe("chat");
  }
});

test("fleet verbs are case-insensitive and accept /cmd@<bot>", () => {
  expect(classify("/Fleet")).toEqual({ kind: "fleet", verb: "status" });
  expect(classify("/fleet@MyBot", "mybot")).toEqual({ kind: "fleet", verb: "status" });
  expect(classify("/fleet@anybot").kind).toBe("chat");
  expect(classify("/go@anybot N1").kind).toBe("chat");
  expect(classify("/halt@anybot")).toEqual({ kind: "fleet", verb: "halt" });
  expect(classify("/WORKERS")).toEqual({ kind: "fleet", verb: "workers" });
  expect(classify("/legs")).toEqual({ kind: "fleet", verb: "workers" });
  expect(classify("/HALT")).toEqual({ kind: "fleet", verb: "halt" });
  expect(classify("/halt@mybot", "mybot")).toEqual({ kind: "fleet", verb: "halt" });
  expect(classify("/Go N1490")).toEqual({ kind: "fleet", verb: "go?", worker: "N1490" });
  expect(classify("/GO@mybot N1490", "mybot")).toEqual({ kind: "fleet", verb: "go?", worker: "N1490" });
  expect(classify("/Push@mybot Worker_A", "mybot")).toEqual({ kind: "fleet", verb: "push", worker: "Worker_A" });
  expect(classify("/halt@mybot N1490", "mybot")).toEqual({ kind: "fleet", verb: "halt", worker: "N1490" });
});

test("malformed or other-bot fleet shapes keep their refusal/chat split", () => {
  for (const t of ["/Go", "/go@mybot", "/fleet@mybot now", "/Go ../x", "/push@mybot a b"]) expect(classify(t, "mybot").kind).toBe("fleet-malformed");
  for (const t of ["/fleet@otherbot", "/go@otherbot N1", "/lockdown@otherbot", "/gopher", "/workersx", "/legsx", "/fleet@", "/fleet@bad-bot"]) expect(classify(t, "mybot").kind).toBe("chat");
});

test("/lockdown is case-insensitive and accepts /lockdown@<bot>", () => {
  expect(classify("/Lockdown")).toEqual({ kind: "lockdown" });
  expect(classify("/LOCKDOWN@MyBot", "mybot")).toEqual({ kind: "lockdown" });
  expect(classify("/lockdown now").kind).toBe("chat");
});

test("/Arm and /arm@<bot> (and other auto ops) authorise nothing", () => {
  for (const t of ["/Arm ACME-389", "/ARM ACME-389", "/arm@mybot ACME-389", "/Arm@mybot ACME-389 at 02:00",
    "/Mergepub@mybot 12 0123456789ab", "/restart@mybot", "/Restart@mybot full", "/Station-Status", "/confirm@mybot 0123abcd", "/Cr-Reset 12", "/cr-grant-delta@mybot 12 " + "a".repeat(40)]) {
    expect(classify(t, "mybot").kind).toBe("chat");
  }
});

const RID = "brk-1-20261207T120000Z-ab12";

test("BR1: well-formed brake forms are claimed with their kind, in any case", () => {
  expect(brakeClaim("/brake")).toMatchObject({ kind: "brake", text: "", tagged: false });
  expect(brakeClaim("/BRAKE hold merges now")).toMatchObject({ kind: "brake", text: "hold merges now" });
  expect(brakeClaim("/Kill x")).toMatchObject({ kind: "kill", reason: "x" });
  expect(brakeClaim("/kill")).toMatchObject({ kind: "kill", reason: "" });
  expect(brakeClaim("/kill confirm 0a1b2c3d")).toMatchObject({ kind: "kill-confirm", code: "0a1b2c3d" });
  expect(brakeClaim(`/RESUME ${RID}`)).toMatchObject({ kind: "resume", receipt: RID });
  expect(brakeClaim("/resume confirm 0a1b2c3d")).toMatchObject({ kind: "resume-confirm", code: "0a1b2c3d" });
  expect(brakeClaim("  /brake  ")).toMatchObject({ kind: "brake" });
  expect(brakeClaim("/kill confirmation of reasons")).toMatchObject({ kind: "kill", reason: "confirmation of reasons" });
});

test("BR2: a leading model tag is stripped and marks the claim tagged", () => {
  expect(brakeClaim("model: opus /kill")).toMatchObject({ kind: "kill", tagged: true });
  expect(brakeClaim("MODEL:X /brake")).toMatchObject({ kind: "brake", tagged: true });
  expect(brakeClaim("/brake")).toMatchObject({ tagged: false });
});

test("BR3: malformed confirms and resumes are claimed as brake-malformed", () => {
  expect(brakeClaim("/kill confirm 0A1B2C3D")).toMatchObject({ kind: "brake-malformed", verb: "kill", confirm: true });
  expect(brakeClaim("/kill confirm xyz")).toMatchObject({ kind: "brake-malformed", verb: "kill", confirm: true });
  expect(brakeClaim("/kill confirm")).toMatchObject({ kind: "brake-malformed", verb: "kill", confirm: true });
  expect(brakeClaim("/kill confirm 0a1b2c3d extra")).toMatchObject({ kind: "brake-malformed", verb: "kill", confirm: true });
  expect(brakeClaim("/resume confirm")).toMatchObject({ kind: "brake-malformed", verb: "resume", confirm: true });
  expect(brakeClaim("/resume nonsense")).toMatchObject({ kind: "brake-malformed", verb: "resume", confirm: false });
  expect(brakeClaim("/resume")).toMatchObject({ kind: "brake-malformed", verb: "resume", confirm: false });
  expect(brakeClaim(`/resume ${RID.toUpperCase()}`)).toMatchObject({ kind: "brake-malformed", verb: "resume" });
});

test("BR4: @botname is matched against the known bot username, case-insensitively", () => {
  expect(brakeClaim("/brake@ourbot", "ourbot")).toMatchObject({ kind: "brake" });
  expect(brakeClaim("/brake@OurBot x", "ourbot")).toMatchObject({ kind: "brake", text: "x" });
  expect(brakeClaim("/kill@ourbot", "OURBOT")).toMatchObject({ kind: "kill" });
  expect(brakeClaim("/brake@otherbot", "ourbot")).toBeNull();
  expect(brakeClaim("/kill@otherbot why", "ourbot")).toBeNull();
  expect(brakeClaim("/brake@x", null)).toMatchObject({ kind: "brake-malformed", verb: "brake" });
  expect(brakeClaim("/kill@x")).toMatchObject({ kind: "brake-malformed", verb: "kill" });
});

test("BR5: near-miss words are not claimed and classify is unchanged", () => {
  for (const t of ["/brakes", "/killall", "/resumed", "brake now", "please /brake", "/brake_now", "/kill-all", "hello"]) {
    expect(brakeClaim(t), t).toBeNull();
  }
  expect(classify("/brake").kind).toBe("chat");
  expect(classify("/kill").kind).toBe("chat");
  expect(classify("/lockdown")).toEqual({ kind: "lockdown" });
});
