# macOS release checklist

Follow this from the current tree to a macOS release other people can install. The product shape is [host-app.md](host-app.md) and [WHALIAS-DESIGN.md](../WHALIAS-DESIGN.md) section 14. The checked lists were last compared with the tree on 2 December 2026, at `v0.1.3`. Section 7 has not been run against that release.

Signing is out of this list. No Apple Developer Program, no Developer ID, no notarization, no Mac App Store. Those cost $99 a year and can wait. The release is an unsigned DMG on a GitHub release, and a Homebrew cask. A person who downloads the DMG allows it from System Settings, Privacy & Security, or runs `sudo xattr -dr com.apple.quarantine /Applications/Whalias.app` on the copy in Applications when that pane does not offer Open Anyway.

The app in `app/macos/` and the helper in `host/macos/` are the release. The old `scripts/macos/` install is deleted.

## Already done

<details>
<summary>Verified in the code. Expand for the list.</summary>

Controller

- [x] The controller container answers DNS, holds the CA, terminates HTTPS when the probe says so, and DNATs to the container's current bridge address.
- [x] `whalias ls --json` exports `url` as `https://<name>` with no port and `certificate` as `container` or `whalias`, and omits both when the probe has no target. There is no `http://` URL.
- [x] The CA is a self-signed root, name-constrained to `wha.internal`. The private key stays in the `whalias-data` volume.
- [x] OrbStack spikes 26–29 passed.

Helper

- [x] `host/macos/helper.sh` owns the `utun` and the route `10.254.253.0/24`. When the controller stops, it closes the tunnel and keeps running. It opens the tunnel again when the controller is back.
- [x] The tunnel counts as up only when `route -n get -net 10.254.253.0/24` is that subnet on a `utun`. A cloned host route for `10.254.253.1` has no mask and is not that route. The app uses the same lookup. This shipped in `0.1.2`.
- [x] At start it uses the first WireGuard pair that runs and meets the shipped snapshot floors: `/opt/homebrew/bin/`, then `/usr/local/bin/`, then `/usr/local/libexec/whalias/`. It does not search `PATH`. The libexec copies must be root-owned.
- [x] The app, running as the user, reads the current `docker` context and records its socket in `/var/lib/whalias/docker.host`. The helper talks to that socket with `curl`. It does not open Docker.app and it does not inspect a context.
- [x] `dev.whalias.tunnel.plist` has `KeepAlive` false, `AbandonProcessGroup` false, and `AssociatedBundleIdentifiers` set to `dev.whalias.app`. `app/macos/build.sh` refuses to build if any of these change.
- [x] The app asks the running helper to start, stop, or restart the tunnel through `/var/run/whalias/ctrl`. An administrator password is only for starting the launchd job when it is not running, not answering, or older than the app's helper.
- [x] On each start, including boot, if `app.path` is missing or untrusted, or the recorded Whalias.app is gone, the helper runs uninstall and then removes itself. A lookup macOS refuses is not treated as gone.

App

- [x] Unsandboxed arm64 app for macOS 26: Dock icon, window, and menu-bar icon. Closing the window hides it. Quit and Command-Q hide it to the menu bar and leave names working. Shutdown Whalias removes the controller and quits.
- [x] First launch is the whole setup. One administrator prompt covers the host changes (`app/macos/scripts/bootstrap.sh bootstrap`), and macOS then shows its own prompt to trust the certificate:
  - [x] Find Docker. If it is missing or not running, stop and say so.
  - [x] Write `/etc/whalias/config.env`.
  - [x] Install the helper, the LaunchDaemon, and `/etc/resolver/wha.internal`. Copy the WireGuard pair when the bundle has one.
  - [x] Pull `docker.io/whalias/whalias` at the digest in `ReleaseImage.digest`, or build from the chosen folder.
  - [x] Create the `whalias` bridge and the `whalias-data` volume, and start the `whalias` controller. Leave the person's other containers alone.
  - [x] Add the public CA to the System keychain. Leave the private key in the volume.
  - [x] Start `dev.whalias.tunnel`.
  - [x] Install `/usr/local/bin/whalias`.
- [x] The window shows Docker, the controller, the tunnel, name lookups, and the names. Open appears only when the probe has a target. There is no `whalias doctor`.
- [x] The window can restart the tunnel, and start, stop, restart, recreate, or (local build) rebuild the controller.
- [x] The window can turn the hosts-file fallback on and off. It stays off until the person turns it on. It writes the current names once, and the site says to turn it off and on after adding containers.
- [x] The window can trust the CA again or remove it and its trust setting. Remove leaves `/etc/whalias/ca.untrusted`, and Repair does not trust the CA again while it is there.
- [x] A later launch starts the controller without a password and runs Repair only when a piece is missing, the installed helper differs from the app's, or `/usr/local/bin/whalias` differs from the copy in the app.
- [x] Start at login is on after first launch and can be turned off in Settings.
- [x] `whalias ls`, `whalias open`, `whalias ca`, and `whalias uninstall` are the commands. `whalias ca` prints the public certificate at `/etc/whalias/ca.pem`.

Uninstall

