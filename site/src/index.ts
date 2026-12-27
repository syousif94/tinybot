import files from "virtual:assets";
import { COLORS, ITEMS, itemNames, orderNotes } from "./items";
import { confirm, confirmByEmail, findByLink, maintain, SELECT, subscribe, Subscriber, syncContact, tracked } from "./list";
import { checkout, lineNames, Order, readLines, reserve, settleById } from "./orders";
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
  return new Response(req.method === "HEAD" ? null : file.base64 ? Uint8Array.from(atob(file.body), (c) => c.charCodeAt(0)) : file.body, { headers });
}

async function preorder(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const wantsJson = req.headers.get("accept")?.includes("application/json");
  const reply = (status: number, title: string, text: string) =>
    wantsJson ? Response.json({ ok: status === 200, message: text }, { status }) : message(title, text, status);
  const form = await req.formData();
  // Same words whether or not the address is known already.
  const done = () => reply(200, "Order saved", "Order saved. If your email is new to us, we'll send you a link to confirm it.");
  if (form.get("website")) return done(); // a hidden field only bots fill in
  const email = cleanEmail(form.get("email"));
  if (!email) return reply(400, "Check the address", "Enter a valid email address.");
  const item = String(form.get("item") || "") || null;
  if (item && !Object.hasOwn(ITEMS, item)) return reply(400, "Choose an item", "That item isn't available. Choose another.");
  const color = String(form.get("color") || "") || null;
  if (color && !Object.hasOwn(COLORS, color)) return reply(400, "Choose a color", "That color isn't available. Choose another.");
  if (!(await allow(env, "signup", ip(req), 10, HOUR))) return reply(429, "Too many tries", "Too many tries. Wait an hour and try again.");
  const pending = await subscribe(env, email, item, color);
  if (pending && env.RESEND_API_KEY) ctx.waitUntil(tracked(env, () => confirmByEmail(env, pending)));
  return done();
}

async function cart(req: Request, env: Env): Promise<Response> {
  const reply = (status: number, body: object) => Response.json(body, { status, headers: { "cache-control": "no-store" } });
  const form = await req.formData(), lines = readLines(form.get("lines"));
  if (typeof lines === "string") return reply(400, { ok: false, message: lines });
  const email = cleanEmail(form.get("email"));
  if (!env.STRIPE_SECRET_KEY && !email) return reply(400, { ok: false, message: "Enter a valid email address." });
  if (!(await allow(env, "cart", ip(req), 20, HOUR))) return reply(429, { ok: false, message: "Too many tries. Wait an hour and try again." });
  if (env.STRIPE_SECRET_KEY) return reply(200, { ok: true, url: await checkout(env, lines) });
  await reserve(env, lines, email!);
  return reply(200, { ok: true });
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
  const [rows, counts, items, orders] = await Promise.all([
    env.DB.prepare(`${SELECT} ORDER BY s.created_at DESC LIMIT 500`).all<Subscriber>(),
    env.DB.prepare("SELECT status, COUNT(*) AS n FROM subscribers GROUP BY status").all<{ status: string; n: number }>(),
    env.DB.prepare("SELECT item, COUNT(*) AS n FROM preorders p JOIN subscribers s ON s.id = p.subscriber_id WHERE s.status = 'confirmed' GROUP BY item").all<{ item: string; n: number }>(),
    env.DB.prepare("SELECT * FROM orders WHERE status != 'checkout' ORDER BY created_at DESC LIMIT 500").all<Order>(),
  ]);
  const error = await getSetting(env, "resend_error");
  const stripeError = await getSetting(env, "stripe_error");
  const pay = !env.STRIPE_SECRET_KEY ? "Stripe isn't connected, so the cart saves orders without taking payment."
    : stripeError ? `The last check with Stripe failed. It's retried every 15 minutes. ${stripeError}` : null;
  const note = !env.RESEND_API_KEY ? "Resend isn't connected, so no emails are going out. Signups are being kept."
    : error ? `The last request to Resend failed. It's retried every 15 minutes. ${error}` : null;
  return listPage(rows.results, Object.fromEntries(counts.results.map((c) => [c.status, c.n])), Object.fromEntries(items.results.map((c) => [c.item, c.n])), orders.results, [pay, note].filter((x) => x !== null));
}

