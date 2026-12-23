# Agent Guidelines

## Git workflow

- When a feature or fix is done (builds and checks pass), always commit it with a clear, descriptive message.
- Then release the Mac app (below). That includes merging the finished work into `main` and pushing `main`; no need to ask.
- Never force-push, and don't merge or push for any other reason without the user's confirmation.

## Release the Mac app

The user wants every finished change released for the Mac, without being asked each time. This is standing permission to merge
into and push `main` and publish the release. From the repo root:

```bash
scripts/release-mac.sh "What changed, in a line or two for users"
```

It merges the current branch into `main`, has SelfStore build TinyBot for the Mac, sign it with Developer ID and notarize it, checks
the result, and publishes the `.dmg` and `.zip` as a GitHub release (`mac-v<version>-<build>`). `DRY_RUN=1` builds and checks only.

- The Mac and iPhone builds share one SelfStore project (`tinybot-tinybot`). The script waits for a running build, switches the
  project to macOS and always switches it back to iOS. Don't start an iPhone build while it runs. If it was killed, check that
  `platform` in `GET http://localhost:8765/api/projects/tinybot-tinybot` is `ios`.
- Every release is built from `main` with the latest working code in it. The script does this before it builds: it merges
  `origin/main` and `main` into the current branch, then moves `main` up to it. The user has approved that merge, so don't ask.
  Only release from a branch whose committed work is finished and builds. Never force-push.
- Before you run it, look for finished work on other branches (`git branch -a --no-merged main`, `git worktree list`). Merge what
  is clearly finished; leave out work in progress and tell the user what you left out.
- If a merge conflicts, the script stops before building. Resolve it, build and check the app again, then rerun. Also check the
  app again if the merge brought in code you hadn't built.
- Other agents may be working in this checkout. If `git status` shows changes that aren't yours, don't commit, stash or
  discard them, and don't release over them: say the release is waiting on them.
- Skip it, and say so, when nothing in the Mac app changed (docs, website or iPhone-only work), when SelfStore isn't running,
  or when the build or checks fail. Never publish an ad hoc or un-notarized build.
- One release per finished task, not per commit. It takes several minutes: run it in the background and wait for it.
- Mac tags start with `mac-v`; `firmware-v` tags are ESP32 firmware, a separate release (see `README.md`).
- When it's done, give the user the version, build number and release link.