- [x] Uninstall in the window runs the app's bundled `whalias uninstall`, so the window and the command run the same cleanup.
- [x] That cleanup removes the route, the `utun`, the CA trust and certificate, the `/etc/hosts` block, the resolver file, `/etc/whalias`, `/var/lib/whalias` with the key directory, `/var/run/whalias`, `/var/log/whalias`, `/usr/local/bin/whalias`, the LaunchDaemon, and the libexec files, then boots out the job.
- [x] When Docker answers, it also removes the labelled `whalias` controller, the `whalias` bridge, and the `whalias-data` volume. Other containers are disconnected from the bridge and keep running.
- [x] When Docker does not answer, those three objects stay and `whalias uninstall` prints that.
- [x] Dragging the app to the Trash does not run cleanup. The helper's next start does. `site/install.html` says leftovers sit until the next boot, and that a boot with Docker down leaves the controller behind.

Packaging and docs

- [x] `app/macos/build.sh` builds Whalias.app with the host command, the helper, the plist, `bootstrap.sh`, and the icon. It checks arm64, macOS 26, and no sandbox.
- [x] The WireGuard tags, commits, and snapshot floors are in `host/macos/WIREGRD-PINS.md`. The upstream license texts are in `host/macos/licenses/`.
- [x] Firefox is documented as its own certificate store in `site/install.html`. It is not a release blocker.

</details>

## 1. Controller

- [x] Release stable addresses whose container has been gone for 180 days (`address.ReleaseAfter`, fixed, not a setting), and give a new identity the longest-gone address when the block is full. `Book.Release` runs on every reconcile in `cmd/whalias/main.go`, with tests in `internal/address/address_test.go`.
- [x] Set the controller version at build time. The `Dockerfile` passes `-ldflags "-X main.version=${VERSION}"`. `VERSION` defaults to `dev`. `release.sh` passes `--build-arg VERSION` for the version it is publishing.
- [x] `docker.io/whalias/whalias:0.1.3` is the current image, built for `linux/arm64`. Digest `sha256:24c75324f61ad156f278e8bbc2841196cca6df58f365161ec79592876066d305`. Tags `v0.1.0` through `v0.1.3` are published. `0.1.0` was the first.

## 2. Helper

- [x] Build `wireguard-go` and `wg` for arm64 from the commits in `host/macos/WIREGRD-PINS.md` and put them in `app/macos/WireGuard/payload/`. `host/macos/build-wireguard.sh` does that. Both report the pinned versions.
- [x] Ship the license texts with the binaries. `app/macos/build.sh` copies each license from `WireGuard/payload/` when it is there, and otherwise from `host/macos/licenses/`.
- [x] Remove only the labelled controller and an ordinary bridge in the helper's boot-time uninstall. `engine_remove_whalias` in `host/macos/helper.sh` deletes a container only when `dev.whalias.role` is `controller`, and a network only when its driver is `bridge` and it is not internal. Covered by `host/macos/wgselect_test.sh`.

## 3. App

- [x] Pin the release digest in `ReleaseImage.digest` in `app/macos/Sources/Whalias/Paths.swift`. It is `sha256:24c75324f61ad156f278e8bbc2841196cca6df58f365161ec79592876066d305`, the digest of `docker.io/whalias/whalias:0.1.3`. Docker Hub is the default install choice.
- [x] Make Docker Hub the default choice once a real digest is set. While `ReleaseImage.digest` is the all-zero placeholder, Docker Hub stays disabled and a first launch selects the local folder. A real digest leaves Docker Hub selected, and Install no longer requires a local folder.
- [x] Show `AppModel.status` in the window. Repair, Uninstall, and the CA buttons put their result there, including "Docker did not answer…". A refresh no longer replaces that line with the name-list error.
- [x] The window does not start, stop, or restart the person's containers. `docs/host-app.md` no longer says it does. The names list can copy and open a name.
- [x] A later launch may open `/Applications/Docker.app`, or `/Applications/OrbStack.app` when the recorded socket path contains `orbstack`, to start an engine that is not running. The app still finds Docker through the user's `docker` client. `docs/host-app.md` says so.
- [x] The first-launch choices say Docker Hub is recommended for regular use, and a folder on this Mac is for developing a Whalias image built on this Mac and is not normally needed.
- [x] The name list groups containers from the same Compose project on one card. A container with no Compose name is its own card.

## 4. Uninstall

- [x] The window says when Docker did not answer. `whalias uninstall` prints it, and the window shows `AppModel.status`.
- [x] Turn off Start at login on a finished Uninstall. `AppModel.uninstall()` calls `WhaliasLoginItem.unregister()` and stores the choice as off. A failed unregister is shown in the window.
- [x] The Homebrew cask uninstall runs the same cleanup. `packaging/homebrew/Casks/whalias.rb` is version `0.1.3`, and that file is in `whalias/homebrew-tap`. `uninstall_preflight` runs `/Applications/Whalias.app/Contents/Resources/whalias uninstall`. Whether that cleanup succeeds on a machine is still a section 7 check.

## 5. Package it, still unsigned

