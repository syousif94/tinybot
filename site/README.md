# tinybot.sammyy.dev

The tinybot website and its mailing list: one Cloudflare Worker, deployed by Flare from `../flare.yml`.
Flare rebuilds and redeploys it when `public/`, `src/` or `migrations/` changes.

- `public/` is the page: plain HTML, CSS and JavaScript. `build.mjs` bundles these files into the Worker, so
  they have to be text (inline SVG is fine; photos would need another home).
- `src/` is the Worker: signup, confirmation, sign-in, the list at `/admin`.
- `npm test` runs everything against a local database and a fake Resend. `npm run dev` runs it locally.

## The mailing list

1. The form in the hero posts to `/api/subscribe`. The address is stored in D1 as not confirmed, and Resend emails a link.
2. Pressing Confirm adds it to the **TinyBot** segment in Resend (made on first use).
3. Write and send updates as Broadcasts in Resend, to that segment. Include Resend's unsubscribe link.
4. Every 15 minutes a cron job sends anything that failed earlier and reads unsubscribes back from Resend.

`/admin` shows the list and has a CSV download. Sign in with a code sent by email. Only addresses in `ADMIN_EMAILS` can.

## Settings

| Name | Where |
| --- | --- |
| `tinybot/RESEND_API_KEY` | Flare → Settings → Secrets. Needs **full access**; a sending-only key can't manage contacts |
| `ADMIN_EMAILS` | `../.prod.vars`, comma-separated. Not in git, because this repo is public |
| `SECRETS_KEY` | `../.prod.vars`, made by Flare. Changing it signs everyone out and breaks unused confirmation links |

## The page's code

| File | What it is |
| --- | --- |
| `index.html` | All markup and copy. Edit text and prices here |
| `css/site.css` | Hover, focus and theme-variable rules. Most styling is inline in `index.html` |
| `js/runtime.js` | Small binding layer: `{{ value }}` holes, `onClick`, `<sc-if>`, `<sc-for>` |
| `js/app.js` | Scroll-driven scenes, pointer and keyboard input, colours, thumbnails, UI state (`renderVals`) |
| `js/signup.js` | The mailing list form |
| `js/rig.js`, `js/gl.js`, `js/sim.js` | Rig and IK, WebGL renderer, room and chores |
| `assets/tinybot-model.js` | The robot model converted from `Robot.glb`, as `window.TB_MODEL` |

Buy, Get the app, Download and Open aren't linked to anything yet.
