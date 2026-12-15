#!/usr/bin/env bash
# MIT License - Copyright (c) fintonlabs.com
#
# The only thing in this repository that ships anything. Releases are cut on
# this Mac, never in CI: signing and notarising need the Developer ID
# certificate and the notarytool keychain profile, which only live here.
#
#   scripts/release.sh 1.0.1
#   scripts/release.sh 1.0.1 --dry-run          # everything except tag and publish
#   scripts/release.sh 1.0.1 --notes NOTES.md   # release body; otherwise generated
#
# It refuses rather than guesses: a dirty tree, an existing tag, a failing test
# or an unnotarised image all stop it before anything becomes visible.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

VERSION="" ; DRY_RUN=0 ; NOTES=""
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --notes)   shift; NOTES="$1" ;;
    *) [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && VERSION="$1" ;;
  esac
  shift
done

red()   { printf '\033[31m%s\033[0m' "$1"; }
green() { printf '\033[32m%s\033[0m' "$1"; }
dim()   { printf '\033[2m%s\033[0m'  "$1"; }
step()  { printf '\n%s %s\n' "$(green ▸)" "$1"; }
die()   { printf '\n%s %s\n' "$(red ✗)" "$1" >&2; [ $# -gt 1 ] && printf '%s\n' "$(dim "  $2")" >&2; exit 1; }

[ -n "$VERSION" ] || die "no version given" "scripts/release.sh 1.0.1 [--dry-run] [--notes file]"
[ -z "$NOTES" ] || [ -f "$NOTES" ] || die "notes file not found: $NOTES"

PROFILE="${NOTARY_KEYCHAIN_PROFILE:-notarytool}"
NAME="Strata"
APP="build/$NAME.app"
VFILE="VERSION"
DIST="dist"
DMG="$DIST/$NAME-$VERSION.dmg"

# ---- refuse before building anything ---------------------------------------

step "Checking the tree is clean"
[ -z "$(git status --porcelain)" ] || \
  die "the working tree has uncommitted changes" "a release must correspond to a commit"

BRANCH=$(git rev-parse --abbrev-ref HEAD)
[ "$BRANCH" = "main" ] || printf '%s\n' "$(dim "  on $BRANCH, not main: continuing, but this is unusual")"

step "Checking the version is new"
git fetch --tags --quiet origin
git tag --list | grep -qx "v$VERSION" && die "v$VERSION already exists as a tag" "pick a later version"

step "Checking the signing identity is present"
IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
  | grep "Developer ID Application" | head -1 | sed -E 's/.*"(.*)"/\1/')"
[ -n "$IDENTITY" ] || die "no Developer ID certificate in the keychain" \
  "without it the build cannot be notarised or distributed"

# Before the build: a 403 here is the Apple developer agreement or membership,
# not this machine, and finding out early costs nothing.
step "Checking notarytool credentials"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 || \
  die "notarytool refused the keychain profile '$PROFILE'" \
      "xcrun notarytool store-credentials \"$PROFILE\" --apple-id <id> --team-id <team>  (or: the developer agreement needs accepting)"

# ---- prove it works before making it visible -------------------------------

step "Running the tests"
swift test >/dev/null 2>&1 || die "swift test failed" "a release with failing tests is not a release"

step "Setting the version to $VERSION"
# A dry run must leave the tree as it found it, or the next run refuses.
[ "$DRY_RUN" = "1" ] && trap 'git checkout -- "$VFILE" 2>/dev/null || true' EXIT
echo "$VERSION" > "$VFILE"

step "Building and signing with $IDENTITY"
scripts/bundle.sh 2>&1 | tail -1 | sed 's/^/  /'

rm -rf dist && mkdir -p dist

# Absolute paths into this machine break on every other Mac.
step "Checking the binary for build-machine paths"
if strings -a "$APP/Contents/MacOS/$NAME" | grep -q "$HOME/"; then
  die "the binary references $HOME" "$(strings -a "$APP/Contents/MacOS/$NAME" | grep "$HOME/" | head -3)"
fi

# Launch a copy (a launched bundle can't be stapled) with .build moved away, so
# nothing can be found through the checkout. Staying alive for a few seconds is the test.
step "Smoke-testing a copy with the build directory moved away"
SMOKE="$DIST/smoke/$NAME.app"
mkdir -p "$DIST/smoke" && ditto "$APP" "$SMOKE"
mv .build .build.away
trap 'mv .build.away .build 2>/dev/null || true; [ "$DRY_RUN" = "1" ] && git checkout -- "$VFILE" 2>/dev/null || true' EXIT
"$SMOKE/Contents/MacOS/$NAME" & PID=$!
sleep 4
kill -0 "$PID" 2>/dev/null || die "the app exited within 4 seconds of launch"
kill "$PID"; wait "$PID" 2>/dev/null || true
mv .build.away .build
rm -rf "$DIST/smoke"

# The app and the disk image each need their own ticket. Notarise the app first
# so the copy dragged into /Applications passes Gatekeeper offline.
step "Notarising the app"
ditto -c -k --keepParent "$APP" "$DIST/$NAME-$VERSION.zip"
xcrun notarytool submit "$DIST/$NAME-$VERSION.zip" --keychain-profile "$PROFILE" --wait 2>&1 | sed 's/^/  /' | tee "$DIST/notary-app.log"
grep -q "status: Accepted" "$DIST/notary-app.log" || \
  die "Apple did not accept the app" "xcrun notarytool log <id> --keychain-profile $PROFILE"
xcrun stapler staple "$APP" >/dev/null || die "could not staple the app"
rm "$DIST/$NAME-$VERSION.zip"

step "Building the disk image"
STAGING="$DIST/staging"
mkdir -p "$STAGING"
ditto "$APP" "$STAGING/$NAME.app"
ln -s /Applications "$STAGING/Applications"
# Versioned volume name: macOS refuses writes under a /Volumes/<name> an app was once launched from.
hdiutil create -volname "$NAME $VERSION" -srcfolder "$STAGING" -ov -format UDZO -quiet "$DMG"
rm -rf "$STAGING"

# Order is sign → notarise → staple. Signing after stapling destroys the ticket.
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

step "Notarising the disk image"
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait 2>&1 | sed 's/^/  /' | tee "$DIST/notary-dmg.log"
grep -q "status: Accepted" "$DIST/notary-dmg.log" || \
  die "Apple did not accept the disk image" "xcrun notarytool log <id> --keychain-profile $PROFILE"
xcrun stapler staple "$DMG" >/dev/null || die "could not staple the disk image"

# ---- verify the artifacts, not the intention -------------------------------

step "Verifying what a download will see"
xcrun stapler validate "$DMG" >/dev/null 2>&1 || die "$DMG has no notarisation ticket stapled"

ASSESSMENT=$(spctl -a -vvv -t open --context context:primary-signature "$DMG" 2>&1 || true)
case "$ASSESSMENT" in
  *"Notarized Developer ID"*) echo "  $(basename "$DMG"): Gatekeeper accepts it" ;;
  *) die "Gatekeeper does not accept $(basename "$DMG")" "$ASSESSMENT" ;;
