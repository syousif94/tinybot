import { itemNames, orderNotes } from "./items";
import { settleAll } from "./orders";
import { putContact, sendConfirmation, unsubscribedContacts } from "./resend";
import { DAY, Env, hmac, MINUTE, randomToken, safeEqual, setSetting } from "./util";

export interface Subscriber {
  id: string;
  email: string;
  status: "pending" | "confirmed" | "unsubscribed";
  created_at: number;
  confirmed_at: number | null;
  sent_at: number | null;
  sends: number;
  synced_at: number | null;
  /** Ordered items as item:colour ids, comma-separated. */
  items: string | null;
}

export const SELECT = "SELECT s.*, (SELECT group_concat(item || coalesce(':' || color, '')) FROM preorders WHERE subscriber_id = s.id) AS items FROM subscribers s";

const byId = (env: Env, id: string) => env.DB.prepare(`${SELECT} WHERE s.id = ?`).bind(id).first<Subscriber>();

/** Adds an address and its order, or restarts one that unsubscribed. Returns it if it's waiting for a confirmation. */
export async function subscribe(env: Env, email: string, item: string | null, color: string | null): Promise<Subscriber | null> {
  await env.DB.prepare(
    `INSERT INTO subscribers (id, email, created_at) VALUES (?, ?, ?)
     ON CONFLICT (email) DO UPDATE SET status = 'pending', synced_at = NULL WHERE status = 'unsubscribed'`,
  ).bind(randomToken(), email, Date.now()).run();
  if (item) {
    await env.DB.prepare(`INSERT INTO preorders (subscriber_id, item, color, created_at) SELECT id, ?, ?, ? FROM subscribers WHERE email = ?
       ON CONFLICT (subscriber_id, item) DO UPDATE SET color = excluded.color WHERE excluded.color IS NOT NULL`).bind(item, color, Date.now(), email).run();
  }
  return env.DB.prepare(`${SELECT} WHERE s.email = ? AND s.status = 'pending'`).bind(email).first<Subscriber>();
}

/** Emails the confirmation link, at most every 10 minutes and 3 times a day per address. */
export async function confirmByEmail(env: Env, s: Subscriber) {
  if (!env.RESEND_API_KEY) return; // the cron job sends it once there's a key
  const now = Date.now();
  // Claim it first, so two requests at once send one email.
  const claim = await env.DB.prepare(
    `UPDATE subscribers SET sent_at = ?1, sends = CASE WHEN sent_at < ?2 THEN 1 ELSE sends + 1 END
     WHERE id = ?3 AND status = 'pending' AND (sent_at IS NULL OR sent_at < ?2 OR (sent_at < ?4 AND sends < 3))`,
  ).bind(now, now - DAY, s.id, now - 10 * MINUTE).run();
  if (!claim.meta.changes) return;
  try {
    await sendConfirmation(env, s.email, `${env.PUBLIC_URL}/confirm?id=${s.id}&t=${await hmac(env, "confirm:" + s.id)}`, itemNames(s.items), orderNotes(s.items));
  } catch (e) {
    // An address Resend rejects stays claimed. Anything else (key, limit, outage) is tried again.
    if ((e as { status?: number }).status !== 422) {
      await env.DB.prepare("UPDATE subscribers SET sent_at = ?, sends = ? WHERE id = ?").bind(s.sent_at, s.sends, s.id).run();
    }
    throw e;
  }
}

export async function findByLink(env: Env, id: string, token: string): Promise<Subscriber | null> {
  return safeEqual(token, await hmac(env, "confirm:" + id)) ? byId(env, id) : null;
}

export async function confirm(env: Env, id: string) {
  await env.DB.prepare("UPDATE subscribers SET status = 'confirmed', confirmed_at = ? WHERE id = ? AND status = 'pending'").bind(Date.now(), id).run();
}

export async function syncContact(env: Env, id: string) {
  const s = await byId(env, id);
  if (!env.RESEND_API_KEY || s?.status !== "confirmed" || s.synced_at) return;
  await putContact(env, s.email);
  await env.DB.prepare("UPDATE subscribers SET synced_at = ? WHERE id = ?").bind(Date.now(), id).run();
}

/** Runs a job against Resend or Stripe and keeps its error, if any, for the admin page. */
export async function tracked(env: Env, job: () => Promise<unknown>, key = "resend_error") {
  try {
    await job();
    await setSetting(env, key, null);
  } catch (e) {
    console.error(e);
    await setSetting(env, key, e instanceof Error ? e.message : String(e));
  }
}

/** Every 15 minutes: catch up on payments and on anything that hasn't reached Resend, then read back unsubscribes. */
export async function maintain(env: Env) {
  const now = Date.now();
  await env.DB.batch([
    env.DB.prepare("DELETE FROM hits WHERE at < ?").bind(now - DAY),
    env.DB.prepare("DELETE FROM logins WHERE expires_at < ?").bind(now),
    env.DB.prepare("DELETE FROM sessions WHERE expires_at < ?").bind(now),
  ]);
  if (env.STRIPE_SECRET_KEY) await tracked(env, () => settleAll(env), "stripe_error");
  if (!env.RESEND_API_KEY) return;
  // Small batches: a Worker on the free plan gets 50 outgoing requests per run.
  await tracked(env, async () => {
    let failed: unknown;
    const each = async <T>(rows: T[], job: (row: T) => Promise<unknown>) => {
      for (const row of rows) await job(row).catch((e) => (failed = e)); // one bad address doesn't hold up the rest
    };
    const due = await env.DB.prepare(`${SELECT} WHERE s.status = 'pending' AND s.sent_at IS NULL ORDER BY s.created_at LIMIT 10`).all<Subscriber>();
    await each(due.results, (s) => confirmByEmail(env, s));
    const unsynced = await env.DB.prepare("SELECT id FROM subscribers WHERE status = 'confirmed' AND synced_at IS NULL ORDER BY confirmed_at LIMIT 8").all<{ id: string }>();
    await each(unsynced.results, (s) => syncContact(env, s.id));
    const gone = await unsubscribedContacts(env);
    for (let i = 0; i < gone.length; i += 50) {
      await env.DB.batch(gone.slice(i, i + 50).map((email) =>
        env.DB.prepare("UPDATE subscribers SET status = 'unsubscribed' WHERE email = ? AND status = 'confirmed' AND synced_at IS NOT NULL").bind(email)));
    }
    if (failed) throw failed;
  });
}
