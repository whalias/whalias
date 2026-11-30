# WireGuard pins

The macOS app copies `wireguard-go` and `wg` built from these tags into `/usr/local/libexec/whalias`. `build-wireguard.sh` builds the arm64 pair and writes it to `app/macos/WireGuard/payload/`. The helper's snapshot floors are the dates below.

| Tool | Tag | Commit | Snapshot floor |
| --- | --- | --- | --- |
| wireguard-go | `0.0.20250522` | `f333402bd9cbe0f3eeb02507bd14e23d7d639280` | `20250522` |
| wireguard-tools (`wg`) | `v1.0.20260223` | `49ce333da02056ae7b22ee2aeb6afe8aaed79b19` | `20260223` |

Confirmed from `https://git.zx2c4.com` on 25 November 2026 with `git ls-remote`:

- `refs/tags/0.0.20250522^{}` is `f333402bd9cbe0f3eeb02507bd14e23d7d639280`. The tag object is `90f39c9a9b1a63c360a5b7d69e26a5089fc4af1a`.
- `refs/tags/v1.0.20260223^{}` is `49ce333da02056ae7b22ee2aeb6afe8aaed79b19`. The tag object is `14017be296394e087b66662649c6374629a91580`.

`version.go` at the wireguard-go commit sets `Version` to `0.0.20250522`, and `--version` prints `wireguard-go v0.0.20250522` on its first line. `src/version.h` at the wireguard-tools commit sets `WIREGUARD_TOOLS_VERSION` to `1.0.20260223`, and `wg --version` prints `wireguard-tools v1.0.20260223 - https://git.zx2c4.com/wireguard-tools/`.

## Licenses

- `licenses/wireguard-go.LICENSE` is the upstream `LICENSE` file at the wireguard-go commit, unmodified.
- `licenses/wireguard-tools.COPYING` is the upstream `COPYING` file at the wireguard-tools commit, unmodified. It is the GPL-2.0 text.
- `licenses/wireguard-tools.MIT` is the MIT option used for the bundled `wg`. Upstream does not ship a separate MIT file. `src/wg.c` and the other `wg` sources carry `SPDX-License-Identifier: GPL-2.0 OR MIT` and `Copyright (C) 2015-2020 Jason A. Donenfeld <Jason@zx2c4.com>. All Rights Reserved.` The permission text is the same wording as `licenses/wireguard-go.LICENSE`. The README at this tag says the project is released under GPLv2. Whalias distributes `wg` under the MIT option named by the SPDX header.
