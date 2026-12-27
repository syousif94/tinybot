// End-to-end test: the built Worker in `wrangler dev` with a local D1, against a fake Resend and Stripe. Run: npm test
import assert from "node:assert/strict";
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";

const PORT = 8931, MOCK = 8932, BASE = `http://localhost:${PORT}`;
const tmp = mkdtempSync(join(tmpdir(), "tinybot-"));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const until = async (what, fn) => {
  for (let i = 0; i < 50; i++) { const v = await fn(); if (v) return v; await sleep(100); }
  throw new Error("Timed out waiting for " + what);
};

// The fake Resend
const mails = [], contacts = new Map(), segments = [];
let down = false, feedDown = false;
const sessions = [];
const mock = createServer(async (req, res) => {
  let raw = ""; for await (const c of req) raw += c;
  const url = new URL(req.url, "http://x"), path = decodeURIComponent(url.pathname);
  const send = (status, o) => { res.writeHead(status, { "content-type": "application/json" }); res.end(JSON.stringify(o)); };
  if (path.startsWith("/v1/checkout/sessions")) {
    if (req.headers.authorization !== "Bearer sk_test") return send(401, {});
    if (req.method === "POST") {
      const p = Object.fromEntries(new URLSearchParams(raw)), id = "cs_test_" + (sessions.length + 1);
      sessions.push({ id, p, url: "https://checkout.stripe.example/" + id, client_reference_id: p.client_reference_id, status: "open", payment_status: "unpaid" });
      return send(200, sessions.at(-1));
    }
    const one = path.split("/")[4];
    return one ? send(200, sessions.find((s) => s.id === one)) : send(200, { data: sessions.filter((s) => s.status === "complete"), has_more: false });
  }
  if (path === "/syousif94/tinybot/releases.atom") {
    res.writeHead(feedDown ? 500 : 200, { "content-type": "application/atom+xml" });
    return res.end("<feed><entry><id>tag:github.com,2008:Repository/1/firmware-v0.3.0</id></entry><entry><id>tag:github.com,2008:Repository/1/mac-v1.2-202701010101</id></entry><entry><id>tag:github.com,2008:Repository/1/mac-v1.1-202612010101</id></entry></feed>");
  }
  const body = raw ? JSON.parse(raw) : {};
  if (down) return send(500, { message: "down" });
  if (req.headers.authorization !== "Bearer re_test") return send(401, { message: "bad key" });
  if (path === "/emails") { mails.push(body); return send(200, { id: "m" }); }
  if (path === "/segments" && req.method === "GET") return send(200, { data: segments, has_more: false });
  if (path === "/segments") { segments.push({ id: "seg1", name: body.name }); return send(200, segments.at(-1)); }
  if (path === "/contacts" && req.method === "GET") return send(200, { data: [...contacts.values()].filter((c) => c.segments.includes(url.searchParams.get("segment_id"))), has_more: false });
  if (path === "/contacts") {
    if (contacts.has(body.email)) return send(409, { message: "exists" });
    contacts.set(body.email, { id: body.email, email: body.email, unsubscribed: false, segments: [] });
    return send(200, { id: "c" });
  }
  const m = /^\/contacts\/([^/]+)(?:\/segments\/(.+))?$/.exec(path), c = m && contacts.get(m[1]);
  if (!c) return send(404, { message: "missing" });
  if (m[2]) { if (!c.segments.includes(m[2])) c.segments.push(m[2]); } else Object.assign(c, body);
  send(200, { id: "c" });
}).listen(MOCK);

const wrangler = (...args) => execFileSync("npx", ["wrangler", ...args, "--persist-to", tmp], { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] });
const sql = (q) => JSON.parse(wrangler("d1", "execute", "tinybot", "--local", "--json", "--command", q))[0].results;
let dev, log = "";
async function start(key) {
  writeFileSync(".dev.vars", [`PUBLIC_URL=${BASE}`, "EMAIL_FROM=TinyBot <hello@example.com>", `RESEND_API_BASE=http://127.0.0.1:${MOCK}`, "RESEND_SEGMENT=TinyBot",
    "ADMIN_EMAILS=boss@example.com", "SECRETS_KEY=test-only", `GITHUB_BASE=http://127.0.0.1:${MOCK}`, ...(key ? ["RESEND_API_KEY=re_test", "STRIPE_SECRET_KEY=sk_test", `STRIPE_API_BASE=http://127.0.0.1:${MOCK}`] : [])].join("\n") + "\n");
  dev = spawn("npx", ["wrangler", "dev", "--local", "--port", PORT, "--test-scheduled", "--persist-to", tmp], { detached: true, stdio: ["ignore", "pipe", "pipe"] });
  dev.stdout.on("data", (d) => (log += d)); dev.stderr.on("data", (d) => (log += d));
  for (let i = 0; i < 150; i++) { if (await fetch(BASE).then((r) => r.ok, () => false)) return; await sleep(200); }
  throw new Error("wrangler dev didn't start");
}
async function stop() {
  const gone = new Promise((r) => dev.once("exit", r));
  process.kill(-dev.pid, "SIGTERM"); await gone; await sleep(500);
}

