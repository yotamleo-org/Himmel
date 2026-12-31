// The login form.
const nextRaw = new URLSearchParams(location.search).get("next");
const next = nextRaw !== null && /^\/(?![/\\])/.test(nextRaw) && !/[\\\u0000-\u001f\u007f]/.test(nextRaw) && new URL(nextRaw, location.origin).origin === location.origin ? nextRaw : "/";
const form = document.getElementById("login");
const status = document.getElementById("status");
form.addEventListener("submit", async (e) => {
  e.preventDefault();
  const f = new FormData(form);
  status.textContent = "";
  let r;
  try {
    r = await fetch("/api/login", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ user: f.get("user"), password: f.get("password") }) });
  } catch (_) { status.textContent = "The server did not answer."; return; }
  form.elements.password.value = "";
  if (r.ok) { location.replace(next); return; }
  if (r.status === 429) { status.textContent = `Too many failed logins. Retry in ${r.headers.get("retry-after")} s.`; return; }
  let why = "";
  try { why = (await r.json()).error || ""; } catch (_) { }
  status.textContent = why || `The server answered ${r.status}.`;
});
