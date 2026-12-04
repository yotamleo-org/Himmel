import { expect, test } from "bun:test";
import { GROUP_ANONYMOUS_BOT_ID, cwdForChat, isAllowed, isGroupAllowed, isOperatorIdentity, operatorChatId, requireMentionForChat, vaultForChat } from "./gate";

test("allows listed sender, rejects others", () => {
  const access = { dmPolicy: "allowlist", allowFrom: ["123", "456"] };
  expect(isAllowed(access, 123)).toBe(true);
  expect(isAllowed(access, "456")).toBe(true);
  expect(isAllowed(access, 999)).toBe(false);
});

test("fails closed on missing allowlist", () => {
  expect(isAllowed({}, 123)).toBe(false);
  expect(isAllowed({ dmPolicy: "allowlist" }, 123)).toBe(false);
});

test("fails closed on empty allowlist", () => {
  expect(isAllowed({ dmPolicy: "allowlist", allowFrom: [] }, 123)).toBe(false);
});

test("fails closed on malformed allowlist", () => {
  expect(isAllowed({ allowFrom: "123" } as any, 123)).toBe(false);
  expect(isAllowed(null as any, 123)).toBe(false);
  expect(isAllowed(undefined as any, 123)).toBe(false);
});

test("isGroupAllowed: allows a chat_id present in groups, rejects others", () => {
  const access = { allowFrom: ["1"], groups: { "-1009999999": {} } };
  expect(isGroupAllowed(access, -1009999999)).toBe(true);
  expect(isGroupAllowed(access, "-1009999999")).toBe(true);
  expect(isGroupAllowed(access, -999)).toBe(false);
  expect(isGroupAllowed(access, 1000000001)).toBe(false);
});

test("isGroupAllowed: fails closed on missing/empty/malformed groups", () => {
  expect(isGroupAllowed({}, -1009999999)).toBe(false);
  expect(isGroupAllowed({ groups: {} }, -1009999999)).toBe(false);
  expect(isGroupAllowed({ groups: ["-1009999999"] } as any, -1009999999)).toBe(false);
  expect(isGroupAllowed({ groups: "-1009999999" } as any, -1009999999)).toBe(false);
  expect(isGroupAllowed(null as any, -1009999999)).toBe(false);
  expect(isGroupAllowed(undefined as any, -1009999999)).toBe(false);
});

test("isGroupAllowed: a non-empty per-group allowFrom restricts senders (fork GroupPolicy)", () => {
  const access = { groups: { "-50": { allowFrom: ["123"] } } };
  expect(isGroupAllowed(access, -50, 123)).toBe(true);
  expect(isGroupAllowed(access, -50, "123")).toBe(true);
  expect(isGroupAllowed(access, -50, 999)).toBe(false);
  expect(isGroupAllowed(access, -50)).toBe(false);
});

test("isGroupAllowed: empty/missing per-group allowFrom admits any member; requireMention is out of scope here", () => {
  expect(isGroupAllowed({ groups: { "-50": { allowFrom: [] } } }, -50, 999)).toBe(true);
  expect(isGroupAllowed({ groups: { "-50": { requireMention: true } } }, -50, 999)).toBe(true);
});

const OPTED_IN = { allowFrom: ["1000000001"], groups: { "-1009999999": { trustAnonymousAdmins: true } } };

test("isOperatorIdentity: the anonymous-admin id is operator in an opted-in group", () => {
  expect(isOperatorIdentity(OPTED_IN, 1000000001, -1009999999)).toBe(true);
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -1009999999)).toBe(true);
  expect(isOperatorIdentity(OPTED_IN, "1087968824", "-1009999999")).toBe(true);
});

test("isOperatorIdentity: allow-listing alone does NOT trust anonymous admins", () => {
  const noOptIn = { allowFrom: ["1000000001"], groups: { "-1009999999": {} } };
  expect(isOperatorIdentity(noOptIn, GROUP_ANONYMOUS_BOT_ID, -1009999999)).toBe(false);
  expect(isOperatorIdentity(noOptIn, 1000000001, -1009999999)).toBe(true);
  const optedOut = { allowFrom: ["1000000001"], groups: { "-1009999999": { trustAnonymousAdmins: false } } };
  expect(isOperatorIdentity(optedOut, GROUP_ANONYMOUS_BOT_ID, -1009999999)).toBe(false);
});

test("isOperatorIdentity: a mismatched sender_chat is refused; matching and absent pass", () => {
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -1009999999, -1009999999)).toBe(true);
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -1009999999, "-1009999999")).toBe(true);
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -1009999999, -777)).toBe(false);
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -1009999999, undefined)).toBe(true);
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -1009999999, null)).toBe(true);
  expect(isOperatorIdentity(OPTED_IN, 1000000001, -1009999999, -777)).toBe(true);
});

