/** What can be pre-ordered. Prices and descriptions are in public/js/app.js (TB_ITEMS). */
export const ITEMS: Record<string, string> = {
  bot: "Fully assembled",
  base: "tinybase",
  spine: "tinyspine",
  head: "tinyhead",
  arm: "tinyarm",
  parts: "All the parts",
  part: "Replacement parts",
};

/** "bot,arm" → "Fully assembled, tinyarm" */
export const itemNames = (ids: string | null) => (ids ?? "").split(",").filter((id) => Object.hasOwn(ITEMS, id)).map((id) => ITEMS[id]).join(", ");
