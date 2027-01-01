#!/bin/bash
# Proves that Scripts/release-check.sh can fail: breaks a temporary copy of a good app in one way at a
# time and expects the matching complaint. Never touches the app it is given.
# Usage: Scripts/release-check-test.sh [Notched.app]   (default: the app Scripts/package.sh built last)
set -euo pipefail
cd "$(dirname "$0")/.."

GOOD=${1:-.build/release/Build/Products/Release/Notched.app}
[[ -d $GOOD ]] || { echo "no Release app at $GOOD; run Scripts/package.sh --no-install first" >&2; exit 2; }

T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
APP="$T/Notched.app"
HELPER="$APP/Contents/Helpers/notched-agent"
# as Scripts/package.sh stages it: the built app can carry a sync app's notes
ditto "$GOOD" "$T/clean/Notched.app"
GOOD="$T/clean/Notched.app"
xattr -cr "$GOOD"
RESOURCES="$APP/Contents/Resources"

seal() { codesign --force --sign - --options runtime "$@" 2>/dev/null; }

# Replaces the helper with a real program that contains the given text. More arguments go to clang.
plant() {
  local text=$1; shift
  printf '#include <stdio.h>\nint main(void) { return puts("%s"); }\n' "$text" >"$T/planted.c"
  xcrun --sdk macosx clang -arch arm64 "$@" "$T/planted.c" -o "$HELPER"
  seal "$HELPER"
}

fresh() { rm -rf "$APP"; cp -Rc "$GOOD" "$APP"; }

# refuses <what is wrong> <expected complaint> <command that breaks $APP>...
# The app is sealed again after the command, so only the thing being tested is wrong with it.
refuses() {
  local what=$1 complaint=$2; shift 2
  fresh; "$@"; seal "$APP"
  expect "$what" "$complaint" "$APP"
}

expect() {
  local what=$1 complaint=$2 target=$3 output status=0
  output=$(Scripts/release-check.sh "$target" 2>&1) || status=$?
  if [[ $status -ne 1 ]] || ! grep -q "^UNSAFE .*$complaint" <<<"$output"; then
    printf 'FAIL %s: expected "%s" and exit 1, got exit %s and:\n%s\n' "$what" "$complaint" "$status" "$output"
    exit 1
  fi
  echo "ok   refuses $what"
}

Scripts/release-check.sh "$GOOD" >/dev/null || { echo "FAIL the untouched app must pass"; exit 1; }
echo "ok   accepts the untouched app"

# Signing
debuggable() {
  plutil -create xml1 "$T/debug.entitlements"
  plutil -insert 'com\.apple\.security\.get-task-allow' -bool true "$T/debug.entitlements"
  seal --entitlements "$T/debug.entitlements" "$1"
}
refuses "a helper others can attach to" "notched-agent has the entitlement com.apple.security.get-task-allow" debuggable "$HELPER"
soft_helper() { codesign --force --sign - "$HELPER" 2>/dev/null; }
refuses "a helper without the hardened runtime" "notched-agent lacks the hardened runtime" soft_helper
# Apple's certificate stands in for a developer's; nothing here signs with one.
refuses "a program signed with a certificate" "notched-agent is signed by an identity: " cp /usr/bin/true "$HELPER"
refuses "a second architecture" "notched-agent is built for .*x86_64.* not arm64 alone" plant hello -arch x86_64

# What sealing the app again would put right.
fresh; debuggable "$APP"
expect "an app others can attach to" "MacOS/Notched has the entitlement com.apple.security.get-task-allow" "$APP"
fresh; codesign --force --sign - "$APP" 2>/dev/null
expect "an app without the hardened runtime" "MacOS/Notched lacks the hardened runtime" "$APP"
fresh; codesign --remove-signature "$HELPER"
expect "an unsigned helper" "notched-agent is not signed" "$APP"
fresh; echo "# changed" >>"$RESOURCES/mediaremote-adapter.pl"
expect "a file changed after signing" "the signature of Notched.app is not valid" "$APP"

