-- Orders from the cart.
-- status: checkout (sent to Stripe, not paid), paid, unpaid (placed by email while Stripe wasn't connected)
CREATE TABLE orders (
  id TEXT PRIMARY KEY,         -- also the Checkout Session's client_reference_id
  status TEXT NOT NULL,
  lines TEXT NOT NULL,         -- JSON: [{ item, color, qty, note }]
  total INTEGER NOT NULL,      -- in cents
  email TEXT,
  name TEXT,
  address TEXT,
  created_at INTEGER NOT NULL,
  paid_at INTEGER
);
CREATE INDEX orders_created ON orders (created_at);
