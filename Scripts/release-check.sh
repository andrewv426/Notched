#!/bin/bash
# Says whether an app or disk image is safe to give to strangers. Lists every problem it finds and
# exits 1 if there is one. It only reads; a disk image is mounted out of sight and detached again.
# Usage: Scripts/release-check.sh <Notched.app | Notched-<version>.dmg>
#
# Refused: a Mach-O with entitlements that weaken it, without the hardened runtime, for anything but
# arm64, or signed with an identity (only ad-hoc: a certificate names its owner); a broken signature;
# the building Mac's user, home folder or host names, any other home folder or email address; missing
# or outdated license files; self-test code; anything in the image besides the app and the
# Applications link. Scripts/release-check-test.sh proves that each of these fails.
set -euo pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd)
[[ $# -eq 1 && -e $1 ]] || { echo "usage: $0 <Notched.app | Notched-<version>.dmg>" >&2; exit 2; }
TARGET=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")

problems=0
unsafe() { echo "UNSAFE $1" >&2; problems=$((problems + 1)); }

# The signature of one file or bundle: ad-hoc and hardened, with no identity behind it.
signature() {
  local info; info=$(codesign -d --verbose=4 "$1" 2>&1) || { echo "is not signed"; return; }
  grep -qx 'Signature=adhoc' <<<"$info" \
    || echo "is signed by an identity: $(sed -n 's/^Authority=//p' <<<"$info" | head -1)"
  grep -qE '^CodeDirectory .*flags=[^ ]*runtime' <<<"$info" || echo "lacks the hardened runtime"
}

# Prints "<path>: <what it names>" for anything under $1 that points at a person or their Mac: in file
# names, symlinks and contents, as UTF-8 or UTF-16. The other arguments are the names to look for, as
# whole words.
personal_data() {
  perl -MFile::Find -e '
    use strict; use warnings;
    my ($root, @names) = @ARGV;
    my $name = join "|", map quotemeta, @names;
    my %looks_like = (
      "a name from this Mac" => qr/(?<![A-Za-z0-9])(?:$name)(?![A-Za-z0-9])/i,
      "a home folder"        => qr{/Users/(?!Shared\b)[A-Za-z0-9._-]+},
      "an email address"     => qr/[A-Za-z0-9._%+-]{2,}\@(?:[A-Za-z0-9-]{2,}\.)+[a-z]{2,}/,
    );
    find({ no_chdir => 1, wanted => sub {
      my $path = $_ eq $root ? "." : substr $_, length($root) + 1;
      my $data = $path;
      if (-l $_) { $data .= "\n" . readlink $_ }
      elsif (-f $_) {
        open my $file, "<:raw", $_ or die "cannot read $_: $!\n";
        local $/;
        $data .= "\n" . (<$file> // "");
      }
      my @wide = $data =~ /((?:[\x20-\x7e]\0){6,}[\x20-\x7e]?)/g;
      tr/\0//d for @wide;
      for my $text ($data, @wide) {
        for my $what (sort keys %looks_like) {
          print "$path: $what, $&\n" if $text =~ $looks_like{$what};
        }
      }
    } }, $root);
  ' "$@" | sort -u
}

check_app() {
  local app=$1 file shown line key
  codesign --verify --deep --strict "$app" 2>/dev/null || unsafe "the signature of $(basename "$app") is not valid"

  # Found by content, so a library left in the wrong place is not missed.
  local binaries=0
  while IFS= read -r -d '' file; do
    [[ $(file -b "$file") == Mach-O* ]] || continue
    binaries=$((binaries + 1))
    shown=${file#"$app"/}
    while IFS= read -r line; do unsafe "$shown $line"; done < <(signature "$file")
    [[ $(lipo -archs "$file") == arm64 ]] || unsafe "$shown is built for $(lipo -archs "$file"), not arm64 alone"
    # Xcode gives a command-line tool its own bundle identifier as an entitlement, which grants nothing.
    while IFS= read -r key; do unsafe "$shown has the entitlement $key"; done < <(
      codesign -d --entitlements - --xml "$file" 2>/dev/null \
        | perl -ne 'print "$1\n" while /<key>([^<]+)/g' | grep -vx com.apple.application-identifier)
    if grep -qaE 'NOTCHED_SELFTEST|SelfTest' "$file"; then unsafe "$shown contains self-test code"; fi
  done < <(find "$app" -type f -print0)
  [[ $binaries -gt 0 ]] || unsafe "there is no program in $(basename "$app")"

  local resources=$app/Contents/Resources
  cmp -s "$REPO/LICENSE" "$resources/LICENSE.txt" || unsafe "Resources/LICENSE.txt is missing or is not LICENSE"
  for file in Vendor/MediaRemoteAdapter/LICENSE Vendor/AgentLogos/LICENSE; do
    [[ $(cat "$resources/ThirdPartyNotices.txt" 2>/dev/null) == *"$(cat "$REPO/$file")"* ]] \
      || unsafe "Resources/ThirdPartyNotices.txt is missing or lacks $file"
  done
}

# Everything under $1, the disk image's own hidden files included.
check_personal_data() {
  local root=$1 line found attributes
  # Assigned first, so a scan that breaks off stops the check instead of finding nothing.
  found=$(personal_data "$root" "${names[@]}")
  attributes=$(xattr -rs "$root")
  while IFS= read -r line; do
    # LICENSE.txt names the author on purpose. check_app has compared it with LICENSE already.
    [[ -z $line || $line == *Contents/Resources/LICENSE.txt:* ]] || unsafe "$line"
  done <<<"$found"
  # Extended attributes survive copying into an image. macOS itself adds the two allowed here.
  while IFS= read -r line; do
    [[ -z $line || $line =~ :\ com\.apple\.(provenance|quarantine)$ ]] || unsafe "extended attribute on ${line#"$root"/}"
  done <<<"$attributes"
}

# The app is full of ordinary words, and on another Mac the user may be called "player" or "max". A
# name that is short, or that the app's own source uses, is only looked for as part of a home folder.
names=("$HOME" "$REPO")
SOURCES=("$REPO/App" "$REPO/Agent" "$REPO/Shared" "$REPO/Packages/NotchedKit/Sources" "$REPO/Vendor" "$REPO/Scripts/agent-hooks.sh")
for name in "$(id -un)" "$(id -F)" "$(hostname -s)" "$(scutil --get LocalHostName 2>/dev/null)" "$(scutil --get ComputerName 2>/dev/null)"; do
  if [[ ${#name} -ge 6 ]] && ! grep -rqiF -- "$name" "${SOURCES[@]}"; then
    names+=("$name")
  elif [[ -n $name ]]; then
    echo "note: \"$name\" is too ordinary a name to look for on its own"
  fi
done

case "$TARGET" in
  *.app)
    check_app "$TARGET"
    check_personal_data "$TARGET"
    ;;
  *.dmg)
    # An image needs no signature of its own, and must not carry a certificate.
    if codesign -d "$TARGET" 2>/dev/null; then
      while IFS= read -r line; do unsafe "the disk image $line"; done < <(signature "$TARGET" | grep identity)
    fi
    MOUNT=$(cd "$(mktemp -d)" && pwd -P)
    trap 'hdiutil detach -quiet "$MOUNT" 2>/dev/null || true; rmdir "$MOUNT" 2>/dev/null || true' EXIT
    hdiutil attach -quiet -nobrowse -noautoopen -readonly -mountpoint "$MOUNT" "$TARGET"
    while IFS= read -r entry; do
      case "$entry" in
        Notched.app | Applications) ;;
        *) unsafe "the disk image also contains $entry" ;;
      esac
    done < <(ls -A "$MOUNT")
    [[ $(readlink "$MOUNT/Applications") == /Applications ]] || unsafe "the disk image has no link to /Applications"
    if [[ -d $MOUNT/Notched.app ]]; then check_app "$MOUNT/Notched.app"; else unsafe "the disk image has no Notched.app"; fi
    check_personal_data "$MOUNT"
    ;;
  *) echo "not an app or a disk image: $1" >&2; exit 2 ;;
esac

if [[ $problems -gt 0 ]]; then
  echo "release-check: $problems problem(s) in $(basename "$TARGET"); do not ship it" >&2
  exit 1
fi
echo "release-check: $(basename "$TARGET") is safe to ship"