test("isOperatorIdentity: the anonymous-admin id is NOT operator outside its opted-in group", () => {
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
  expect(isOperatorIdentity(OPTED_IN, GROUP_ANONYMOUS_BOT_ID, 1087968824)).toBe(false);
  expect(isOperatorIdentity(OPTED_IN, 9, -1009999999)).toBe(false);
});

test("isOperatorIdentity: a per-group allowFrom that excludes the anon id keeps it out", () => {
  const access = { allowFrom: ["5"], groups: { "-50": { allowFrom: ["9"], trustAnonymousAdmins: true } } };
  expect(isOperatorIdentity(access, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
  expect(isOperatorIdentity(access, 9, -50)).toBe(false);
  expect(isOperatorIdentity(access, 5, -50)).toBe(true);
  const listed = { allowFrom: ["5"], groups: { "-50": { allowFrom: ["9", "1087968824"], trustAnonymousAdmins: true } } };
  expect(isOperatorIdentity(listed, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(true);
});

test("isOperatorIdentity: the anon id in the GLOBAL allowFrom grants nothing", () => {
  const misconfigured = { allowFrom: ["1000000001", "1087968824"], groups: { "-50": {} } };
  expect(isOperatorIdentity(misconfigured, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
  expect(isOperatorIdentity(misconfigured, GROUP_ANONYMOUS_BOT_ID, 12345)).toBe(false);
  expect(isOperatorIdentity(misconfigured, GROUP_ANONYMOUS_BOT_ID, -1)).toBe(false);
  const optedIn = { allowFrom: ["1000000001", "1087968824"], groups: { "-50": { trustAnonymousAdmins: true } } };
  expect(isOperatorIdentity(optedIn, GROUP_ANONYMOUS_BOT_ID, -50, -777)).toBe(false);
  expect(isOperatorIdentity(optedIn, GROUP_ANONYMOUS_BOT_ID, -50, -50)).toBe(true);
  expect(isOperatorIdentity(misconfigured, 1000000001, -50)).toBe(true);
});

test("isOperatorIdentity: fails closed when no operator identity is configured", () => {
  expect(isOperatorIdentity({}, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
  expect(isOperatorIdentity({ groups: { "-50": { trustAnonymousAdmins: true } } }, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
  expect(isOperatorIdentity({ allowFrom: [], groups: { "-50": { trustAnonymousAdmins: true } } }, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
  expect(isOperatorIdentity(null as any, 5, -50)).toBe(false);
  expect(isOperatorIdentity(undefined as any, GROUP_ANONYMOUS_BOT_ID, -50)).toBe(false);
});

test("vaultForChat: a group's own vault wins", () => {
  const access = { defaultVault: "/luna", groups: { "-1001234567890": { vault: "/salus" } } };
  expect(vaultForChat(access, -1001234567890)).toBe("/salus");
  expect(vaultForChat(access, "-1001234567890")).toBe("/salus");
});

test("vaultForChat: a group without its own vault falls back to defaultVault", () => {
  const access = { defaultVault: "/luna", groups: { "-50": {} } };
  expect(vaultForChat(access, -50)).toBe("/luna");
});

test("vaultForChat: an unknown chat still gets defaultVault (covers DMs too)", () => {
  const access = { defaultVault: "/luna", groups: { "-50": {} } };
  expect(vaultForChat(access, -999)).toBe("/luna");
  expect(vaultForChat(access, 1000000001)).toBe("/luna");
});

test("vaultForChat: null when no vault and no default (fails closed → file nothing)", () => {
  expect(vaultForChat({ groups: { "-50": {} } }, -50)).toBeNull();
  expect(vaultForChat({}, -50)).toBeNull();
  expect(vaultForChat(null as any, -50)).toBeNull();
  expect(vaultForChat(undefined as any, -50)).toBeNull();
});

test("cwdForChat: a group's own cwd is returned", () => {
  const access = { groups: { "-5553924158": { cwd: "C:/x/ggs-local" } } };
  expect(cwdForChat(access, -5553924158)).toBe("C:/x/ggs-local");
  expect(cwdForChat(access, "-5553924158")).toBe("C:/x/ggs-local");
});

test("cwdForChat: a group without cwd gets null (no default fallback)", () => {
  const access = { defaultVault: "/luna", groups: { "-50": {} } };
  expect(cwdForChat(access, -50)).toBeNull();
});

test("cwdForChat: an unknown chat gets null and never inherits defaultVault", () => {
  const access = { defaultVault: "/luna", groups: { "-5553924158": { cwd: "C:/x/ggs-local" } } };
  expect(cwdForChat(access, -999)).toBeNull();
  expect(cwdForChat(access, 1000000001)).toBeNull();
});

test("cwdForChat: missing/empty access fails closed", () => {
  expect(cwdForChat({}, -50)).toBeNull();
  expect(cwdForChat(null as any, -50)).toBeNull();
  expect(cwdForChat(undefined as any, -50)).toBeNull();
});

test("cwdForChat: a RELATIVE cwd is refused (absolute paths only)", () => {
  expect(cwdForChat({ groups: { "-50": { cwd: "ggs-local" } } }, -50)).toBeNull();
  expect(cwdForChat({ groups: { "-50": { cwd: "./ggs-local" } } }, -50)).toBeNull();
  expect(cwdForChat({ groups: { "-50": { cwd: "../ggs-local" } } }, -50)).toBeNull();
  expect(cwdForChat({ groups: { "-50": { cwd: "" } } }, -50)).toBeNull();
});
test("cwdForChat: accepts the absolute shapes access.json actually carries", () => {
  expect(cwdForChat({ groups: { "-50": { cwd: "C:/Users/x/ggs-local" } } }, -50)).toBe("C:/Users/x/ggs-local");
  expect(cwdForChat({ groups: { "-50": { cwd: "C:\\Users\\x\\ggs-local" } } }, -50)).toBe("C:\\Users\\x\\ggs-local");
  expect(cwdForChat({ groups: { "-50": { cwd: "/home/x/ggs-local" } } }, -50)).toBe("/home/x/ggs-local");
  expect(cwdForChat({ groups: { "-50": { cwd: "\\\\server\\share" } } }, -50)).toBe("\\\\server\\share");
});

test("cwdForChat: a malformed (non-string) cwd is refused at the boundary", () => {
  expect(cwdForChat({ groups: { "-50": { cwd: 7 as any } } }, -50)).toBeNull();
  expect(cwdForChat({ groups: { "-50": { cwd: true as any } } }, -50)).toBeNull();
  expect(cwdForChat({ groups: { "-50": { cwd: ["/x"] as any } } }, -50)).toBeNull();
  expect(cwdForChat({ groups: { "-50": { cwd: { path: "/x" } as any } } }, -50)).toBeNull();
});

test("requireMentionForChat: true only for a group with requireMention:true", () => {
  const access = { groups: { "-5245475441": { requireMention: true }, "-50": {} } };
  expect(requireMentionForChat(access, -5245475441)).toBe(true);
  expect(requireMentionForChat(access, "-5245475441")).toBe(true);
  expect(requireMentionForChat(access, -50)).toBe(false);
});

test("requireMentionForChat: unknown chat and missing/empty access default to false (unaffected, including DMs)", () => {
  expect(requireMentionForChat({ groups: { "-50": { requireMention: true } } }, -999)).toBe(false);
  expect(requireMentionForChat({}, -50)).toBe(false);
  expect(requireMentionForChat(null as any, -50)).toBe(false);
  expect(requireMentionForChat(undefined as any, -50)).toBe(false);
});

test("operatorChatId returns the global allowFrom DM, and fails closed otherwise", () => {
  expect(operatorChatId({ allowFrom: ["1000000001"] })).toBe(1000000001);
  expect(operatorChatId({ allowFrom: ["1000000001", "1000000002"] })).toBe(1000000001);
  expect(operatorChatId({ allowFrom: [] })).toBe(null);
  expect(operatorChatId({})).toBe(null);
  expect(operatorChatId(null as any)).toBe(null);
  expect(operatorChatId(undefined as any)).toBe(null);
  expect(operatorChatId({ allowFrom: ["not-a-number"] })).toBe(null);
  expect(operatorChatId({ allowFrom: [""] })).toBe(null);
  expect(operatorChatId({ allowFrom: ["  "] })).toBe(null);
  expect(operatorChatId({ allowFrom: ["0"] })).toBe(null);
  expect(operatorChatId({ allowFrom: [{} as any] })).toBe(null);
  expect(operatorChatId({ allowFrom: "1000000001" as any })).toBe(null);
  expect(operatorChatId({ allowFrom: {} as any })).toBe(null);
  expect(operatorChatId({ allowFrom: ["-1001234567890"] })).toBe(null);
  expect(operatorChatId({ allowFrom: ["1.5"] })).toBe(null);
  expect(operatorChatId({ allowFrom: [1000000001 as any] })).toBe(1000000001);
});
