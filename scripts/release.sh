#!/bin/bash
# Bumps the build number, tests, archives and uploads Ownwave to TestFlight,
# the iOS archive (iPhone, iPad and the watch) and then the Mac's, and commits
# the bump and moves the testflight branch. Pushing stays manual.
#
#   scripts/release.sh            release from main
#   scripts/release.sh --dry-run  everything up to the uploads, the Mac package
#                                 exported into a folder, then undo the bump
#
# The App Store Connect API key is read from ~/.appstoreconnect/flo-release.env
# (ASC_KEY_PATH, ASC_KEY_ID, ASC_ISSUER_ID), which never enters the repo.

set -euo pipefail

dry_run=false
[[ "${1:-}" == "--dry-run" ]] && dry_run=true

cd "$(dirname "$0")/.."
project=Ownwave.xcodeproj/project.pbxproj
simulator=3072226E-5E69-4D8E-AF44-939E882778ED
# The engine tests compile the shared sources for iOS.
iphone_simulator=F0BB9960-F357-4197-95D5-F2B95B2C611C

fail() { echo "release: $*" >&2; exit 1; }

git diff --quiet && git diff --cached --quiet || fail "the working tree has changes"
branch=$(git branch --show-current)
head=$(git rev-parse HEAD)
$dry_run || [[ "$branch" == main ]] || fail "release from main, not $branch"

env_file="$HOME/.appstoreconnect/flo-release.env"
[[ -f "$env_file" ]] || fail "missing $env_file"
# shellcheck source=/dev/null
source "$env_file"
[[ -f "${ASC_KEY_PATH:-}" && -n "${ASC_KEY_ID:-}" && -n "${ASC_ISSUER_ID:-}" ]] \
  || fail "$env_file must set ASC_KEY_PATH, ASC_KEY_ID and ASC_ISSUER_ID"
