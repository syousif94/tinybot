import { Env, esc, getSetting, setSetting } from "./util";

export class ResendError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

async function call<T>(env: Env, method: string, path: string, body?: unknown): Promise<T> {
  const res = await fetch(env.RESEND_API_BASE + path, {
    method,
    headers: { authorization: `Bearer ${env.RESEND_API_KEY}`, "content-type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  const text = await res.text();
  if (!res.ok) throw new ResendError(res.status, `Resend ${res.status} on ${method} ${path.split("?")[0]}: ${text.slice(0, 300)}`);
  return JSON.parse(text) as T;
}

/** Errors about one contact (exists already, rejected address), as opposed to the key, limits or an outage. */
const aboutContact = (e: unknown) => e instanceof ResendError && [400, 404, 409, 422].includes(e.status);

function layout(title: string, body: string, footer: string): string {
  return `<!doctype html><html><body style="margin:0;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;background:#f5f5f7;padding:32px 16px;color:#1d1d1f">
<div style="max-width:440px;margin:0 auto;background:#fff;border-radius:22px;padding:32px">
<div style="font-size:16px;font-weight:600;letter-spacing:-0.02em;margin:0 0 20px">tinybot</div>
<h1 style="font-size:24px;letter-spacing:-0.02em;margin:0 0 12px">${title}</h1>
${body}
<p style="font-size:13px;color:#6e6e73;line-height:1.5;margin:24px 0 0">${footer}</p>
</div></body></html>`;
}

async function send(env: Env, to: string, subject: string, html: string, text: string) {
  await call(env, "POST", "/emails", { from: env.EMAIL_FROM, to: [to], subject, html, text });
}

export async function sendConfirmation(env: Env, to: string, link: string, items: string) {
  const what = items ? `Confirm your email and your tinybot pre-order is in: ${items}. There's nothing to pay now. We'll email you when it's ready, with news along the way.` : "Confirm your email and you'll get news about tinybot.";
  const ignore = "If this wasn't you, ignore this email and you won't hear from us again.";
  await send(env, to, items ? "Confirm your tinybot pre-order" : "Confirm your email for tinybot updates", layout(items ? "Confirm your pre-order" : "Confirm your email",
    `<p style="font-size:16px;line-height:1.5;margin:0 0 24px">${esc(what)}</p>
<a href="${esc(link)}" style="display:inline-block;background:#1d1d1f;color:#fff;text-decoration:none;padding:12px 22px;border-radius:980px;font-size:16px;font-weight:500">Confirm</a>`, ignore),
    `${what}\n\n${link}\n\n${ignore}`);
}

export async function sendCode(env: Env, to: string, code: string) {
  const ignore = "It works once and expires in 15 minutes. If you didn't ask to sign in, ignore this email.";
  await send(env, to, `Your tinybot sign-in code: ${code}`, layout("Your sign-in code",
    `<p style="font-size:34px;letter-spacing:6px;font-weight:600;margin:0;font-family:ui-monospace,Menlo,monospace">${code}</p>`, ignore),
    `Your tinybot sign-in code: ${code}\n\n${ignore}`);
}

interface List<T> { has_more: boolean; data: T[] }

async function segmentId(env: Env): Promise<string> {
  const saved = await getSetting(env, "segment_id");
  if (saved) return saved;
  const list = await call<List<{ id: string; name: string }>>(env, "GET", "/segments?limit=100");
  const id = list.data.find((s) => s.name === env.RESEND_SEGMENT)?.id
    ?? (await call<{ id: string }>(env, "POST", "/segments", { name: env.RESEND_SEGMENT })).id;
  await setSetting(env, "segment_id", id);
  return id;
}

/** Makes sure a Resend contact exists, is subscribed, and is in the segment, whatever its state was. */
export async function putContact(env: Env, email: string) {
  const segment = await segmentId(env), path = `/contacts/${encodeURIComponent(email)}`;
  try {
    await call(env, "POST", "/contacts", { email, unsubscribed: false, segments: [{ id: segment }] });
  } catch (e) {
    if (!aboutContact(e)) throw e;
  }
  // Creating doesn't say what it does to a contact that exists, so set both explicitly.
  await call(env, "PATCH", path, { unsubscribed: false });
  try {
    await call(env, "POST", `${path}/segments/${segment}`);
  } catch (e) {
    // A segment deleted in Resend is looked up again next time.
    if (e instanceof ResendError && e.status === 404) await setSetting(env, "segment_id", null);
    if (!(e instanceof ResendError && e.status === 409)) throw e;
  }
}

/** Addresses in the segment that have unsubscribed. */
export async function unsubscribedContacts(env: Env): Promise<string[]> {
  const segment = await segmentId(env), out: string[] = [];
  let after = "";
  for (let page = 0; page < 10; page++) {
    const r = await call<List<{ id: string; email: string; unsubscribed: boolean }>>(env, "GET", `/contacts?segment_id=${segment}&limit=100${after}`);
    for (const c of r.data) if (c.unsubscribed) out.push(c.email.toLowerCase());
    if (!r.has_more || !r.data.length) break;
    after = `&after=${r.data[r.data.length - 1].id}`;
  }
  return out;
}