esac

MNT=$(hdiutil attach -nobrowse -readonly "$DMG" | grep Volumes | awk -F'\t' '{print $NF}')
ASSESSMENT=$(spctl -a -vvv -t exec "$MNT/$NAME.app" 2>&1 || true)
STAPLED=$(xcrun stapler validate "$MNT/$NAME.app" 2>&1 | tail -1)
hdiutil detach "$MNT" -quiet
case "$ASSESSMENT" in
  *"Notarized Developer ID"*) echo "  $NAME.app inside it: Gatekeeper accepts it" ;;
  *) die "Gatekeeper does not accept the app inside the image" "$ASSESSMENT" ;;
esac
case "$STAPLED" in
  *"worked"*) echo "  $NAME.app inside it: ticket stapled" ;;
  *) die "the app inside the image has no stapled ticket" "$STAPLED" ;;
esac

if [ "$DRY_RUN" = "1" ]; then
  printf '\n%s %s is built and verified. Nothing was tagged or published.\n  %s\n\n' \
    "$(green ✓)" "$VERSION" "$(dim "artifact: $DMG; tree left untouched")"
  exit 0
fi

# ---- only now does any of it become visible --------------------------------

step "Committing, tagging and publishing"
if [ -n "$(git status --porcelain -- "$VFILE")" ]; then
  git add "$VFILE"
  git commit -q -m "Release $VERSION"
fi
git push -q origin "$BRANCH"
git tag -a "v$VERSION" -m "$NAME $VERSION"
git push -q origin "v$VERSION"

NOTES_ARG=(--generate-notes)
[ -n "$NOTES" ] && NOTES_ARG=(--notes-file "$NOTES")

gh release create "v$VERSION" "$DMG" --title "$NAME $VERSION" "${NOTES_ARG[@]}"

printf '\n%s %s %s published.\n\n' "$(green ✓)" "$NAME" "$VERSION"