auth=(-allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH"
  -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")

current=$(grep -m1 -o 'CURRENT_PROJECT_VERSION = [0-9]*' "$project" | grep -o '[0-9]*$')
build=$((current + 1))
# Every target carries the same build number.
[[ $(grep -c "CURRENT_PROJECT_VERSION = $current;" "$project") \
  -eq $(grep -c "CURRENT_PROJECT_VERSION = " "$project") ]] \
  || fail "expected every CURRENT_PROJECT_VERSION to be $current"

# A source file missing from a target would show only as tests that never
# ran or as a failed archive.
ruby scripts/check-project.rb || fail "the project does not match its folders (above)"

work=$(mktemp -d)
# Every exit before the upload, a failure or a dry run, takes the bump back.
bumped=false
finish() {
  if $bumped; then git checkout -q -- "$project"; fi
  xcrun simctl terminate "$simulator" de.m2-entertainment.ownwave.watchkitapp 2>/dev/null || true
  xcrun simctl shutdown "$iphone_simulator" 2>/dev/null || true
}
trap finish EXIT

sed -i '' "s/CURRENT_PROJECT_VERSION = $current;/CURRENT_PROJECT_VERSION = $build;/" "$project"
bumped=true
echo "release: build $build from $branch at $(git rev-parse --short HEAD)"

echo "release: testing"
log="$work/watch-tests.log"
xcodebuild test -project Ownwave.xcodeproj -scheme "Ownwave Watch App" \
  -destination "platform=watchOS Simulator,id=$simulator" >"$log" 2>&1 \
  || fail "tests failed, see $log"
log="$work/engine-tests.log"
xcodebuild test -project Ownwave.xcodeproj -scheme "Ownwave EngineTests" \
  -destination "platform=iOS Simulator,id=$iphone_simulator" >"$log" 2>&1 \
  || fail "engine tests failed, see $log"

echo "release: archiving"
log="$work/archive.log"
xcodebuild archive -project Ownwave.xcodeproj -scheme "Ownwave" -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$work/ownwave.xcarchive" "${auth[@]}" \
  >"$log" 2>&1 || fail "archive failed, see $log"

echo "release: archiving for the Mac"
# Universal: a generic Mac destination builds Apple silicon and Intel.
log="$work/archive-mac.log"
xcodebuild archive -project Ownwave.xcodeproj -scheme "Ownwave" -configuration Release \
  -destination "generic/platform=macOS,variant=Mac Catalyst" \
  -archivePath "$work/ownwave-mac.xcarchive" "${auth[@]}" \
  >"$log" 2>&1 || fail "Mac archive failed, see $log"

for path in "ownwave.xcarchive/Ownwave.app/Ownwave" \
  "ownwave.xcarchive/OwnwaveWidgets.appex/OwnwaveWidgets" \
  "ownwave.xcarchive/Ownwave Watch App.app/Ownwave Watch App" \
  "ownwave-mac.xcarchive/Ownwave.app/Contents/MacOS/Ownwave"; do
  archive=${path%%/*}
  path=${path#*/}
  binary=$(find "$work/$archive" -type f -path "*/$path" | head -1)
  [[ -n "$binary" ]] || fail "no $path in $archive"
  # Through a file: grep -q ending a pipe early could fail the check open.
  strings "$binary" >"$work/strings.txt" || fail "cannot read $path"
  if grep -q FLO_DEBUG "$work/strings.txt"; then fail "$path contains FLO_DEBUG"; fi
  # Swift builds a literal of up to 15 bytes inside the instructions, so a
  # short hook name never shows above. Every hook reads the process
  # environment, which the apps have no other use for, and that call leaves a
  # reference to the selector "environment" whatever the name. (The selector
  # strings alone are no proof: they also hold the names of stored
  # properties, and PlaylistSync has one called environment.)
  xcrun dyld_info -section __DATA __objc_selrefs "$binary" >"$work/selectors.txt" \
    && grep -q '"' "$work/selectors.txt" || fail "cannot read the selectors of $path"
  if grep -q '"environment"' "$work/selectors.txt"; then
    fail "$path reads the process environment, as the FLO_DEBUG hooks do"
  fi
done

if $dry_run; then
  # What a real run uploads goes into a folder, so the Mac's signing and
  # package are proved before a release.
  log="$work/export-mac.log"
  cp scripts/export.plist "$work/export-mac.plist"
  plutil -replace destination -string export "$work/export-mac.plist"
  xcodebuild -exportArchive -archivePath "$work/ownwave-mac.xcarchive" \
    -exportOptionsPlist "$work/export-mac.plist" -exportPath "$work/export-mac" "${auth[@]}" \
    >"$log" 2>&1 || fail "Mac export failed, see $log"
  echo "release: dry run done, build $build archived in $work, the Mac package in" \
    "$work/export-mac, nothing uploaded"
  exit 0
fi

# The tree must still be the one built: the same branch and commit, and no
# change but the bump. Asked before the upload, so that a tree changed during
# the tests or the archive is not uploaded, and again after it, since a change
# made meanwhile is neither committed with the bump nor taken back.
unchanged() {
  [[ $(git branch --show-current) == "$branch" && $(git rev-parse HEAD) == "$head" ]] \
    && git diff --cached --quiet && git diff --quiet -- . ":(exclude)$project" \
    && git show "HEAD:$project" \
      | sed "s/CURRENT_PROJECT_VERSION = $current;/CURRENT_PROJECT_VERSION = $build;/" \
      | cmp -s - "$project"
}
unchanged || { git status --short --branch >&2; fail "the branch, commit or tree changed" \
  "during the run (status above), nothing uploaded"; }

echo "release: uploading for iPhone, iPad and the watch"
# A failed upload takes the bump back like any failure. The export can still
# fail after App Store Connect took the build (a timeout while it waits for
# the answer): the number is then taken there, and the next run, which counts
# up from the same one, is refused at the upload after its tests and archive.
# Before running again, set every CURRENT_PROJECT_VERSION to the number that
# went up and commit that by hand, so the next run uploads the one after it.
log="$work/upload.log"
xcodebuild -exportArchive -archivePath "$work/ownwave.xcarchive" \
  -exportOptionsPlist scripts/export.plist -exportPath "$work/export" "${auth[@]}" \
  >"$log" 2>&1 || fail "upload failed, see $log"
# Build $build is on App Store Connect now; its number must stay taken.
bumped=false

# After the iOS upload, so a Mac that fails leaves the number with the build
# that went up. App Store Connect numbers the Mac's builds apart from iOS's,
# so the Mac archive kept in $work can still go up with this number.
echo "release: uploading for the Mac"
mac_log="$work/upload-mac.log"
mac_failed=false
uploaded="for iPhone, iPad, the watch and the Mac"
xcodebuild -exportArchive -archivePath "$work/ownwave-mac.xcarchive" \
  -exportOptionsPlist scripts/export.plist -exportPath "$work/export-mac" "${auth[@]}" \
  >"$mac_log" 2>&1 || {
  mac_failed=true
  uploaded="for iPhone, iPad and the watch, the Mac's upload did not finish (see $mac_log)"
}

unchanged || { git status --short --branch >&2; fail "build $build uploaded $uploaded, but" \
  "the branch, commit or tree changed during the upload (status above); commit the bump and" \
  "move testflight by hand"; }
git commit -q -m "bump build number to $build" -- "$project" \
  || fail "build $build uploaded $uploaded, commit the bump by hand"
echo "release: build $build uploaded $uploaded, and committed"
git branch -f testflight HEAD || fail "move testflight to $(git rev-parse --short HEAD) by hand"
echo "release: testflight moved to $(git rev-parse --short HEAD); push when ready"
if $mac_failed; then
  # Like the iOS upload, it can fail after App Store Connect took the build.
  fail "the Mac upload did not finish, see $mac_log; unless App Store Connect shows the Mac's" \
    "build $build, upload $work/ownwave-mac.xcarchive by hand with scripts/export.plist"
fi
# Kept until here: a failure's message points at its log in it.
rm -rf "$work"