# Personal data
note() { printf 'built by %s\n' "$1" >"$RESOURCES/note.txt"; }
wide_note() { note "$1"; iconv -t UTF-16LE "$RESOURCES/note.txt" >"$RESOURCES/note.strings"; rm "$RESOURCES/note.txt"; }
refuses "a home folder in a program" "notched-agent: a home folder" plant /Users/somebody/Notched/main.swift
refuses "this Mac's home folder in a program" "notched-agent: a name from this Mac" plant "$HOME/x"
refuses "this Mac's home folder in UTF-16" "note.strings: a name from this Mac" wide_note "$HOME"
# Another Mac, where the user, the Mac or both have the name in TEST_NAME.
mkdir "$T/bin"
for command in id hostname; do printf '#!/bin/sh\necho "$TEST_NAME"\n' >"$T/bin/$command"; done
chmod +x "$T/bin/"*
on_mac_of() { local TEST_NAME=$1; shift; export TEST_NAME; PATH="$T/bin:$PATH" "$@"; }
on_mac_of quillfeather refuses "the user's name or the Mac's" "note.txt: a name from this Mac, quillfeather" note quillfeather
for name in max player session Bridget; do
  output=$(on_mac_of "$name" Scripts/release-check.sh "$GOOD" 2>&1) || { printf 'FAIL a user called %s:\n%s\n' "$name" "$output"; exit 1; }
done
echo "ok   accepts the app for users called max, player, session and Bridget"
refuses "an email address in Info.plist" "Info.plist: an email address" \
  plutil -insert Author -string someone@example.com "$APP/Contents/Info.plist"
refuses "a link into a home folder" "Resources/link: a home folder" ln -s /Users/somebody/file "$RESOURCES/link"
refuses "an extended attribute" "extended attribute on Contents/Resources/LICENSE.txt: com.example.note" \
  xattr -w com.example.note hello "$RESOURCES/LICENSE.txt"

# Contents
refuses "an app without its license" "LICENSE.txt is missing" rm "$RESOURCES/LICENSE.txt"
refuses "an app without the third-party notices" "ThirdPartyNotices.txt is missing" rm "$RESOURCES/ThirdPartyNotices.txt"
refuses "third-party notices with a license cut short" "ThirdPartyNotices.txt is missing or lacks" \
  sed -i '' '$d' "$RESOURCES/ThirdPartyNotices.txt"
# The name the check looks for has to be the one the app uses.
grep -q '"NOTCHED_SELFTEST"' App/Debug/TestHost.swift || { echo "FAIL the self-test's variable has a new name; update release-check.sh"; exit 1; }
refuses "self-test code" "notched-agent contains self-test code" plant NOTCHED_SELFTEST

# Disk images. hdiutil spends most of its time waiting, so they are made and checked side by side.
# image <name> <command run in the folder the image is made from>...
image() {
  local folder="$T/$1"; shift
  mkdir "$folder"
  ditto "$GOOD" "$folder/Notched.app"
  ln -s /Applications "$folder/Applications"
  (cd "$folder" && "$@")
  hdiutil create -quiet -volname Notched -srcfolder "$folder" -fs HFS+ -format UDRO "$folder.dmg"
}
good_image() {
  image good true
  Scripts/release-check.sh "$T/good.dmg" >/dev/null || { echo "FAIL a good disk image must pass"; exit 1; }
  echo "ok   accepts a good disk image"
}
refuses_image() {
  local name=$1 what=$2 complaint=$3; shift 3
  image "$name" "$@"
  expect "$what" "$complaint" "$T/$name.dmg"
}
jobs=()
good_image >"$T/1.log" 2>&1 & jobs+=($!)
refuses_image stray "a stray file in the disk image" "the disk image also contains .notes" touch .notes >"$T/2.log" 2>&1 & jobs+=($!)
refuses_image link "a link to somewhere else" "the disk image has no link to /Applications" ln -sfh /usr Applications >"$T/3.log" 2>&1 & jobs+=($!)
refuses_image empty "a disk image without the app" "the disk image has no Notched.app" rm -rf Notched.app >"$T/4.log" 2>&1 & jobs+=($!)
failed=0
for job in "${jobs[@]}"; do wait "$job" || failed=1; done
cat "$T"/[1-4].log
[[ $failed -eq 0 ]] || exit 1

echo "release-check: refuses everything it should"
