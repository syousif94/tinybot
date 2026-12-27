# tinybot.sammyy.dev

The TinyBot website and its order list: one Cloudflare Worker, deployed by Flare from `../flare.yml`.
Flare rebuilds and redeploys it when `public/`, `src/` or `migrations/` changes.

- `public/` is the page: plain HTML, CSS and JavaScript. `build.mjs` bundles these files into the Worker, so
  keep them small: text, and PNGs of a few dozen KB.
- `src/` is the Worker: orders, confirmation, sign-in, the list at `/admin`.
- `npm test` runs everything against a local database, a fake Resend and a fake Stripe. `npm run dev` runs it locally.

## Orders and the mailing list

People join the mailing list by ordering from the cart.

1. Cart orders invite the buyer. The older email-only order, `/api/preorder`, still works but nothing on the page posts to it. Its address, item and colour (`src/items.ts`) are stored in D1 as not confirmed, and Resend emails a link.
2. Pressing Confirm adds it to the **TinyBot** segment in Resend (made on first use).
3. Write and send updates as Broadcasts in Resend, to that segment. Include Resend's unsubscribe link.
4. Every 15 minutes a cron job sends anything that failed earlier and reads unsubscribes back from Resend.

`/admin` shows who ordered what, with totals for confirmed people, and has a CSV download. Sign in with a code sent by email. Only addresses in `ADMIN_EMAILS` can.

## The cart

The + on a hardware card adds to a cart kept in the browser (`public/js/cart.js`) in the chosen colour. The Order now button scrolls down to those cards. Prices are set in `src/items.ts`; the tests check that `js/app.js` shows the same ones.

1. `POST /api/cart` checks the lines, stores the order in D1 and sends the buyer to Stripe Checkout, which handles Apple Pay, cards and the US shipping address.
2. When they come back, the Worker asks Stripe whether it was paid. The cron job does the same for buyers who closed the tab, so there's no webhook to set up.
3. Buyers are invited to the mailing list with the same confirmation email. `/admin` lists the orders and has a CSV.

Without a Stripe key the cart asks for an email address instead and saves the order as not paid. Shipping and sales tax aren't added to the total.

## Settings

| Name | Where |
| --- | --- |
| `tinybot/RESEND_API_KEY` | Flare → Settings → Secrets. Needs **full access**; a sending-only key can't manage contacts |
| `tinybot/STRIPE_SECRET_KEY` | Flare → Settings → Secrets. A restricted key with Checkout Sessions: Write is enough. `sk_test_` or `rk_test_` keys try it without real money |
| `ADMIN_EMAILS` | `../.prod.vars`, comma-separated. Not in git, because this repo is public |
| `SECRETS_KEY` | `../.prod.vars`, made by Flare. Changing it signs everyone out and breaks unused confirmation links |

## The page's code

| File | What it is |
| --- | --- |
| `index.html` | All markup and copy. Edit text and prices here |

A `tinybot/NAME` that isn't set in Flare uses `NAME`, so `RESEND_API_KEY` and `STRIPE_SECRET_KEY` added once serve every project; add the `tinybot/` one to give TinyBot its own (such as a restricted Stripe key).
| `css/site.css` | Hover, focus and theme-variable rules. Most styling is inline in `index.html` |
| `js/runtime.js` | Small binding layer: `{{ value }}` holes, `onClick`, `<sc-if>`, `<sc-for>` |
| `js/app.js` | Scroll-driven scenes, pointer and keyboard input, colours, thumbnails, UI state (`renderVals`) |
| `js/cart.js` | The cart: adding, the panel that grows to full height, checkout |
| `assets/icon.png` | The iOS app's icon, rendered from `ios/RoboCar/RoboController.icon` with Icon Composer's `ictool` |
| `js/rig.js`, `js/gl.js`, `js/sim.js` | Rig and IK, WebGL renderer, room and chores |
| `assets/tinybot-model.js` | The robot model converted from `Robot.glb`, as `window.TB_MODEL` |

The Mac app's Download goes to `/download/mac`, which the Worker redirects to the newest `mac-v` release's `.dmg`, and The repo's Open goes to GitHub. Get the app (iOS) and the other Downloads aren't linked to anything yet.
