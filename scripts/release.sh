#!/usr/bin/env bash
# Build the downloadable GamGUI for a tagged release: archived in Release, exported for Developer ID,
# the embedded GAM signed with the same identity, notarized, stapled, checked, zipped with its SHA-256.
#
#   scripts/release.sh 0.2.0     # writes build/release.noindex/SwiftGamGui-0.2.0.zip and .zip.sha256
#
# It needs, on the Mac that signs:
# - a clean checkout whose app sources are the tag's (v<version>), so the download is that version's code;
# - the pinned GAM vendored (scripts/fetch_gam.sh), which the build's Embed GAM phase checks;
# - Xcode signed in to the Apple Developer account, and one "Developer ID Application" identity in the
#   login keychain; its team is the team the app is built and provisioned for (Config/Local.xcconfig's
#   DEVELOPMENT_TEAM, if set, must be the same team);
# - a notarytool profile named gamgui-notary (xcrun notarytool store-credentials gamgui-notary).
# It types no password and reads no secret: Xcode, codesign and notarytool use what the keychain holds.
#
# Signing: the archive is signed for development (the Embed GAM phase signs GAM then), the export
# re-signs the app for Developer ID with a Developer ID provisioning profile (the keychain access group
# needs one), and this script then signs every Mach-O in the embedded GAM with the Developer ID identity
# and a secure timestamp (GAM keeps its own entitlements, Signing/gam.entitlements), and re-seals the
# app around it with the entitlements the export gave it. scripts/check_app.sh --team then checks the
# whole bundle (no get-task-allow, exact entitlements, hardened runtime, GAM at the pin) and this script
# checks every signature is Developer ID with a timestamp. Output lives in a .noindex folder so Spotlight
# doesn't index another copy of the app (Siri picks apps by name).
set -euo pipefail
fail() { echo "release: $*" >&2; exit 1; }
say() { echo "==> $*"; }

VERSION="${1:-}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "usage: scripts/release.sh X.Y.Z (the tag is vX.Y.Z)"
TAG="v$VERSION"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
PROFILE="gamgui-notary"
OUT="$ROOT/build/release.noindex"
NAME="SwiftGamGui-$VERSION"
# What the app is built from. The tag's tree must match HEAD here, or the binary isn't the tag's code.
SOURCES=(App Config Packages Signing SwiftGamGui.xcodeproj Vendor/gam7
  scripts/embed_gam.sh scripts/fetch_gam.sh scripts/gam_checksums.txt)

# --- The source is the tag's ------------------------------------------------------------------------
[ -z "$(git status --porcelain)" ] || fail "the working tree isn't clean; release from a clean checkout of $TAG"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || fail "no tag $TAG here (git fetch --tags)"
git diff --quiet "$TAG" HEAD -- "${SOURCES[@]}" \
  || fail "the app sources differ from $TAG (git diff $TAG HEAD -- ${SOURCES[*]})"
settings="$(xcodebuild -project SwiftGamGui.xcodeproj -target GamGUI -configuration Release -showBuildSettings 2>/dev/null)" \
  || fail "xcodebuild can't read the project's build settings"
setting() { sed -nE "s/^ +$1 = (.*)$/\1/p" <<<"$settings" | head -1; }
[ "$(setting MARKETING_VERSION)" = "$VERSION" ] || fail "MARKETING_VERSION is $(setting MARKETING_VERSION), not $VERSION"

# --- The identity and the notary profile ------------------------------------------------------------
ids="$(security find-identity -v -p codesigning | grep '"Developer ID Application: ' || true)"
[ -n "$ids" ] || fail "no valid \"Developer ID Application\" identity in the keychain: create one in Xcode → Settings → Accounts → Manage Certificates"
[ "$(wc -l <<<"$ids")" -eq 1 ] || fail "more than one Developer ID Application identity; keep one:
$ids"
IDENTITY="$(sed -nE 's/^ *[0-9]+\) ([0-9A-F]{40}) .*$/\1/p' <<<"$ids")"
TEAM="$(sed -nE 's/.*\(([A-Z0-9]{10})\)"$/\1/p' <<<"$ids")"
[ -n "$IDENTITY" ] && [ -n "$TEAM" ] || fail "can't read the identity's hash and team from: $ids"
local_team="$(setting DEVELOPMENT_TEAM)"
[ -z "$local_team" ] || [ "$local_team" = "$TEAM" ] \
  || fail "DEVELOPMENT_TEAM is $local_team but the Developer ID identity is team $TEAM"
xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
  || fail "no working notarytool profile $PROFILE: xcrun notarytool store-credentials $PROFILE"
say "Releasing $TAG as team $TEAM"

