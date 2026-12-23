#!/bin/zsh
# Builds TinyBot for Mac through SelfStore (Developer ID, notarized) and publishes it as a GitHub release.
#
#   scripts/release-mac.sh ["Release notes"]
#
# Steps:
#   0. Merge the current branch and origin/main into main, so the release has all the committed work.
#   1. Build TinyBot for the Mac in the SelfStore running on this Mac: archive, Developer ID signing, notarization, .dmg + .zip.
#      The iPhone and Mac apps share one SelfStore project (same path and scheme), so this waits for a running build, switches
#      the project to macOS, and always switches it back to iOS.
#   2. Check the result: stapled, accepted by Gatekeeper, the build it says it is.
#   3. Push main and release TinyBot-<version>.dmg / .zip on GitHub (tag mac-v<version>-<build>).
#      The Mac app updates itself from these (ios/RoboCar/Updates), so the tag and .zip names must stay as they are.
#
# Set up signing in SelfStore ▸ Settings first. Needs `gh auth login`.
#
# Env: SELFSTORE_URL (default http://localhost:8765), DRAFT=1 to create a draft release,
# DRY_RUN=1 to build, check and download only (no merges, pushes or releases; uncommitted changes are built too).
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
API=${SELFSTORE_URL:-http://localhost:8765}/api
NOTES=${1:-}
APP=TinyBot
XCODEPROJ=$ROOT/ios/TinyBot.xcodeproj

say() { print -P "%F{cyan}==>%f $*"; }
die() { print -P "%F{red}error:%f $*" >&2; exit 1; }
json() { python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }

# Brings main and this branch together before the build: merges origin/main and main into the current branch, then moves main up
# to it. The checkout stays on its branch. main is pushed only after the build and its checks pass (push_main).
merge_into_main() {
  BRANCH=$(git branch --show-current)
  [[ -n $BRANCH ]] || die "Check out a branch first (HEAD is detached)"
  local before=$(git rev-parse HEAD) from
  git fetch -q origin main || die "Couldn't fetch origin/main"
  for from in origin/main main; do
    git merge-base --is-ancestor $from HEAD && continue
    say "Merging $from into $BRANCH"
    git merge -q --no-edit $from || { git merge --abort 2>/dev/null; die "$from doesn't merge cleanly into $BRANCH. Merge it, check the app works, then release."; }
  done
  if [[ $BRANCH != main ]]; then
    say "Merging $BRANCH into main"
    git fetch -q . HEAD:main || die "Couldn't move main up to $BRANCH (is main checked out in another worktree?)"
  fi
  MERGED=$(git diff --name-only $before HEAD)
  COMMIT=$(git rev-parse HEAD)
}
push_main() {
  [[ $BRANCH == main ]] || git fetch -q . HEAD:main || die "main moved during the release; merge it and push by hand"
  git push -q origin main
}

if [[ ${DRY_RUN:-0} != 1 ]]; then
  command -v gh >/dev/null || die "Install the GitHub CLI: brew install gh"
  gh auth status >/dev/null 2>&1 || die "Run gh auth login first"
  REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner) || die "No GitHub repo for this checkout"
  [[ -z $(git status --porcelain) ]] || die "Commit your changes first: the release is tagged at the commit that is built."
fi
curl -sf "$API/info" >/dev/null || die "SelfStore isn't running at $API. Open SelfStore on this Mac."
if [[ ${DRY_RUN:-0} != 1 ]]; then merge_into_main; fi

# 1. Build. Registering the same path and scheme again only changes the platform.
register() {  # platform build
  curl -sf -X POST "$API/projects" -H 'Content-Type: application/json' \
    -d "{\"path\":\"$XCODEPROJ\",\"scheme\":\"$APP\",\"platform\":\"$1\",\"build\":$2}"
}
find_id() {
  curl -sf "$API/projects" | python3 -c '
import json,sys
print(next((p["id"] for p in json.load(sys.stdin) if p.get("name")=="TinyBot" and p.get("fileName")=="TinyBot.xcodeproj" and not p.get("repoId")), ""))'
}
ID=$(find_id)
if [[ -n $ID ]]; then
  waiting=0
  while [[ $(curl -sf "$API/projects/$ID" | json 'd.get("state","")') == (queued|building|signing) ]]; do
    (( waiting )) || say "Waiting for the build already in SelfStore ($ID)…"
    waiting=1; sleep 5
  done
