import { COLORS, ITEMS, PRICES } from "./items";
import { Env, randomToken } from "./util";

export interface Line { item: string; color: string; qty: number; note: string }
export interface Order {
  id: string;
  status: "checkout" | "paid" | "unpaid";
  lines: string;
  total: number;
  email: string | null;
  name: string | null;
  address: string | null;
  created_at: number;
  paid_at: number | null;
}

interface Session {
  id: string;
  url: string | null;
  client_reference_id: string | null;
  payment_status: string;
  amount_total: number;
  customer_details: { email: string | null; name: string | null } | null;
  shipping_details?: { name: string | null; address: Record<string, string | null> | null } | null;
}

/** How long an unfinished checkout is kept. Slow payment methods can take days to clear. */
export const KEEP = 14 * 86_400_000;

/** The cart as sent by the page, or what's wrong with it. Prices never come from the page. */
export function readLines(raw: unknown): Line[] | string {
  let list: unknown;
  try { list = JSON.parse(String(raw ?? "")); } catch { return "That cart couldn't be read. Reload the page and try again."; }
  if (!Array.isArray(list) || !list.length) return "Your cart is empty.";
  if (list.length > 40) return "That's too many different things for one order.";
  const lines: Line[] = [];
  for (const x of list as Partial<Line>[]) {
    const item = String(x?.item), color = String(x?.color), qty = Number(x?.qty), note = String(x?.note ?? "").trim().slice(0, 200);
    if (!Object.hasOwn(ITEMS, item) || !Object.hasOwn(COLORS, color)) return "Something in your cart isn't available any more. Remove it and try again.";
    if (!Number.isInteger(qty) || qty < 1 || qty > 50) return "Choose between 1 and 50 of each.";
    if (item === "part" && !note) return "Say which replacement part you need.";
    lines.push({ item, color, qty, note: item === "part" ? note : "" });
  }
  return lines;
}

const totalOf = (lines: Line[]) => lines.reduce((n, l) => n + PRICES[l.item] * l.qty, 0);

/** "2 × TinyArm (Red)", one per line. */
export const lineNames = (json: string) =>
  (JSON.parse(json) as Line[]).map((l) => `${l.qty} × ${ITEMS[l.item] ?? l.item} (${COLORS[l.color] ?? l.color})${l.note ? `: ${l.note}` : ""}`);

async function stripe<T>(env: Env, method: string, path: string, body?: URLSearchParams, key?: string): Promise<T> {
  const res = await fetch((env.STRIPE_API_BASE || "https://api.stripe.com") + path, {
    method, body,
    headers: { authorization: `Bearer ${env.STRIPE_SECRET_KEY}`, "stripe-version": "2024-06-20", ...(key ? { "idempotency-key": key } : {}) },
  });
  const text = await res.text();
  if (!res.ok) throw new Error(`Stripe ${res.status} on ${method} ${path.split("?")[0]}: ${text.slice(0, 300)}`);
  return JSON.parse(text) as T;
}

async function insert(env: Env, id: string, status: Order["status"], lines: Line[], email: string | null) {
  await env.DB.prepare("INSERT INTO orders (id, status, lines, total, email, created_at) VALUES (?, ?, ?, ?, ?, ?)")
    .bind(id, status, JSON.stringify(lines), totalOf(lines), email, Date.now()).run();
}

/** Puts a buyer on the mailing list as not confirmed, unless they're known. The cron job emails them the link. */
const invite = (env: Env, email: string) =>
  env.DB.prepare("INSERT OR IGNORE INTO subscribers (id, email, created_at) VALUES (?, ?, ?)").bind(randomToken(), email, Date.now()).run();

/** Without Stripe: keeps the order, to be paid later. */
export async function reserve(env: Env, lines: Line[], email: string) {
  await insert(env, randomToken(), "unpaid", lines, email);
  await invite(env, email);
}

/** Starts a Stripe Checkout and returns its address. Stripe offers Apple Pay, cards and whatever else the account has on. */
export async function checkout(env: Env, lines: Line[]): Promise<string> {
  const id = randomToken(), p = new URLSearchParams({
    mode: "payment",
    client_reference_id: id,
    success_url: `${env.PUBLIC_URL}/ordered?session={CHECKOUT_SESSION_ID}`,
    cancel_url: `${env.PUBLIC_URL}/?cart=open`,
    "shipping_address_collection[allowed_countries][0]": "US",
    "phone_number_collection[enabled]": "true",
    "payment_intent_data[metadata][order]": id,
  });
  lines.forEach((l, i) => {
    const at = `line_items[${i}]`;
    p.set(`${at}[quantity]`, String(l.qty));
    p.set(`${at}[price_data][currency]`, "usd");
    p.set(`${at}[price_data][unit_amount]`, String(PRICES[l.item]));
    p.set(`${at}[price_data][product_data][name]`, `${ITEMS[l.item]} (${COLORS[l.color]})`);
    const about = l.item === "parts" ? "Only the 38 3D printed parts. Motors, electronics and hardware aren't included." : l.note;
    if (about) p.set(`${at}[price_data][product_data][description]`, about);
  });
  await insert(env, id, "checkout", lines, null);
  const s = await stripe<Session>(env, "POST", "/v1/checkout/sessions", p, id);
  if (!s.url) throw new Error("Stripe returned no checkout address");
  return s.url;
}

async function settle(env: Env, s: Session) {
  if (s.payment_status !== "paid" || !s.client_reference_id) return;
  const a = s.shipping_details?.address, email = s.customer_details?.email?.toLowerCase() ?? null;
  const address = a ? [a.line1, a.line2, a.city, [a.state, a.postal_code].filter(Boolean).join(" "), a.country].filter(Boolean).join(", ") : null;
  const r = await env.DB.prepare("UPDATE orders SET status = 'paid', email = ?, name = ?, address = ?, total = ?, paid_at = ? WHERE id = ? AND status = 'checkout'")
    .bind(email, s.shipping_details?.name ?? s.customer_details?.name ?? null, address, s.amount_total, Date.now(), s.client_reference_id).run();
  if (r.meta.changes && email) await invite(env, email);
}

/** Back from Stripe: asks Stripe whether it was paid, rather than trusting the link. */
export async function settleById(env: Env, session: string) {
  if (/^cs_\w+$/.test(session)) await settle(env, await stripe<Session>(env, "GET", `/v1/checkout/sessions/${session}`));
}

/** Catches orders whose buyer never came back to the site, and drops checkouts nobody finished. */
export async function settleAll(env: Env) {
  const since = Date.now() - KEEP;
  if (await env.DB.prepare("SELECT 1 FROM orders WHERE status = 'checkout' LIMIT 1").first()) {
    let after = "";
    for (let page = 0; page < 5; page++) {
      const r = await stripe<{ data: Session[]; has_more: boolean }>(env, "GET", `/v1/checkout/sessions?status=complete&limit=100&created[gte]=${Math.floor(since / 1000)}${after}`);
      for (const s of r.data) await settle(env, s);
      if (!r.has_more || !r.data.length) break;
      after = `&starting_after=${r.data.at(-1)!.id}`;
    }
  }
  await env.DB.prepare("DELETE FROM orders WHERE status = 'checkout' AND created_at < ?").bind(since).run();
}
