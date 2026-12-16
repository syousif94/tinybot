import { ITEMS, itemNames } from "./items";
import type { Subscriber } from "./list";
import { lineNames, type Order } from "./orders";
import { esc } from "./util";

const STYLE = `
:root{color-scheme:light dark;--bg:#F5F5F7;--card:#FFF;--ink:#1D1D1F;--sub:#6E6E73;--line:rgba(127,127,127,.25);--fill:#1D1D1F;--on:#FFF}
@media(prefers-color-scheme:dark){:root{--bg:#000;--card:#1C1C1E;--ink:#F5F5F7;--sub:#A1A1A6;--fill:#F5F5F7;--on:#1D1D1F}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--ink);font:16px/1.45 -apple-system,BlinkMacSystemFont,'SF Pro Text','Inter','Helvetica Neue',Arial,sans-serif;-webkit-font-smoothing:antialiased}
main{max-width:860px;margin:0 auto;padding:24px 16px 64px}
main.small{max-width:420px;padding-top:14vh}
.card{background:var(--card);border-radius:26px;padding:28px}
.brand{color:var(--ink);text-decoration:none;font-weight:600;letter-spacing:-.02em}
h1{font-size:32px;line-height:1.1;letter-spacing:-.03em;font-weight:600;margin:18px 0 10px}
p{margin:0 0 18px;color:var(--sub)}
label{display:block;font-size:14px;font-weight:500;margin:0 0 6px}
input{width:100%;min-height:48px;border-radius:14px;border:1px solid var(--line);background:transparent;color:inherit;font:inherit;padding:0 14px;margin:0 0 14px}
input.code{font:600 24px ui-monospace,Menlo,monospace;letter-spacing:.2em}
button,.btn{display:inline-flex;align-items:center;min-height:44px;padding:0 20px;border-radius:980px;border:1px solid transparent;background:var(--fill);color:var(--on);font:500 15px -apple-system,BlinkMacSystemFont,'Inter',sans-serif;text-decoration:none;cursor:pointer}
.line{background:transparent;color:var(--ink);border-color:var(--line)}
:focus-visible{outline:3px solid #0071E3;outline-offset:2px}
.bar{display:flex;flex-wrap:wrap;align-items:center;justify-content:space-between;gap:12px}
.acts{display:flex;flex-wrap:wrap;gap:8px}
.note{border:1px solid #F5A623;border-radius:16px;padding:12px 16px;margin:0 0 16px;color:var(--ink);overflow-wrap:anywhere}
.err{color:#D70015}@media(prefers-color-scheme:dark){.err{color:#FF6961}}
table{width:100%;border-collapse:collapse;font-size:15px}
th{text-align:left;font-size:13px;font-weight:500;color:var(--sub);padding:0 12px 10px 0}
td{border-top:1px solid var(--line);padding:12px 12px 12px 0;overflow-wrap:anywhere}
.items{display:grid;grid-template-columns:repeat(auto-fill,minmax(130px,1fr));gap:16px;margin:0 0 26px}
.items div{display:flex;flex-direction:column-reverse}.items dt{font-size:13px;color:var(--sub)}.items dd{margin:0;font-size:22px;font-weight:600}
td{vertical-align:top}
td:last-child,th:last-child{padding-right:0;text-align:right;white-space:nowrap}
@media(max-width:560px){thead{display:none}tr{display:flex;flex-wrap:wrap;justify-content:space-between;border-top:1px solid var(--line);padding:12px 0}td{border:0;padding:0;font-size:14px;color:var(--sub)}td:first-child{flex:0 0 100%;font-size:16px;color:var(--ink)}td:nth-child(2){flex:0 0 100%;color:var(--ink);margin-bottom:2px}}
`;

export function page(title: string, body: string, opts: { status?: number; small?: boolean; headers?: HeadersInit } = {}): Response {
  const h = new Headers(opts.headers);
  h.set("content-type", "text/html; charset=utf-8");
  h.set("cache-control", "no-store");
  h.set("referrer-policy", "same-origin");
  h.set("x-robots-tag", "noindex");
  h.set("content-security-policy", "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'");
  return new Response(`<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>${esc(title)} · TinyBot</title><style>${STYLE}</style></head><body><main class="${opts.small === false ? "" : "small"}">${body}</main></body></html>`, { status: opts.status ?? 200, headers: h });
}

const card = (inner: string) => `<div class="card"><a class="brand" href="/">TinyBot</a>${inner}</div>`;
const problem = (error?: string) => (error ? `<p class="err" role="alert">${esc(error)}</p>` : "");

export const message = (title: string, text: string, status = 200) =>
  page(title, card(`<h1>${esc(title)}</h1><p>${esc(text)}</p><a class="btn" href="/">Back to TinyBot</a>`), { status });

