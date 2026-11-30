#!/bin/sh
# Build Whalias.app and an unsigned disk image beside it.
# Installs nothing. The image contains the app and a link to /Applications.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin
export PATH
LC_ALL=C
export LC_ALL

root=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
app="$root/.build/Whalias.app"
/bin/sh "$root/build.sh" "$app"

version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")
case "$version" in
'' | *[!0-9.]*) printf 'bad app version %s\n' "$version" >&2; exit 1 ;;
esac

stage=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-dmg.XXXXXX")
trap '/bin/rm -rf "$stage"' EXIT
/bin/cp -R "$app" "$stage/Whalias.app"
/bin/ln -s /Applications "$stage/Applications"

out="$root/.build/Whalias-${version}-arm64.dmg"
/bin/rm -f "$out"
/usr/bin/hdiutil create -volname Whalias -srcfolder "$stage" -ov -format UDZO "$out"
printf '%s\n' "Built $out"
