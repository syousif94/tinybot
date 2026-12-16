import files from "virtual:assets";
import { confirm, confirmByEmail, findByLink, maintain, subscribe, Subscriber, syncContact, tracked } from "./list";
import { codePage, confirmPage, listPage, loginPage, message } from "./pages";
import { sendCode } from "./resend";
import { allow, cleanEmail, DAY, Env, getSetting, hmac, HOUR, isAdmin, MINUTE, randomCode, randomToken, safeEqual } from "./util";

const COOKIE = "__Host-tinybot";
const SESSION = 30 * DAY;

const redirect = (to: string, headers: HeadersInit = {}) => new Response(null, { status: 303, headers: { location: to, ...headers } });
const ip = (req: Request) => req.headers.get("cf-connecting-ip") ?? "unknown";

function asset(req: Request, url: URL): Response {
  const file = files[url.pathname === "/" ? "/index.html" : url.pathname];
  if (!file) return message("Page not found", "There's nothing at this address.", 404);
  const etag = `"${file.etag}"`;
  const headers = {
    "content-type": file.type,
    etag,
    "cache-control": url.searchParams.get("v") === file.etag ? "public, max-age=31536000, immutable" : "no-cache",
    "x-content-type-options": "nosniff",
    "x-frame-options": "DENY",
    "referrer-policy": "strict-origin-when-cross-origin",
  };
  // Cloudflare weakens the tag when it compresses.
  if (req.headers.get("if-none-match")?.replace(/^W\//, "") === etag) return new Response(null, { status: 304, headers });
  return new Response(req.method === "HEAD" ? null : file.body, { headers });
}

async function signup(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const wantsJson = req.headers.get("accept")?.includes("application/json");
  const reply = (status: number, title: string, text: string) =>
    wantsJson ? Response.json({ ok: status === 200, message: text }, { status }) : message(title, text, status);
  const form = await req.formData();
  // Same words whether or not the address was on the list already.
  const done = () => reply(200, "Almost there", "Almost there. We'll email you a link to confirm.");
  if (form.get("website")) return done(); // a hidden field only bots fill in
  const email = cleanEmail(form.get("email"));
  if (!email) return reply(400, "Check the address", "Enter a valid email address.");
  if (!(await allow(env, "signup", ip(req), 10, HOUR))) return reply(429, "Too many tries", "Too many tries. Wait an hour and try again.");
  const pending = await subscribe(env, email);
  if (pending && env.RESEND_API_KEY) ctx.waitUntil(tracked(env, () => confirmByEmail(env, pending)));
  return done();
}

async function startLogin(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const email = cleanEmail((await req.formData()).get("email"));
  if (!email) return loginPage("Enter a valid email address.", 400);
  if (!env.RESEND_API_KEY) return loginPage("Email isn't set up yet, so no code can be sent.", 503);
  if (!(await allow(env, "login", ip(req), 5, 15 * MINUTE))) return loginPage("Too many tries. Wait 15 minutes and try again.", 429);
  const id = randomToken();
  if (isAdmin(env, email)) {
    if (!(await allow(env, "login-to", email, 20, HOUR))) return loginPage("Too many tries. Wait an hour and try again.", 429);
    const code = randomCode();
    await env.DB.prepare("INSERT INTO logins (id, email, code_hash, expires_at) VALUES (?, ?, ?, ?)")
      .bind(id, email, await hmac(env, `code:${id}:${code}`), Date.now() + 15 * MINUTE).run();
    ctx.waitUntil(tracked(env, () => sendCode(env, email, code)));
  }
  return codePage(id);
}

async function finishLogin(req: Request, env: Env): Promise<Response> {
  const form = await req.formData(), id = String(form.get("id") ?? ""), code = String(form.get("code") ?? "").replace(/\D/g, "");
  // Counts the attempt before checking it, so parallel guesses can't get past the limit.
  const login = await env.DB.prepare("UPDATE logins SET attempts = attempts + 1 WHERE id = ? AND attempts < 5 AND expires_at > ? RETURNING email, code_hash")
    .bind(id, Date.now()).first<{ email: string; code_hash: string }>();
  if (!login || !isAdmin(env, login.email) || !safeEqual(login.code_hash, await hmac(env, `code:${id}:${code}`))) {
    return codePage(id, "That code isn't right, or it has expired.", 400);
  }
  const used = await env.DB.prepare("DELETE FROM logins WHERE id = ?").bind(id).run();
  if (!used.meta.changes) return codePage(id, "That code was already used.", 400);
  const token = randomToken();
  await env.DB.prepare("INSERT INTO sessions (token_hash, email, expires_at) VALUES (?, ?, ?)")
    .bind(await hmac(env, "session:" + token), login.email, Date.now() + SESSION).run();
  return redirect("/admin", { "set-cookie": `${COOKIE}=${token}; Path=/; Max-Age=${SESSION / 1000}; HttpOnly; Secure; SameSite=Lax` });
}

async function sessionHash(req: Request, env: Env): Promise<string | null> {
  const m = new RegExp(`(?:^|; )${COOKIE}=([0-9a-f]+)`).exec(req.headers.get("cookie") ?? "");
  return m && hmac(env, "session:" + m[1]);
}

async function signedIn(req: Request, env: Env): Promise<boolean> {
  const hash = await sessionHash(req, env);
  if (!hash) return false;
  const s = await env.DB.prepare("SELECT email FROM sessions WHERE token_hash = ? AND expires_at > ?").bind(hash, Date.now()).first<{ email: string }>();
  return !!s && isAdmin(env, s.email);
}

async function showList(env: Env): Promise<Response> {
  const [rows, counts] = await Promise.all([
    env.DB.prepare("SELECT * FROM subscribers ORDER BY created_at DESC LIMIT 500").all<Subscriber>(),
    env.DB.prepare("SELECT status, COUNT(*) AS n FROM subscribers GROUP BY status").all<{ status: string; n: number }>(),
  ]);
  const error = await getSetting(env, "resend_error");
  const note = !env.RESEND_API_KEY ? "Resend isn't connected, so no emails are going out. Signups are being kept."
    : error ? `The last request to Resend failed. It's retried every 15 minutes. ${error}` : null;
  return listPage(rows.results, Object.fromEntries(counts.results.map((c) => [c.status, c.n])), note);
}

async function csv(env: Env): Promise<Response> {
  const { results } = await env.DB.prepare("SELECT * FROM subscribers ORDER BY created_at").all<Subscriber>();
  const iso = (t: number | null) => (t ? new Date(t).toISOString() : "");
  // A leading ' stops spreadsheets from running an address as a formula.
  const cell = (s: string) => `"${(/^[=+\-@]/.test(s) ? "'" + s : s).replace(/"/g, '""')}"`;
  const lines = results.map((s) => [cell(s.email), s.status, iso(s.created_at), iso(s.confirmed_at)].join(","));
  return new Response(["email,status,signed_up,confirmed", ...lines].join("\r\n") + "\r\n", {
    headers: { "content-type": "text/csv; charset=utf-8", "content-disposition": 'attachment; filename="tinybot-subscribers.csv"', "cache-control": "no-store" },
  });
}

async function route(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(req.url), path = url.pathname;
  if (req.method === "POST") {
    // Browsers send Origin with every POST; refuse forms on other sites.
    const origin = req.headers.get("origin");
    if (origin !== new URL(env.PUBLIC_URL).origin && origin !== url.origin) return message("Request refused", "That form came from another site.", 403);
    if (path === "/api/subscribe") return signup(req, env, ctx);
    if (path === "/confirm") {
      const form = await req.formData();
      const s = await findByLink(env, String(form.get("id") ?? ""), String(form.get("t") ?? ""));
      if (!s) return message("This link doesn't work", "Sign up again on the home page to get a new one.", 400);
      await confirm(env, s.id);
      if (env.RESEND_API_KEY) ctx.waitUntil(tracked(env, () => syncContact(env, s.id)));
      return message("You're on the list", "We'll email you when there's tinybot news.");
    }
    if (path === "/admin/login") return startLogin(req, env, ctx);
    if (path === "/admin/code") return finishLogin(req, env);
    if (path === "/admin/logout") {
      const hash = await sessionHash(req, env);
      if (hash) await env.DB.prepare("DELETE FROM sessions WHERE token_hash = ?").bind(hash).run();
      return redirect("/admin", { "set-cookie": `${COOKIE}=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax` });
    }
    return message("Page not found", "There's nothing at this address.", 404);
  }
  if (req.method !== "GET" && req.method !== "HEAD") return new Response("Method not allowed", { status: 405, headers: { allow: "GET, HEAD, POST" } });
  if (path === "/confirm") {
    // Only shows a button: mail scanners open links, and that mustn't confirm anyone.
    const id = url.searchParams.get("id") ?? "", t = url.searchParams.get("t") ?? "";
    const s = await findByLink(env, id, t);
    return s ? confirmPage(s.email, id, t) : message("This link doesn't work", "Sign up again on the home page to get a new one.", 400);
  }
  if (path === "/admin") return (await signedIn(req, env)) ? showList(env) : loginPage();
  if (path === "/admin/subscribers.csv") return (await signedIn(req, env)) ? csv(env) : redirect("/admin");
  return asset(req, url);
}

export default {
  async fetch(req, env, ctx) {
    try {
      return await route(req, env, ctx);
    } catch (e) {
      console.error(e);
      return req.headers.get("accept")?.includes("application/json")
        ? Response.json({ ok: false, message: "Something went wrong. Try again in a minute." }, { status: 500 })
        : message("Something went wrong", "Try again in a minute.", 500);
    }
  },
  async scheduled(_event, env) {
    await maintain(env);
  },
} satisfies ExportedHandler<Env>;
