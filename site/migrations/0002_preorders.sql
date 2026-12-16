-- One row per person and item. Pre-orders count once the subscriber has confirmed their email.
CREATE TABLE preorders (
  subscriber_id TEXT NOT NULL REFERENCES subscribers (id),
  item TEXT NOT NULL,              -- an id from src/items.ts
  created_at INTEGER NOT NULL,
  PRIMARY KEY (subscriber_id, item)
);
