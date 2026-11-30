# Third-party acknowledgments

Whalias is licensed under the [Apache License 2.0](LICENSE.txt).

## WireGuard

The macOS tunnel uses [wireguard-go](https://git.zx2c4.com/wireguard-go/) and `wg` from [wireguard-tools](https://git.zx2c4.com/wireguard-tools/). The app bundles the arm64 binaries built from the pinned commits. `host/macos/build-wireguard.sh` writes them to `app/macos/WireGuard/payload/`, and the app build copies them into Whalias.app. First launch installs that pair in `/usr/local/libexec/whalias`. The helper uses the first pair that runs and meets the snapshot floor: `/opt/homebrew/bin`, then `/usr/local/bin`, then those libexec copies.

- wireguard-go is licensed under the MIT license.
- wireguard-tools is licensed under GPL-2.0 OR MIT. Whalias uses `wg` under the MIT option.

Their license texts are in [`host/macos/licenses/`](host/macos/licenses/): `wireguard-go.LICENSE`, `wireguard-tools.COPYING` (GPL-2.0), and `wireguard-tools.MIT`. The upstream tags and commits are listed in [`host/macos/WIREGRD-PINS.md`](host/macos/WIREGRD-PINS.md).

## Go modules

The Go modules that Whalias depends on are listed in [`go.mod`](go.mod). Each module keeps its own license.
