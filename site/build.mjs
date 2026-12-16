// Bundles the Worker and everything in public/ into dist/index.js, the one file Flare uploads.
import { createHash } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
import { extname, join, relative } from "node:path";
import { fileURLToPath } from "node:url";
import { build } from "esbuild";

const root = fileURLToPath(new URL(".", import.meta.url));
const pub = join(root, "public");
const TYPES = { ".html": "text/html; charset=utf-8", ".css": "text/css; charset=utf-8", ".js": "text/javascript; charset=utf-8", ".svg": "image/svg+xml", ".png": "image/png", ".txt": "text/plain; charset=utf-8" };
const hash = (s) => createHash("sha256").update(s).digest("hex").slice(0, 16);

const files = {};
for (const e of readdirSync(pub, { recursive: true, withFileTypes: true })) {
  if (!e.isFile() || e.name.startsWith(".")) continue;
  const path = join(e.parentPath, e.name);
  const type = TYPES[extname(e.name)];
  if (!type) throw new Error(`public/${relative(pub, path)}: add its type to build.mjs`);
  const base64 = e.name.endsWith(".png"); // binary files travel as base64
  const body = readFileSync(path, base64 ? "base64" : "utf8");
  files["/" + relative(pub, path)] = { type, body, base64, etag: hash(body) };
}
// Version the page's own scripts and styles, so they can be cached for good.
const page = files["/index.html"];
page.body = page.body.replace(/(src|href)="((?:js|css|assets)\/[^"?]+)"/g, (_, attr, p) => {
  if (!files["/" + p]) throw new Error(`index.html links to ${p}, which isn't in public/`);
  return `${attr}="${p}?v=${files["/" + p].etag}"`;
});
page.etag = hash(page.body);

await build({
  absWorkingDir: root,
  entryPoints: ["src/index.ts"],
  bundle: true,
  format: "esm",
  target: "es2022",
  outfile: "dist/index.js",
  logLevel: "warning",
  plugins: [{
    name: "assets",
    setup(b) {
      b.onResolve({ filter: /^virtual:assets$/ }, () => ({ path: "assets", namespace: "assets" }));
      b.onLoad({ filter: /.*/, namespace: "assets" }, () => ({ contents: JSON.stringify(files), loader: "json" }));
    },
  }],
});