- [x] `v0.1.3` is committed and tagged. Homepage wording edited after that tag, in `site/index.html`, `site/index.md`, `site/assets/styles.css`, and `site/llms-full.txt`, is not part of the release until it is committed.
- [x] Add `/app/macos/.build/` to `.gitignore` before that commit.
- [x] `app/macos/package-dmg.sh` builds Whalias.app and an unsigned `Whalias-<version>-arm64.dmg` from the version in `Info.plist`. The published asset is `Whalias-0.1.3-arm64.dmg`. The window shows the app, a link to `/Applications`, and an arrow between them.
- [x] `.github/workflows/release.yml` runs on a `v*` tag. It runs `go test ./...`, `bootstrap_test.sh`, and `wgselect_test.sh`, and checks that `ReleaseImage.digest` is the Docker Hub digest for that tag. `release.sh` publishes the image, the disk image, and the Homebrew tap. The runner is `macos-26`.
- [x] `ReleaseImage.digest` is the digest Docker Hub reports for `docker.io/whalias/whalias:0.1.3`. A disk image built from this tree pulls that digest.
- [x] `Info.plist` is `0.1.3`, build `4`. `CHANGELOG.md` has `0.1.3 - 2026-11-30`. The git tag is `v0.1.3`.
- [x] GitHub release `v0.1.3` has the unsigned `Whalias-0.1.3-arm64.dmg`. `release.sh` writes notes that say the app is unsigned, point at System Settings, Privacy & Security, and include `sudo xattr -dr com.apple.quarantine /Applications/Whalias.app` for when Open Anyway is unavailable.
- [x] Homebrew cask `whalias/tap/whalias` installs the app. It does not depend on `wireguard-go` or `wireguard-tools`. The cask in `whalias/homebrew-tap` is version `0.1.3`.

## 6. Website and docs

- [x] Publish `site/` at https://whalias.dev. `deploy-site.yml` runs `wrangler deploy`, which uploads `site/` as static assets on the existing Worker `damp-bonus-2419`. That Worker already has the custom domain. It is not a Pages project, so `pages deploy` cannot see it. The live pages are the last push to `main`. Homepage wording edited after `v0.1.3` is not live until that push.
- [x] The cask is in `whalias/homebrew-tap`. `README.md`, `site/install.html`, and `site/assets/site.js` show `brew install --cask whalias/tap/whalias`.
- [x] `README.md` links to https://whalias.dev, says the first launch asks for the administrator password and then the certificate prompt, gives the quarantine command when Open Anyway is unavailable, and says dragging the app to the Trash leaves cleanup to the helper's next start.
- [x] `docs/host-app.md` describes the shipped app. It no longer says nothing is implemented, and it does not offer start, stop, or restart for the person's containers.
- [x] Retire the old development install. `docs/macos.md` is how to build the app. `docs/macos-testing.md`, `test/macos/live-checks.sh`, and `scripts/macos/` are deleted.
- [x] `WHALIAS-DESIGN.md` names `app/macos` and `host/macos/helper.sh` as the macOS install.
- [x] `THIRD_PARTY.md` says the app bundles the pinned WireGuard binaries.

## 7. Call it a release only after this

The first pass is on this Mac: uninstall Whalias, then install the disk image and run the same checks. A Mac that did not build the app comes later, once from the DMG and once from the cask.

Tried on this Mac on 30 November 2026, from `app/macos/.build/Whalias-0.1.0-arm64.dmg`: uninstall, install, approve the certificate prompt, and the name list came up. The checks below were left open. After that pass the window could say the tunnel was down while `10.254.253.0/24` was still on the `utun`, because it read a cloned host route for `10.254.253.1`. `0.1.2` asks for the network route instead. These checks have not been repeated on `0.1.3`. A second Mac is later.

- [ ] Docker Desktop: first launch from Docker Hub, then `https://` for a proxied name opens in Safari and Chrome without a certificate warning.
- [ ] OrbStack as the current context: the same path, without a Docker.app install.
- [ ] Quit from the Dock or with Command-Q. The window hides, the menu-bar icon stays, and the name still resolves and the page still loads.
- [ ] Shutdown Whalias. The controller is removed, the route and the `utun` go away, and the helper stays up. Opening the app brings names back without a password.
- [ ] Stop the controller. The route and the `utun` go away and stay away until it starts again.
- [ ] On a VPN or with browser secure DNS that skips `/etc/resolver`, names fail. Turn on the hosts-file fallback and they load. Turn it off and the block is gone from `/etc/hosts`.
- [ ] Switch the current Docker context to the other engine, then Repair. `/var/lib/whalias/docker.host` names the new socket, the controller runs there, and names load.
- [ ] Remove CA trust, then Repair. The CA stays out of the System keychain until Trust CA.
- [ ] Uninstall from the app. The service, the CA, the command, and the controller are gone. A Compose project that was already running is still there.
- [ ] Stop Docker, then Uninstall from the app. The host files are gone, and the window shows "Docker did not answer. The whalias container, the whalias bridge, and the whalias-data volume were left."
- [ ] `brew uninstall --cask whalias` runs the same cleanup.
- [ ] Install again, drag Whalias.app to the Trash, reboot with Docker running. The service, the command, the CA, and the controller are gone.