export const confirmPage = (email: string, items: string, id: string, token: string) =>
  page("Confirm", card(`<h1>${items ? "Confirm your order" : "Confirm your email"}</h1><p>${items ? `${esc(items)}, for ${esc(email)}. Nothing to pay now.` : `Get TinyBot updates at ${esc(email)}.`}</p>
<form method="post" action="/confirm"><input type="hidden" name="id" value="${esc(id)}"><input type="hidden" name="t" value="${esc(token)}"><button>Confirm</button></form>`));

export const loginPage = (error?: string, status = 200) =>
  page("Sign in", card(`<h1>Sign in</h1><p>We'll email you a code.</p>${problem(error)}
<form method="post" action="/admin/login"><label for="email">Email</label><input id="email" name="email" type="email" autocomplete="email" required autofocus><button>Email me a code</button></form>`), { status });

export const codePage = (id: string, error?: string, status = 200) =>
  page("Enter your code", card(`<h1>Enter your code</h1><p>If that address can sign in here, a 6-digit code is on its way.</p>${problem(error)}
<form method="post" action="/admin/code"><input type="hidden" name="id" value="${esc(id)}"><label for="code">Code</label><input class="code" id="code" name="code" inputmode="numeric" autocomplete="one-time-code" maxlength="7" required autofocus>
<div class="acts"><button>Sign in</button><a class="btn line" href="/admin">Start again</a></div></form>`), { status });

const LABEL = { pending: "Not confirmed", confirmed: "Confirmed", unsubscribed: "Unsubscribed" };
const day = (t: number) => `<time datetime="${new Date(t).toISOString()}">${new Date(t).toLocaleDateString("en-US", { month: "short", day: "numeric", year: "numeric", timeZone: "UTC" })}</time>`;

const money = (cents: number) => "$" + (cents / 100).toLocaleString("en-US", { minimumFractionDigits: cents % 100 ? 2 : 0 });

export function listPage(rows: Subscriber[], counts: Record<string, number>, items: Record<string, number>, orders: Order[], notes: string[]) {
  const n = Object.values(items).reduce((a, b) => a + b, 0), people = counts.confirmed ?? 0, total = Object.values(counts).reduce((a, b) => a + b, 0);
  const rest = [`${people} confirmed ${people === 1 ? "person" : "people"}`, counts.pending && `${counts.pending} not confirmed`, counts.unsubscribed && `${counts.unsubscribed} unsubscribed`].filter(Boolean).join(", ");
  return page("Orders", `<div class="bar" style="margin-bottom:16px"><a class="brand" href="/">TinyBot</a>
<form method="post" action="/admin/logout"><button class="line">Sign out</button></form></div>
${notes.map((note) => `<div class="note">${esc(note)}</div>`).join("")}
<div class="card" style="margin-bottom:16px"><div class="bar" style="margin-bottom:22px"><div><h1 style="margin:0 0 4px">${orders.length} cart order${orders.length === 1 ? "" : "s"}</h1><p style="margin:0">${orders.filter((o) => o.status === "paid").length} paid, ${money(orders.filter((o) => o.status === "paid").reduce((a, o) => a + o.total, 0))}</p></div>
<a class="btn line" href="/admin/orders.csv">Download CSV</a></div>
${orders.length ? `<table class="orders"><thead><tr><th scope="col">Buyer</th><th scope="col">Items</th><th scope="col">Total</th><th scope="col">Date</th></tr></thead><tbody>${orders
    .map((o) => `<tr><td>${[o.name, o.email, o.address].filter(Boolean).map(esc).join("<br>")}</td><td>${lineNames(o.lines).map(esc).join("<br>")}</td><td>${money(o.total)}<br>${o.status === "paid" ? "Paid" : "Not paid"}</td><td>${day(o.created_at)}</td></tr>`).join("")}</tbody></table>`
    : `<p style="margin:0">No cart orders yet.</p>`}</div>
<div class="card"><div class="bar" style="margin-bottom:22px"><div><h1 style="margin:0 0 4px">${n} email order${n === 1 ? "" : "s"}</h1><p style="margin:0">${rest}</p></div>
<div class="acts"><a class="btn line" href="/admin/subscribers.csv">Download CSV</a><a class="btn" href="https://resend.com/broadcasts" target="_blank" rel="noopener">Write an update</a></div></div>
${n ? `<dl class="items">${Object.entries(ITEMS).filter(([id]) => items[id]).map(([id, name]) => `<div><dt>${name}</dt><dd>${items[id]}</dd></div>`).join("")}</dl>` : ""}
${rows.length ? `<table><thead><tr><th scope="col">Email</th><th scope="col">Ordered</th><th scope="col">Status</th><th scope="col">Signed up</th></tr></thead><tbody>${rows
    .map((s) => `<tr><td>${esc(s.email)}</td><td>${esc(itemNames(s.items)) || "Updates only"}</td><td>${LABEL[s.status]}</td><td>${day(s.created_at)}</td></tr>`).join("")}</tbody></table>${total > rows.length ? `<p style="margin:16px 0 0">Showing the newest ${rows.length}. The CSV has all ${total}.</p>` : ""}`
    : `<p style="margin:0">No email orders yet.</p>`}</div>`, { small: false });
}
