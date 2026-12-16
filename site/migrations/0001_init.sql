-- status: pending (hasn't confirmed), confirmed, unsubscribed (through a Resend broadcast)
CREATE TABLE subscribers (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'pending',
  created_at INTEGER NOT NULL,
  confirmed_at INTEGER,
  sent_at INTEGER,                    -- last confirmation email; NULL means one is due
  sends INTEGER NOT NULL DEFAULT 0,   -- confirmation emails in the last day
  synced_at INTEGER                   -- when Resend's contact was last set; NULL means it's due
);
CREATE INDEX subscribers_created ON subscribers (created_at);

CREATE TABLE logins (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL,
  code_hash TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  expires_at INTEGER NOT NULL
);

CREATE TABLE sessions (
  token_hash TEXT PRIMARY KEY,
  email TEXT NOT NULL,
  expires_at INTEGER NOT NULL
);

-- Rate limiting. Keys are hashed, so no IP addresses are stored.
CREATE TABLE hits (key TEXT NOT NULL, at INTEGER NOT NULL);
CREATE INDEX hits_key ON hits (key, at);

CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
