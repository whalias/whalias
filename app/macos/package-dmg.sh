#!/bin/sh
# Build Whalias.app and an unsigned disk image beside it.
# Installs nothing. The image shows Whalias.app, a link to /Applications,
# and an arrow between them.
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

# Window size in points. The picture is twice that, at 144 dpi, so a Retina
# screen shows it sharp. Icon positions are the center of each icon.
win_w=640
win_h=420
icon=128
app_x=180
app_y=200
drop_x=460
drop_y=200

work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-dmg.XXXXXX")
mount=""
attached=0
cleanup() {
	if [ "$attached" = 1 ]; then
		/usr/bin/hdiutil detach "$mount" >/dev/null 2>&1 || true
	fi
	/bin/rm -rf "$work"
}
trap cleanup EXIT

# Finder and Spotlight can take a volume this script just attached, even when
# nothing was mounted before the build. Retry, then force the one we own.
detach_volume() {
	target=$1
	force=$2
	try=0
	while [ "$try" -lt 8 ]; do
		if /usr/bin/hdiutil detach "$target" >/dev/null 2>&1; then
			return 0
		fi
		try=$((try + 1))
		/bin/sleep 1
	done
	if [ "$force" = 1 ]; then
		/usr/bin/hdiutil detach -force "$target" >/dev/null
	else
		/usr/bin/hdiutil detach "$target" >/dev/null
	fi
}

if [ -d /Volumes/Whalias ]; then
	detach_volume /Volumes/Whalias 0
fi

rsvg-convert -w $((win_w * 2)) -h $((win_h * 2)) -o "$work/background.png" "$root/dmg/background.svg"
/usr/bin/sips -s dpiWidth 144 -s dpiHeight 144 "$work/background.png" >/dev/null

kb=$(/usr/bin/du -sk "$app" | /usr/bin/awk '{print $1}')
mb=$((kb / 1024 + 32))
rw="$work/whalias-rw.dmg"
/usr/bin/hdiutil create -size "${mb}m" -fs HFS+ -volname Whalias "$rw" >/dev/null

mount=/Volumes/Whalias
/usr/bin/hdiutil attach -readwrite -noverify -noautoopen -nobrowse -mountpoint "$mount" "$rw" >/dev/null
attached=1

/usr/bin/ditto "$app" "$mount/Whalias.app"
/bin/ln -s /Applications "$mount/Applications"
/bin/cp "$work/background.png" "$mount/.background.png"
/usr/bin/chflags hidden "$mount/.background.png"

py="$root/.build/dmg-py"
if ! "$py/bin/python" -c 'import ds_store, biplist, mac_alias' >/dev/null 2>&1; then
	/usr/bin/python3 -m venv "$py"
	"$py/bin/pip" install 'ds_store==1.3.1' biplist mac_alias
fi
"$py/bin/python" "$root/dmg/layout.py" \
	"$mount/.DS_Store" Whalias .background.png \
	"$win_w" "$win_h" "$icon" \
	"$app_x" "$app_y" "$drop_x" "$drop_y"
/bin/sync

detach_volume "$mount" 1
attached=0

out="$root/.build/Whalias-${version}-arm64.dmg"
/bin/rm -f "$out"
/usr/bin/hdiutil convert "$rw" -format UDZO -imagekey zlib-level=9 -o "$out" >/dev/null
printf '%s\n' "Built $out"
