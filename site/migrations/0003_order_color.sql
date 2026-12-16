-- The colour chosen for an order: an id from src/items.ts. Older orders have none.
ALTER TABLE preorders ADD COLUMN color TEXT;