fi
STARTED=0
restore() {
  local rc=$?
  trap - EXIT INT TERM
  # Interrupted: stop our build before switching, so a queued one doesn't turn into an iPhone build.
  if (( STARTED )); then curl -s -X POST "$API/projects/$ID/cancel" >/dev/null || true; fi
  register ios false >/dev/null || print -P "%F{red}warning:%f couldn't switch the SelfStore project back to iOS; the next iPhone build will be a Mac app" >&2
  exit $rc
}
trap restore EXIT
trap 'exit 130' INT TERM
say "Building the Mac app…"
ID=$(register macos true | json 'd["id"]') || die "Couldn't start the build"
STARTED=1
last=""
while true; do
  sleep 5
  P=$(curl -sf "$API/projects/$ID") || continue
  state=$(print -r -- $P | json 'd.get("state","")')
  step=$(print -r -- $P | json 'd.get("step") or ""')
  [[ $step != $last ]] && { echo "   $step"; last=$step; }
  case $state in
    succeeded) STARTED=0; break ;;
    failed|cancelled) STARTED=0; die "Build $state: $(print -r -- $P | json 'd.get("error") or d.get("step")'). Log: $API/projects/$ID/log" ;;
  esac
done
VERSION=$(print -r -- $P | json 'd.get("version") or ""')
BUILD=$(print -r -- $P | python3 -c 'import json,re,sys; m=re.search(r"\((\d+)\)", json.load(sys.stdin).get("step") or ""); print(m.group(1) if m else "")')
[[ -n $VERSION && -n $BUILD ]] || die "The build didn't report a version and build number"
[[ $(print -r -- $P | json 'd.get("notarized") is True') == True ]] || die "The build wasn't notarized (set up Developer ID signing in SelfStore ▸ Settings)"

# 2. Download and check.
OUT=$(mktemp -d); mkdir $OUT/check
for kind in dmg zip; do
  apath=$(print -r -- $P | json "[a['path'] for a in d.get('artifacts') or [] if a['name'].endswith('.$kind')][0]")
  curl -sf "${API%/api}$apath" -o $OUT/$APP-$VERSION.$kind || die "Couldn't download the .$kind"
done
xcrun stapler validate $OUT/$APP-$VERSION.dmg >/dev/null || die "The dmg isn't stapled"
ditto -x -k $OUT/$APP-$VERSION.zip $OUT/check
CHECK=$OUT/check/$APP.app
xcrun stapler validate $CHECK >/dev/null || die "The app in the zip isn't stapled"
spctl -a -t exec $CHECK 2>/dev/null || die "Gatekeeper doesn't accept the app in the zip"
[[ $(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' $CHECK/Contents/Info.plist) == $BUILD ]] || die "The zip isn't build $BUILD"
MINOS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' $CHECK/Contents/Info.plist)
rm -rf $OUT/check
if [[ ${DRY_RUN:-0} == 1 ]]; then say "Dry run: built $VERSION ($BUILD), notarized, macOS $MINOS or later → $OUT"; exit 0; fi

# 3. Push and release.
TAG=mac-v$VERSION-$BUILD
if [[ -z $NOTES ]]; then
  prev=$(git describe --tags --match 'mac-v*' --abbrev=0 2>/dev/null || true)
  if [[ -n $prev ]]; then range=("$prev..HEAD"); else range=(-20); fi
  NOTES=$(git log --pretty='- %s' $range | head -30 || true)
fi
NOTES="${NOTES:-$APP $VERSION}

Requires a Mac with Apple silicon and macOS $MINOS or later. Download \`$APP-$VERSION.dmg\`, open it and drag TinyBot to Applications."
say "Releasing $TAG on $REPO"
push_main
gh release create $TAG $OUT/$APP-$VERSION.dmg $OUT/$APP-$VERSION.zip --target $COMMIT \
  --title "$APP for Mac $VERSION ($BUILD)" --notes "$NOTES" ${DRAFT:+--draft}
git fetch -q --tags
say "Done: https://github.com/$REPO/releases/tag/$TAG"