# --- Archive and export -----------------------------------------------------------------------------
rm -rf "$OUT"
mkdir -p "$OUT"
ARCHIVE="$OUT/GamGUI.xcarchive"
EXPORT="$OUT/export"
say "Archiving (Release)"
xcodebuild archive -quiet -project SwiftGamGui.xcodeproj -scheme GamGUI -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  -derivedDataPath "$OUT/DerivedData.noindex" -allowProvisioningUpdates \
  DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" \
  CODE_SIGN_ENTITLEMENTS="$ROOT/Config/GamGUI-Team.entitlements" \
  || fail "the archive failed"
cat >"$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>developer-id</string>
	<key>signingStyle</key><string>automatic</string>
	<key>signingCertificate</key><string>Developer ID Application</string>
	<key>teamID</key><string>$TEAM</string>
	<key>destination</key><string>export</string>
</dict>
</plist>
PLIST
say "Exporting for Developer ID"
xcodebuild -exportArchive -quiet -archivePath "$ARCHIVE" -exportPath "$EXPORT" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates || fail "the export failed"
APP="$EXPORT/GamGUI.app"
[ -d "$APP" ] || fail "the export made no GamGUI.app"

# --- GAM signed with the Developer ID, then the app re-sealed ---------------------------------------
GAM7="$APP/Contents/Resources/gam7"
sign() { codesign --force --options runtime --timestamp --sign "$IDENTITY" "$@"; }
say "Signing the embedded GAM with the Developer ID"
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in Mach-O*) sign "$f" ;; esac
done < <(find "$GAM7/lib" -type f -print0)
sign --entitlements "$ROOT/Signing/gam.entitlements" "$GAM7/gam"
codesign -d --entitlements - --xml "$APP" >"$OUT/app.entitlements" 2>/dev/null \
  || fail "can't read the exported app's entitlements"
sign --entitlements "$OUT/app.entitlements" "$APP"

# --- Checks before notarizing -----------------------------------------------------------------------
say "Checking the signed app"
"$ROOT/scripts/check_app.sh" "$APP" --team
# Every Mach-O: the Developer ID identity, a secure timestamp, the hardened runtime.
while IFS= read -r -d '' f; do
  case "$(file -b "$f")" in Mach-O*) ;; *) continue ;; esac
  info="$(codesign -dvv "$f" 2>&1)" || fail "can't read the signature of ${f#"$APP"/}"
  grep -qF "Authority=Developer ID Application: " <<<"$info" || fail "not Developer ID signed: ${f#"$APP"/}"
  grep -qF "TeamIdentifier=$TEAM" <<<"$info" || fail "not team $TEAM: ${f#"$APP"/}"
  grep -q '^Timestamp=' <<<"$info" || fail "no secure timestamp: ${f#"$APP"/}"
  grep -qE 'flags=0x[0-9a-f]+\(([^)]*,)?runtime' <<<"$info" || fail "no hardened runtime: ${f#"$APP"/}"
done < <(find "$APP" -type f -print0)
info="$(codesign -dvv "$APP" 2>&1)"
grep -qF "TeamIdentifier=$TEAM" <<<"$info" && grep -q '^Timestamp=' <<<"$info" || fail "the app's own signature"

# --- Notarize, staple, assess -----------------------------------------------------------------------
say "Notarizing (this waits for Apple)"
ditto -c -k --keepParent "$APP" "$OUT/notarize.zip"
result="$(xcrun notarytool submit "$OUT/notarize.zip" --keychain-profile "$PROFILE" --wait --output-format json)" \
  || fail "notarytool submit failed: $result"
status="$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1]).get("status",""))' "$result")"
if [ "$status" != Accepted ]; then
  id="$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1]).get("id",""))' "$result")"
  [ -z "$id" ] || xcrun notarytool log "$id" --keychain-profile "$PROFILE" >&2 || true
  fail "notarization: $status"
fi
rm -f "$OUT/notarize.zip"
xcrun stapler staple "$APP" || fail "stapling failed"
xcrun stapler validate "$APP" || fail "the staple doesn't validate"
assessment="$(spctl -a -vv -t exec "$APP" 2>&1)" || fail "Gatekeeper rejects the app: $assessment"
echo "$assessment"
grep -qF "source=Notarized Developer ID" <<<"$assessment" || fail "Gatekeeper doesn't accept it as notarized Developer ID"

# --- The download ------------------------------------------------------------------------------------
( cd "$EXPORT" && ditto -c -k --keepParent GamGUI.app "$OUT/$NAME.zip" )
( cd "$OUT" && shasum -a 256 "$NAME.zip" >"$NAME.zip.sha256" && shasum -a 256 -c "$NAME.zip.sha256" )
say "Done: $OUT/$NAME.zip"
cat "$OUT/$NAME.zip.sha256"