async function csv(env: Env): Promise<Response> {
  const { results } = await env.DB.prepare(`${SELECT} ORDER BY s.created_at`).all<Subscriber>();
  const iso = (t: number | null) => (t ? new Date(t).toISOString() : "");
  // A leading ' stops spreadsheets from running an address as a formula.
  const cell = (s: string) => `"${(/^[=+\-@]/.test(s) ? "'" + s : s).replace(/"/g, '""')}"`;
  const lines = results.map((s) => [cell(s.email), cell(itemNames(s.items)), s.status, iso(s.created_at), iso(s.confirmed_at)].join(","));
  return new Response(["email,ordered,status,signed_up,confirmed", ...lines].join("\r\n") + "\r\n", {
    headers: { "content-type": "text/csv; charset=utf-8", "content-disposition": 'attachment; filename="tinybot-orders.csv"', "cache-control": "no-store" },
  });
}

async function ordersCsv(env: Env): Promise<Response> {
  const { results } = await env.DB.prepare("SELECT * FROM orders WHERE status != 'checkout' ORDER BY created_at").all<Order>();
  const cell = (s: string | null) => `"${(/^[=+\-@]/.test(s ?? "") ? "'" + s : s ?? "").replace(/"/g, '""')}"`;
  const lines = results.map((o) => [new Date(o.created_at).toISOString(), o.status, (o.total / 100).toFixed(2), cell(lineNames(o.lines).join("; ")), cell(o.email), cell(o.name), cell(o.address)].join(","));
  return new Response(["date,status,total,items,email,name,address", ...lines].join("\r\n") + "\r\n", {
    headers: { "content-type": "text/csv; charset=utf-8", "content-disposition": 'attachment; filename="tinybot-cart-orders.csv"', "cache-control": "no-store" },
  });
}

// Sends the browser to the newest Mac release's .dmg. GitHub's own "latest" link can't do it: the file name has the
// version in it, and the latest release may be firmware. So this reads the release feed for the newest mac-v tag.
const REPO = "/syousif94/tinybot";
async function macDownload(env: Env): Promise<Response> {
  const to = (location: string) => new Response(null, { status: 302, headers: { location, "cache-control": "no-store" } });
  try {
    const feed = await fetch((env.GITHUB_BASE || "https://github.com") + REPO + "/releases.atom", { cf: { cacheTtl: 300, cacheEverything: true } });
    const m = feed.ok ? /\/(mac-v(\d[\d.]*)-\d+)</.exec(await feed.text()) : null;
    if (m) return to(`https://github.com${REPO}/releases/download/${m[1]}/TinyBot-${m[2]}.dmg`);
  } catch (e) {
    console.error(e);
  }
  return to(`https://github.com${REPO}/releases`);
}

async function route(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
  const url = new URL(req.url), path = url.pathname;
  if (req.method === "POST") {
    // Browsers send Origin with every POST; refuse forms on other sites.
    const origin = req.headers.get("origin");
    if (origin !== new URL(env.PUBLIC_URL).origin && origin !== url.origin) return message("Request refused", "That form came from another site.", 403);
    if (path === "/api/preorder") return preorder(req, env, ctx);
    if (path === "/api/cart") return cart(req, env);
    if (path === "/confirm") {
      const form = await req.formData();
      const s = await findByLink(env, String(form.get("id") ?? ""), String(form.get("t") ?? ""));
      if (!s) return message("This link doesn't work", "Sign up again on the home page to get a new one.", 400);
      await confirm(env, s.id);
      if (env.RESEND_API_KEY) ctx.waitUntil(tracked(env, () => syncContact(env, s.id)));
      return message(s.items ? "Your order is in" : "You're on the list", s.items ? `${itemNames(s.items)}. We'll email you about payment and delivery. ${orderNotes(s.items)}` : "We'll email you when there's TinyBot news.");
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
    return s ? confirmPage(s.email, itemNames(s.items), id, t) : message("This link doesn't work", "Sign up again on the home page to get a new one.", 400);
  }
  // Tells the cart whether it takes payment or only an email address.
  if (path === "/api/cart") return Response.json({ stripe: !!env.STRIPE_SECRET_KEY }, { headers: { "cache-control": "no-store" } });
  if (path === "/ordered") {
    // If Stripe can't be reached now, the cron job marks the order as paid.
    if (env.STRIPE_SECRET_KEY) await settleById(env, url.searchParams.get("session") ?? "").catch((e) => console.error(e));
    return redirect("/?cart=ordered");
  }
  if (path === "/download/mac") return macDownload(env);
  if (path === "/admin/orders.csv") return (await signedIn(req, env)) ? ordersCsv(env) : redirect("/admin");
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
