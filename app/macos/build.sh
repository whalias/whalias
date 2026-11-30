#!/bin/sh
# Build an unsandboxed arm64 Whalias.app for macOS 26.
# This script does not install the app, copy it to /Applications, start it,
# talk to Docker, or call launchctl.
#
# Package hook: before a release build, put wireguard-go and wg in
# WireGuard/payload/. See WireGuard/payload/HOOK. The license texts are copied
# from that directory when present, and otherwise from host/macos/licenses/.
# The binaries are copied into the bundle only when both are there.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin
export PATH
LC_ALL=C
export LC_ALL

ROOT=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
REPO=$(CDPATH= cd -- "$ROOT/../.." && pwd)
OUT=${1:-"$ROOT/.build/Whalias.app"}
WORK=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-app-build.XXXXXX")
trap '/bin/rm -rf "$WORK"' EXIT
PLIST="$REPO/host/macos/dev.whalias.tunnel.plist"
HELPER="$REPO/host/macos/helper.sh"
LOGO="$REPO/docs/logo.svg"

die() {
	printf '%s\n' "$*" >&2
	exit 1
}

make_icon() {
	dest=$1
	logo=$LOGO
	iconset="$WORK/AppIcon.iconset"
	# librsvg paints the 64x64 viewBox onto each square. The drawing stays
	# centered, the background stays transparent, and the whale fills the
	# icon. A Quick Look thumbnail is a white page with the logo in the
	# corner, so this script does not ask for one.
	/bin/mkdir -p "$iconset"
	for spec in 16 32 128 256 512; do
		rsvg-convert -w "$spec" -h "$spec" -a -b none -o "$iconset/icon_${spec}x${spec}.png" "$logo"
		double=$((spec * 2))
		rsvg-convert -w "$double" -h "$double" -a -b none -o "$iconset/icon_${spec}x${spec}@2x.png" "$logo"
	done
	/usr/bin/iconutil -c icns "$iconset" -o "$dest/AppIcon.icns"
	# 72 pixels is the artwork shown at 18 points. The view scales it down.
	rsvg-convert -w 72 -h 72 -a -b none -o "$dest/MenuBar.png" "$logo"
}

