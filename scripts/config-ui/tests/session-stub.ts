// A stored login in the stub keyring, plus the operator fixture seam, for tests that write a protected setting.
import { randomBytes, scryptSync } from "node:crypto";
import { join } from "node:path";
import { stubKeyring } from "./keyring-stub";

export const OPERATOR_CLEAN = join(import.meta.dir, "../../himmelctl/test/fixtures/operator-proc-clean");

export function sessionStub(dir: string) {
  const password = "pw-" + randomBytes(12).toString("hex");
  const salt = randomBytes(16).toString("hex");
  const keyring = stubKeyring(dir);
  keyring.put("HIMMEL_UI_LOGIN", JSON.stringify({ user: "operator", salt, hash: scryptSync(password, salt, 64).toString("hex") }));
  const cookie = async (base: string) => {
    const r = await fetch(`${base}/api/login`, {
      method: "POST", headers: { "content-type": "application/json", origin: base }, body: JSON.stringify({ user: "operator", password }),
    });
    return (r.headers.get("set-cookie") ?? "").split(";")[0];
  };
  return { env: keyring.env, cookie };
}