const post = (path, fields, headers = {}) => fetch(BASE + path, { method: "POST", redirect: "manual", body: new URLSearchParams(fields), headers: { origin: BASE, ...headers } });
const join_ = (email, extra = {}) => post("/api/preorder", { item: "bot", color: "stock", email, ...extra }, { accept: "application/json" });
const cron = () => fetch(BASE + "/__scheduled?cron=*/15+*+*+*+*");
const mailTo = (to, n = 1) => until(`email ${n} to ${to}`, () => mails.filter((m) => m.to[0] === to)[n - 1]);
const status = (email) => sql(`SELECT status FROM subscribers WHERE email = '${email}'`)[0]?.status;
const linkIn = (m) => new URL(/http\S+\/confirm\S+/.exec(m.text)[0]);

try {
  wrangler("d1", "migrations", "apply", "tinybot", "--local");

  // Before there's a Resend key: signups are kept, sign-in says why it can't work.
  await start(false);
  assert.equal((await join_("early@example.com")).status, 200);
  const buy = (lines, extra = {}) => post("/api/cart", { lines: JSON.stringify(lines), ...extra }, { accept: "application/json" });
  assert.deepEqual(await (await fetch(BASE + "/api/cart")).json(), { stripe: false });
  assert.equal((await buy([{ item: "arm", color: "red", qty: 2 }])).status, 400, "an email is needed without Stripe");
  assert.deepEqual(await (await buy([{ item: "arm", color: "red", qty: 2 }], { email: "Late@example.com" })).json(), { ok: true });
  assert.deepEqual(sql("SELECT status, total, email FROM orders"), [{ status: "unpaid", total: 22800, email: "late@example.com" }]);
  sql("DELETE FROM subscribers WHERE email = 'late@example.com'");
  const no = await post("/admin/login", { email: "boss@example.com" });
  assert.equal(no.status, 503); assert.match(await no.text(), /set up yet/);
  assert.equal(mails.length, 0);
  await stop();

  // Once there's a key, the cron job emails them.
  await start(true);
  await cron(); await mailTo("early@example.com");
  await cron(); assert.equal(mails.length, 1, "each confirmation is sent once");

  // The site
  const home = await fetch(BASE), html = await home.text();
  assert.match(html, /data-tb-order/);
  for (const id of ["bot", "base", "spine", "head", "arm", "parts", "part"]) assert.ok(html.includes(`data-tb-add="${id}"`), `${id} has a + button`);
  for (const [, p] of html.matchAll(/(?:src|href)="((?:js|css|assets)\/[^"]+)"/g)) {
    const r = await fetch(`${BASE}/${p}`); assert.equal(r.status, 200, p); assert.match(r.headers.get("cache-control"), /immutable/);
  }
  assert.equal((await fetch(BASE, { headers: { "if-none-match": home.headers.get("etag") } })).status, 304);
  assert.equal((await fetch(BASE + "/nope")).status, 404);

  // The Mac download goes to the newest mac-v release, not to newer firmware; without the feed, to the release list.
  assert.ok(html.includes('href="/download/mac"') && html.includes('href="https://github.com/syousif94/tinybot"'));
  const mac = () => fetch(BASE + "/download/mac", { redirect: "manual" }).then((r) => [r.status, r.headers.get("location")]);
  assert.deepEqual(await mac(), [302, "https://github.com/syousif94/tinybot/releases/download/mac-v1.2-202701010101/TinyBot-1.2.dmg"]);
  feedDown = true; assert.deepEqual(await mac(), [302, "https://github.com/syousif94/tinybot/releases"]); feedDown = false;

  // Every item the page offers is one the Worker knows.
  const icon = await fetch(BASE + "/assets/icon.png"); assert.equal((await icon.arrayBuffer()).byteLength, statSync("public/assets/icon.png").size);
  const ids = (file, re) => [...readFileSync(file, "utf8").matchAll(re)].map((m) => m[1]).sort().join();
  assert.equal(ids("public/js/app.js", /\{id:'(\w+)',thumb/g), ids("src/items.ts", /^  (\w+): "[^"]+",$/gm));
  const colors = (file, re) => [...re.exec(readFileSync(file, "utf8"))[1].matchAll(/(\w+): ?['"]([^'"]+)/g)].map((m) => m[1] + m[2]).sort().join();
  assert.equal(colors("public/js/app.js", /TB_COLOR_NAMES=\{([^}]+)/), colors("src/items.ts", /COLORS[^{]+\{([^}]+)/));

  const prices = [...readFileSync("public/js/app.js", "utf8").matchAll(/\{id:'(\w+)'.*?price:'\$(\d+)/g)].map((m) => `${m[1]}: ${m[2]}00`).sort().join();
  assert.equal(prices, [.../PRICES[^{]+\{ (.+) \}/.exec(readFileSync("src/items.ts", "utf8"))[1].split(", ")].sort().join());

  // The cart
  assert.deepEqual(await (await fetch(BASE + "/api/cart")).json(), { stripe: true });
  for (const bad of [[], [{ item: "yacht", color: "red", qty: 1 }], [{ item: "bot", color: "plaid", qty: 1 }], [{ item: "bot", color: "red", qty: 0 }], [{ item: "bot", color: "red", qty: 1.5 }], [{ item: "bot", color: "red", qty: -1 }], [{ item: "part", color: "red", qty: 1 }], [null]])
    assert.equal((await buy(bad)).status, 400, JSON.stringify(bad));
  assert.equal((await post("/api/cart", { lines: "{" })).status, 400);
  assert.equal((await post("/api/cart", { lines: "[]" }, { origin: "https://evil.example" })).status, 403);
  const go = await (await buy([{ item: "head", color: "pink", qty: 2, price: 1 }, { item: "part", color: "blue", qty: 3, note: "Left gripper" }])).json();
  assert.equal(go.url, "https://checkout.stripe.example/cs_test_1");
  const ses = sessions[0], li = (i, k) => ses.p[`line_items[${i}]${k}`];
  assert.equal(li(0, "[price_data][unit_amount]"), "49900"); assert.equal(li(0, "[quantity]"), "2"); assert.equal(li(0, "[price_data][product_data][name]"), "TinyHead (Pink)");
  assert.equal(li(1, "[price_data][product_data][description]"), "Left gripper"); assert.match(ses.p.success_url, /\/ordered\?session=\{CHECKOUT_SESSION_ID\}$/);
  const orderState = (s) => sql(`SELECT status FROM orders WHERE id = '${s.client_reference_id}'`)[0]?.status;
  const payFor = (s, mail) => Object.assign(s, { status: "complete", payment_status: "paid", amount_total: 100700, customer_details: { email: mail, name: "Pat" }, shipping_details: { name: "Pat Buyer", address: { line1: "1 Test St", line2: null, city: "Del Mar", state: "CA", postal_code: "92014", country: "US" } } });
  await fetch(BASE + "/ordered?session=cs_test_1", { redirect: "manual" }); assert.equal(orderState(ses), "checkout", "the link alone doesn't mark it paid");
  payFor(ses, "Pat@example.com");
  const thanks = await fetch(BASE + "/ordered?session=cs_test_1", { redirect: "manual" });
  assert.equal(thanks.headers.get("location"), "/?cart=ordered"); assert.equal(orderState(ses), "paid");
  await buy([{ item: "base", color: "stock", qty: 1 }]); payFor(sessions[1], "gone@example.com"); // paid, then closed the tab
  await buy([{ item: "base", color: "stock", qty: 1 }]); // never paid
  await cron(); await until("late payment", () => orderState(sessions[1]) === "paid"); assert.equal(orderState(sessions[2]), "checkout");
  await mailTo("pat@example.com"); await mailTo("gone@example.com"); // asked to join the mailing list
  sql("DELETE FROM subscribers WHERE email IN ('pat@example.com', 'gone@example.com')");

  // Signing up
  assert.equal((await join_("not an email")).status, 400);
  assert.equal((await join_("bot@example.com", { website: "x" })).status, 200);
  assert.equal(status("bot@example.com"), undefined, "bots aren't stored");
  assert.equal((await post("/api/preorder", { email: "x@example.com" }, { origin: "https://evil.example" })).status, 403);
  await join_(" Ann@Example.com "); const mail = await mailTo("ann@example.com");
  await join_("ann@example.com", { item: "arm", color: "red" }); await join_("ann@example.com", { item: "arm", color: "blue" }); await join_("ann@example.com", { item: "parts", color: "pink" }); await sleep(400);
  assert.equal((await join_("ann@example.com", { item: "yacht" })).status, 400);
  assert.equal((await join_("ann@example.com", { color: "plaid" })).status, 400);
  assert.match(mail.text, /Fully assembled \(Grey\)/); assert.match(mail.text, /1–4 weeks/); assert.doesNotMatch(mail.text, /parts kit is only/);
  assert.equal(mails.filter((m) => m.to[0] === "ann@example.com").length, 1, "signing up twice doesn't send twice");

  // Confirming: opening the link isn't enough, pressing the button is.
  const link = linkIn(mail), q = Object.fromEntries(link.searchParams);
  assert.match(await (await fetch(link)).text(), /ann@example\.com/);
  assert.equal(status("ann@example.com"), "pending");
  assert.equal((await post("/confirm", { ...q, t: q.t.replace(/./, (c) => (c === "0" ? "1" : "0")) })).status, 400);
  down = true; // Resend is out: the confirmation still counts and is synced later
  const confirmed = await post("/confirm", q); assert.equal(confirmed.status, 200); assert.match(await confirmed.text(), /parts kit is only the 3D printed parts/);
  assert.equal(status("ann@example.com"), "confirmed");
  await sleep(400); down = false;
  await cron(); await until("contact", () => contacts.get("ann@example.com")?.segments.includes("seg1"));
  assert.equal(segments[0].name, "TinyBot");

  // Signing in
  assert.match(await (await fetch(BASE + "/admin")).text(), /Email me a code/);
  assert.equal((await fetch(BASE + "/admin/subscribers.csv", { redirect: "manual" })).status, 303);
  const other = await post("/admin/login", { email: "ann@example.com" });
  assert.match(await other.text(), /Enter your code/); // looks the same, sends nothing
  const id = /name="id" value="(\w+)"/.exec(await (await post("/admin/login", { email: "boss@example.com" })).text())[1];
  const code = /code: (\d{6})/.exec((await mailTo("boss@example.com")).text)[1];
  assert.equal(mails.filter((m) => /sign-in/.test(m.subject)).length, 1);
  const wrong = code === "111111" ? "222222" : "111111";
  assert.equal((await post("/admin/code", { id, code: wrong })).status, 400);
  const ok = await post("/admin/code", { id, code });
  assert.equal(ok.status, 303);
  const cookie = ok.headers.get("set-cookie").split(";")[0];
  assert.equal((await post("/admin/code", { id, code })).status, 400, "codes work once");

  // A code stops working after 5 wrong guesses.
  const id2 = /name="id" value="(\w+)"/.exec(await (await post("/admin/login", { email: "boss@example.com" })).text())[1];
  const code2 = /code: (\d{6})/.exec((await mailTo("boss@example.com", 2)).text)[1];
  for (let i = 0; i < 5; i++) await post("/admin/code", { id: id2, code: code2 === "111111" ? "222222" : "111111" });
  assert.equal((await post("/admin/code", { id: id2, code: code2 })).status, 400);

  // The list
  const list = await (await fetch(BASE + "/admin", { headers: { cookie } })).text();
  assert.match(list, /3 email orders</); assert.match(list, /3 cart orders</); assert.match(list, /2 paid, \$2,014/); assert.match(list, /Pat Buyer<br>pat@example\.com<br>1 Test St, Del Mar, CA 92014, US/); assert.match(list, /3 × Replacement parts \(Blue\): Left gripper/); assert.match(list, /Fully assembled \(Grey\)/); assert.match(list, /TinyArm \(Blue\)/); assert.match(list, /3D printed parts kit \(Pink\)/); assert.match(list, /<dt>TinyArm<\/dt><dd>1</); assert.match(list, /ann@example\.com/); assert.match(list, /early@example\.com/); assert.doesNotMatch(list, /class="note"/);
  assert.match(await (await fetch(BASE + "/admin/orders.csv", { headers: { cookie } })).text(), /paid,1007\.00,"2 × TinyHead/);
  assert.equal((await fetch(BASE + "/admin/orders.csv", { redirect: "manual" })).status, 303);
  await join_("=cmd@example.com");
  assert.match(await (await fetch(BASE + "/admin/subscribers.csv", { headers: { cookie } })).text(), /"'=cmd@example\.com","Fully assembled \(Grey\)",pending/);

  // Unsubscribing through a Resend broadcast comes back, and signing up again undoes it.
  contacts.get("ann@example.com").unsubscribed = true;
  await cron(); assert.equal(status("ann@example.com"), "unsubscribed");
  sql("UPDATE subscribers SET sent_at = sent_at - 3600000 WHERE email = 'ann@example.com'");
  await join_("ann@example.com"); await post("/confirm", Object.fromEntries(linkIn(await mailTo("ann@example.com", 2)).searchParams));
  await until("resubscribe", () => contacts.get("ann@example.com").unsubscribed === false);

  // Signing out, and the rate limit
  await post("/admin/logout", {}, { cookie });
  assert.match(await (await fetch(BASE + "/admin", { headers: { cookie } })).text(), /Email me a code/);
  let last; for (let i = 0; i < 11; i++) last = await join_(`n${i}@example.com`);
  assert.equal(last.status, 429);
  console.log("All tests passed.");
} catch (e) {
  console.error(log.slice(-3000)); console.error(e); process.exitCode = 1;
} finally {
  if (dev?.exitCode === null) await stop().catch(() => {});
  mock.close(); rmSync(tmp, { recursive: true, force: true }); rmSync(".dev.vars", { force: true });
}
