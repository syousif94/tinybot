# Agent Guidelines

## Git workflow

- When a feature or fix is done (builds and checks pass), always commit it with a clear, descriptive message.
- On `main`, then release the Mac app (below). That includes pushing `main`; no need to ask.
- On another branch, ask the user whether to push it, or merge into `main` and push. Release after the merge.
- Never force-push or merge without the user's confirmation, and don't push for any other reason without it.

## Release the Mac app

The user wants every finished change released for the Mac, signed and notarized, without being asked each time. SelfStore on
this Mac (http://localhost:8765, API in `../../SelfStore/AGENTS.md`) builds and signs it. There is no script; from the repo root:

1. Check that `git status --short` is empty and `curl -s -m 3 http://localhost:8765/api/info` answers.
2. The Mac and iPhone builds share one SelfStore project, `tinybot-tinybot`. If its `state` is queued, building or signing, wait
   for that build. Then switch it to the Mac and start the build:
   ```bash
   curl -sf -X POST http://localhost:8765/api/projects -H 'Content-Type: application/json' \
     -d "{\"path\": \"$PWD/ios/TinyBot.xcodeproj\", \"scheme\": \"TinyBot\", \"platform\": \"macos\", \"build\": true}"
   ```
3. Poll `GET /api/projects/tinybot-tinybot` until `state` is `succeeded` or `failed` (log: `…/tinybot-tinybot/log`). Go on only
   if it succeeded with `"notarized": true`. `version` and `step` ("Built 1.0 (202612212148), notarized") have the version and build.
4. Download the `.dmg` and `.zip` listed in `artifacts` (each `path` is relative to http://localhost:8765) to a temporary folder,
   as `TinyBot-<version>.dmg` and `TinyBot-<version>.zip`. Check them: `xcrun stapler validate` on the dmg, and
   `spctl -a -t exec -v` on the app unpacked from the zip (`ditto -x -k`).
5. **Always, also after a failure**: once the build has ended, switch the project back with the same POST, with
   `"platform": "ios"` and `"build": false`. Otherwise the next iPhone build makes a Mac app.
6. Push and publish. `HEAD` must still be the commit that was built:
   ```bash
   git push origin main
   gh release create mac-v<version>-<build> TinyBot-<version>.dmg TinyBot-<version>.zip --target $(git rev-parse HEAD) \
     --title "TinyBot for Mac <version> (<build>)" --notes "What changed, for users"
   ```
   (Give the files' full paths.) End the notes with the requirements: a Mac with Apple silicon, macOS 26.1 or later.

- Other agents may be working in this checkout. If `git status` shows changes that aren't yours, don't commit, stash or
  discard them, and don't release over them: say the release is waiting on them.
- Skip it, and say so, when nothing in the Mac app changed (docs, website or iPhone-only work), when SelfStore isn't running,
  or when the build or checks fail. Never publish an ad hoc or un-notarized build.
- One release per finished task, not per commit. It takes several minutes: run it in the background and wait for it.
- Mac tags start with `mac-v`; `firmware-v` tags are ESP32 firmware, a separate release (see `README.md`).
- When it's done, give the user the version, build number and release link.