case "$OUT" in
/Applications/* | /usr/local/* | /Library/* | /etc/* | /var/*)
	die "Refusing to write the app under $OUT."
	;;
esac

[ -f "$PLIST" ] || die "Missing $PLIST"
[ -f "$HELPER" ] || die "Missing $HELPER"
[ -f "$LOGO" ] || die "Missing $LOGO"
command -v rsvg-convert >/dev/null 2>&1 || die "rsvg-convert is required to draw the app icon (brew install librsvg)."
/usr/bin/plutil -lint -s "$PLIST" || die "The tunnel plist does not lint."

label=$(/usr/bin/plutil -extract Label raw -o - "$PLIST")
keep=$(/usr/bin/plutil -extract KeepAlive raw -o - "$PLIST")
abandon=$(/usr/bin/plutil -extract AbandonProcessGroup raw -o - "$PLIST")
assoc=$(/usr/bin/plutil -extract AssociatedBundleIdentifiers.0 raw -o - "$PLIST")
[ "$label" = "dev.whalias.tunnel" ] || die "Unexpected launchd label: $label"
case "$keep" in
false | 0) ;;
*) die "KeepAlive must stay false (got $keep)." ;;
esac
case "$abandon" in
false | 0) ;;
*) die "AbandonProcessGroup must stay false (got $abandon)." ;;
esac
[ "$assoc" = "dev.whalias.app" ] || die "AssociatedBundleIdentifiers must be dev.whalias.app."

# The bundle copies the helper and plist unchanged.
/usr/bin/grep -q 'nginx' "$HELPER" && die "helper.sh mentions nginx."
/usr/bin/grep -q '8443' "$ROOT/scripts/bootstrap.sh" && die "bootstrap.sh publishes 8443."
/usr/bin/grep -q -- '--internal' "$ROOT/scripts/bootstrap.sh" && die "bootstrap.sh uses --internal."
/usr/bin/grep -q 'docker push' "$ROOT/scripts/bootstrap.sh" && die "bootstrap.sh pushes an image."
/usr/bin/grep -q 'desktop-linux' "$ROOT/scripts/bootstrap.sh" && die "bootstrap.sh inspects desktop-linux."
/usr/bin/grep -q '/Applications/Docker.app' "$ROOT/scripts/bootstrap.sh" && die "bootstrap.sh looks for Docker.app."
/usr/bin/grep -E -q '(^|[^[:alnum:]_])(kill|killall|pkill)([^[:alnum:]_]|$)' "$ROOT/scripts/bootstrap.sh" && die "bootstrap.sh signals a process."

printf '%s\n' "STATUS: arm64 Whalias.app build, expected 3 minutes, started $(/bin/date '+%H:%M:%S')"

export MACOSX_DEPLOYMENT_TARGET=26.0
(
	cd "$ROOT"
	/usr/bin/xcrun swift build -c release --arch arm64 --product Whalias \
		--build-path "$WORK/swift" \
		-Xswiftc -target -Xswiftc arm64-apple-macos26.0
)

GOCACHE=${GOCACHE:-"$WORK/gocache"}
export GOCACHE
GOMODCACHE=${GOMODCACHE:-"$HOME/go/pkg/mod"}
export GOMODCACHE
(
	cd "$REPO"
	CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -o "$WORK/whalias" ./cmd/whalias-host
)

STAGE="$WORK/Whalias.app"
/bin/mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources/wireguard"
/bin/cp "$WORK/swift/release/Whalias" "$STAGE/Contents/MacOS/Whalias"
/bin/cp "$ROOT/Support/Info.plist" "$STAGE/Contents/Info.plist"
/bin/cp "$ROOT/scripts/bootstrap.sh" "$STAGE/Contents/Resources/bootstrap.sh"
/bin/chmod 755 "$STAGE/Contents/Resources/bootstrap.sh"
/bin/cp "$HELPER" "$STAGE/Contents/Resources/helper.sh"
/bin/cp "$PLIST" "$STAGE/Contents/Resources/dev.whalias.tunnel.plist"
/usr/bin/cmp -s "$HELPER" "$STAGE/Contents/Resources/helper.sh" || die "The bundled helper.sh differs from host/macos."
/usr/bin/cmp -s "$PLIST" "$STAGE/Contents/Resources/dev.whalias.tunnel.plist" || die "The bundled plist differs from host/macos."
/bin/cp "$WORK/whalias" "$STAGE/Contents/Resources/whalias"
/bin/chmod 755 "$STAGE/Contents/MacOS/Whalias" "$STAGE/Contents/Resources/whalias"

PAYLOAD="$ROOT/WireGuard/payload"
if [ -f "$PAYLOAD/wireguard-go" ] && [ -f "$PAYLOAD/wg" ]; then
	/bin/cp "$PAYLOAD/wireguard-go" "$PAYLOAD/wg" "$STAGE/Contents/Resources/wireguard/"
	/bin/chmod 755 "$STAGE/Contents/Resources/wireguard/wireguard-go" "$STAGE/Contents/Resources/wireguard/wg"
	LICENSES="$REPO/host/macos/licenses"
	for lic in wireguard-go.LICENSE wireguard-tools.COPYING wireguard-tools.MIT; do
		if [ -f "$PAYLOAD/$lic" ]; then
			/bin/cp "$PAYLOAD/$lic" "$STAGE/Contents/Resources/wireguard/$lic"
		elif [ -f "$LICENSES/$lic" ]; then
			/bin/cp "$LICENSES/$lic" "$STAGE/Contents/Resources/wireguard/$lic"
		else
			die "Missing $lic. Put it in WireGuard/payload or host/macos/licenses."
		fi
	done
fi

make_icon "$STAGE/Contents/Resources"
/bin/mkdir -p "$(dirname "$OUT")"
/bin/rm -rf "$OUT"
/bin/mv "$STAGE" "$OUT"

BIN="$OUT/Contents/MacOS/Whalias"
arch=$(/usr/bin/lipo -archs "$BIN")
[ "$arch" = "arm64" ] || die "The app architecture is $arch, want arm64."
minos=$(/usr/bin/xcrun vtool -show-build "$BIN" | /usr/bin/awk '/minos/ { print $2; exit }')
case "$minos" in
26 | 26.*) ;;
*) die "The deployment target is ${minos:-unknown}, want macOS 26." ;;
esac
if /usr/bin/codesign -d --entitlements :- "$BIN" 2>/dev/null | /usr/bin/grep -q 'app-sandbox'; then
	die "The app is sandboxed."
fi
printf '%s\n' "Built $OUT (arm64, macOS $minos, unsandboxed). Nothing was installed."
