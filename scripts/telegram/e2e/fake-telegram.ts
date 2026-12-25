import { appendFileSync } from "node:fs";

export type ApiCall = { ts: number; via: "fetch" | "http"; method: string; chat: number | null; body: any; messageId: number | null };
export type ChatInfo = { type?: string; title?: string; members?: number };

export const MADE_UP_TOKEN = /^1:e2e-[A-Za-z0-9_-]+$/;

export function makeFakeTelegram(token: string, record?: string) {
  if (!MADE_UP_TOKEN.test(token)) throw new Error("fake-telegram: the bot token must be made up (1:e2e-...)");
  const calls: ApiCall[] = [];
  const queue: any[] = [];
  const picked = new Map<number, number>();
  const files = new Map<string, string>();
  const chats = new Map<number, ChatInfo>();
  let polls = 0;
  let nextMessage = 1000;
  let nextUpdate = 1;
  let wake: (() => void) | null = null;
  const waiting: { method: string; resolve: (call: ApiCall) => void }[] = [];

  const ok = (result: unknown) => Response.json({ ok: true, result });
  const note = (call: ApiCall) => {
    calls.push(call);
    for (const w of waiting.filter((w) => w.method === call.method)) w.resolve(call);
    if (record) appendFileSync(record, JSON.stringify({ ts: call.ts, via: call.via, method: call.method, chat: call.chat, message_id: call.messageId, text: call.body.text ?? call.body.caption ?? null, file_name: call.body.file_name ?? null, reply_markup: call.body.reply_markup ?? null, body: call.body }) + "\n");
  };

  async function handle(method: string, body: any, via: "fetch" | "http"): Promise<Response> {
    const chat = body.chat_id != null ? Number(body.chat_id) : null;
    if (method === "getUpdates") {
      polls++;
      const offset = Number(body.offset ?? 0);
      if (!queue.some((u) => u.update_id >= offset)) await new Promise<void>((r) => { wake = r; setTimeout(r, 200); });
      const due = queue.filter((u) => u.update_id >= offset);
      for (const u of due) picked.set(u.update_id, picked.get(u.update_id) ?? Date.now());
      queue.splice(0, queue.length, ...queue.filter((u) => u.update_id >= offset));
      return ok(due);
    }
    const sends = method === "sendMessage" || method === "sendDocument";
    const messageId = sends ? nextMessage++ : null;
    note({ ts: Date.now(), via, method, chat, body, messageId });
    if (method === "getMe") return ok({ id: 1, is_bot: true, username: "e2e_bot" });
    if (method === "getFile") return ok({ file_path: files.get(body.file_id) ?? `documents/${body.file_id}.bin` });
    if (method === "getChat") return ok({ id: chat, type: chats.get(chat!)?.type ?? (chat! < 0 ? "supergroup" : "private"), title: chats.get(chat!)?.title ?? "e2e chat" });
    if (method === "getChatMemberCount") return ok(chats.get(chat!)?.members ?? 2);
    return ok(sends ? { message_id: messageId, chat: { id: chat } } : true);
  }

  async function params(url: URL, body: unknown, type: string): Promise<any> {
    const out: any = Object.fromEntries(url.searchParams);
    if (body instanceof FormData) {
      for (const [key, value] of body.entries()) {
        if (typeof value === "string") out[key] = value;
        else out.file_name = value.name;
      }
    } else if (typeof body === "string" && body) {
      Object.assign(out, type.includes("json") ? JSON.parse(body) : Object.fromEntries(new URLSearchParams(body)));
    }
    return out;
  }

  async function dispatch(url: URL, body: unknown, type: string, via: "fetch" | "http"): Promise<Response> {
    if (url.pathname.startsWith(`/file/bot${token}/`)) return new Response("e2e-bytes");
    if (!url.pathname.startsWith(`/bot${token}/`)) return Response.json({ ok: false, error_code: 401, description: "fake-telegram: not the made-up token" }, { status: 401 });
    return handle(url.pathname.slice(`/bot${token}/`.length), await params(url, body, type), via);
  }

  const fetchImpl = (async (input: any, init?: RequestInit) => {
    const url = new URL(String(input));
    if (url.host !== "api.telegram.org") throw new Error(`fake-telegram: refused ${url.host}`);
    return dispatch(url, init?.body, new Headers(init?.headers).get("content-type") ?? "", "fetch");
  }) as typeof fetch;

  function push(update: object): number {
    const update_id = nextUpdate++;
    queue.push({ update_id, ...update });
    wake?.();
    return update_id;
  }

  function serve() {
    return Bun.serve({
      hostname: "127.0.0.1",
      port: 0,
      async fetch(req) {
        const url = new URL(req.url);
        if (url.pathname === "/control/push") return Response.json({ update_id: push(await req.json() as object) });
        if (url.pathname === "/control/chat") {
          const { chat_id, ...info } = await req.json() as ChatInfo & { chat_id: number };
          chats.set(Number(chat_id), info);
          return Response.json({ ok: true });
        }
        if (url.pathname === "/control/calls") return Response.json(calls);
        if (url.pathname === "/control/wait") {
          const method = url.searchParams.get("method")!;
          return Response.json(calls.find((c) => c.method === method) ?? await new Promise<ApiCall>((resolve) => { waiting.push({ method, resolve }); }));
        }
        const type = req.headers.get("content-type") ?? "";
        const body = type.includes("multipart/") ? await req.formData() : await req.text();
        return dispatch(url, body, type, "http");
      },
    });
  }

  return {
    fetch: fetchImpl,
    calls,
    picked,
    push,
    serve,
    polls: () => polls,
    file: (id: string, path: string) => { files.set(id, path); },
  };
}
export type FakeTelegram = ReturnType<typeof makeFakeTelegram>;
