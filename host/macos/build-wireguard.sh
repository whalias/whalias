#!/bin/sh
# Build the pinned arm64 wireguard-go and wg into app/macos/WireGuard/payload/.
# Installs nothing and does not change the helper's search order.
set -eu
PATH=/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin
export PATH
LC_ALL=C
export LC_ALL

here=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
repo=$(CDPATH= cd -- "$here/../.." && pwd)
payload="$repo/app/macos/WireGuard/payload"
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/whalias-wgbuild.XXXXXX")
trap '/bin/rm -rf "$work"' EXIT

GO_COMMIT=f333402bd9cbe0f3eeb02507bd14e23d7d639280
WG_COMMIT=49ce333da02056ae7b22ee2aeb6afe8aaed79b19

/usr/bin/git clone https://git.zx2c4.com/wireguard-go "$work/wireguard-go"
/usr/bin/git -C "$work/wireguard-go" checkout --detach "$GO_COMMIT"
got=$(/usr/bin/git -C "$work/wireguard-go" rev-parse HEAD)
[ "$got" = "$GO_COMMIT" ]
(
	cd "$work/wireguard-go"
	CGO_ENABLED=0 GOOS=darwin GOARCH=arm64 go build -trimpath -o "$work/wireguard-go.bin" .
)

/usr/bin/git clone https://git.zx2c4.com/wireguard-tools "$work/wireguard-tools"
/usr/bin/git -C "$work/wireguard-tools" checkout --detach "$WG_COMMIT"
got=$(/usr/bin/git -C "$work/wireguard-tools" rev-parse HEAD)
[ "$got" = "$WG_COMMIT" ]
/usr/bin/make -C "$work/wireguard-tools/src"

/bin/cp "$work/wireguard-go.bin" "$payload/wireguard-go"
/bin/cp "$work/wireguard-tools/src/wg" "$payload/wg"
/bin/chmod 755 "$payload/wireguard-go" "$payload/wg"

goarch=$(/usr/bin/lipo -archs "$payload/wireguard-go")
wgarch=$(/usr/bin/lipo -archs "$payload/wg")
[ "$goarch" = arm64 ]
[ "$wgarch" = arm64 ]
gover=$("$payload/wireguard-go" --version | /usr/bin/head -n 1)
wgver=$("$payload/wg" --version | /usr/bin/head -n 1)
printf '%s\n' "$gover" "$wgver"
case "$gover" in
*"wireguard-go v0.0.20250522"*) ;;
*) printf 'unexpected wireguard-go version: %s\n' "$gover" >&2; exit 1 ;;
esac
case "$wgver" in
"wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/") ;;
*) printf 'unexpected wg version: %s\n' "$wgver" >&2; exit 1 ;;
esac
printf '%s\n' "Built $payload/wireguard-go and $payload/wg (arm64)."
