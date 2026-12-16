/** What can be ordered. Prices and descriptions are in public/js/app.js (TB_ITEMS). */
export const ITEMS: Record<string, string> = {
  bot: "Fully assembled",
  base: "tinybase",
  spine: "tinyspine",
  head: "tinyhead",
  arm: "tinyarm",
  parts: "3D printed parts kit",
  part: "Replacement parts",
};

/** The colours on the page (TB_COLOR_NAMES in public/js/app.js). */
export const COLORS: Record<string, string> = {
  stock: "Stock grey", white: "White", graphite: "Graphite", red: "Red", orange: "Orange", yellow: "Yellow",
  green: "Green", blue: "Blue", pink: "Pink", mix: "Mix and match", silver: "Silver metallic",
};

export const LEAD_TIME = "Please allow 1–4 weeks for parts, assembly and delivery. Replacement parts and part kits can ship as early as the next day.";
export const KIT_NOTE = "The parts kit is only the 3D printed parts. Motors, electronics and hardware aren't included, so you buy those separately.";

/** The notes that go with an order. */
export const orderNotes = (ids: string | null) => (/(^|,)parts(:|,|$)/.test(ids ?? "") ? `${KIT_NOTE} ` : "") + LEAD_TIME;

/** "bot:red,arm" → "Fully assembled (Red), tinyarm" */
export const itemNames = (ids: string | null) => (ids ?? "").split(",").map((x) => x.split(":")).filter(([id]) => Object.hasOwn(ITEMS, id))
  .map(([id, color]) => ITEMS[id] + (color && Object.hasOwn(COLORS, color) ? ` (${COLORS[color]})` : "")).join(", ");
