# Linux release checklist

This mirrors the macOS release in [macos-release.md](macos-release.md) and the Windows release in [windows-release.md](windows-release.md). The product shape is [host-app.md](host-app.md) and [WHALIAS-DESIGN.md](../WHALIAS-DESIGN.md) sections 3, 6, and 14.

Nothing in this list is built. There is no Linux code in the tree: no relay mode, no loopback pool, no Linux host setup, and no Linux build of the `whalias` host command. The controller in `cmd/whalias` and `internal/*` is the Mac tunnel controller. It runs in a Linux container, but it has not been run on a Linux host.

systemd is the service manager on Ubuntu, Debian, Fedora, RHEL, and Arch. Other init systems are out of scope.

Linux has two data paths, one per engine:

- **Docker Engine, rootful.** Each container gets a loopback address in `127.87.0.0/24`. A relay container per container publishes its exposed TCP ports on that address. No host tunnel and no resident host process. DNS is a systemd-resolved drop-in.
- **Docker Desktop on Linux.** The containers are in a VM, as on a Mac. The shape is the Mac one: a privileged controller, a host WireGuard tunnel to `10.254.253.0/24`, and a root helper. On Linux the helper is a systemd system unit, `WantedBy=multi-user.target`, in the role of `dev.whalias.tunnel`.

A Linux tray icon is not part of this plan. GNOME and KDE do not share one tray API, and a Flatpak build would be sandboxed away from the Docker socket. Linux still uses the same `whalias` command and the same sentences as the Mac window. That list is [host-app.md](host-app.md) under Shared surface. Linux does not grow a menu to match the tray.

## 0. Decide the install

The Mac answer turned out to be the app. A person opens Whalias.app, clicks Install, and enters one administrator password. The `whalias` command on macOS has no `install`, and it rejects `doctor`, `install`, `update`, `config`, and `version` as unknown commands. `whalias ca` prints the public certificate at `/etc/whalias/ca.pem`. Linux has no app in this plan. Something still has to do first-launch setup and the window's maintenance jobs.

- [ ] Decide what runs setup on Linux. WHALIAS-DESIGN.md section 11 says "that platform's host app" and no `install.sh`. host-app.md says Linux stays a CLI. Write one answer into both before building.
- [ ] Decide the package formats on the GitHub release. Flatpak is out, for the socket reason above.
- [ ] Decide where Linux gets what the Mac window does: Repair, Restart tunnel (Docker Desktop only), Trust CA, Remove CA trust, the hosts-file fallback, the image setting, and Recreate and Rebuild of the controller. Adding Linux-only commands to `whalias` breaks the three-command rule. Write the answer before section 5.
- [ ] Decide how setup and `whalias uninstall` ask for the one administrator password. macOS uses the system password dialog through `osascript`.
- [ ] Setup runs as the logged-in user. Started as root, setup stops and says to run it as the logged-in user. The Mac app does that with "Open Whalias as the logged-in user."

## 1. Prove the path

Run on a systemd distribution, once with Docker Engine and once with Docker Desktop on Linux. Keep the logs in local research notes. Do not commit them.

- [ ] systemd-resolved: a global `DNS=127.87.0.1:5387` with `Domains=~wha.internal` receives only `wha.internal` lookups, or also receives lookups no link claims. If the latter, use the dummy-link fallback in WHALIAS-DESIGN.md section 8.
- [ ] The bare domain `wha.internal` resolves through `~wha.internal`.
- [ ] Docker Engine: rerun the spike items in WHALIAS-DESIGN.md section 15 that the Linux plan lists (1, 4, 5, 6, 7, 9, and 14), once with the default daemon and once with `"userland-proxy": false`.
- [ ] Docker Engine: a relay publish of a container port on its `127.87` address, beside a project's own `ports:` mapping of the same port. Record which one wins and what the skip report says.
- [ ] Docker Desktop on Linux: the Mac tunnel works. A privileged controller creates kernel `wg0`. The host side uses the kernel WireGuard device and a distro `wg`. A name on `10.254.253.0/24` reaches a container. Stopping the controller removes the route and the interface.
- [ ] Docker Desktop on Linux: decide the DNS address. The tunnel controller publishes DNS on `127.0.0.1:5387`, as on macOS. The loopback plan publishes it on `127.87.0.1:5387`. Write one drop-in per engine into the design.
- [ ] The CA's name constraint is enforced by the system store and by the NSS databases Chrome and Firefox use.
- [ ] If a spike fails, stop this list and change the design before writing setup.

## 2. Controller on Docker Engine

The Mac controller is the starting point. These are the Linux additions.

- [ ] A `relay` subcommand in the same image. One relay per container, named `whalias-<container name>`, with no Docker socket, no added capabilities, and not privileged. It publishes the container's exposed TCP ports on its loopback address: `EXPOSE`, Compose `expose:` and `ports:`, and `dev.whalias.ports`.
- [ ] A port the relay cannot publish is skipped and reported with what holds it.
- [ ] The loopback pool is `WHALIAS_BLOCK`, default `127.87.0.0/24`: `127.87.0.1` for DNS, `127.87.0.2` held for the later status page, and `127.87.0.3` to `127.87.0.254` for containers.
- [ ] Allocate the loopback pool through the controller's address rule. That rule is already in `internal/address`: an address is released 180 days after its container is gone (`address.ReleaseAfter`, fixed, not a setting), a recreate before then gets the same address back, and a full pool gives the new identity the address that has been gone the longest. The book only hands out `10.254.253.0/24` today. Linux still has to hand out `WHALIAS_BLOCK` (default `127.87.0.0/24`) with that same rule.
- [ ] The shared internal `whalias` network with name aliases, for container-to-container names. `dev.whalias.attach=false` opts a container out. `WHALIAS_ATTACH` limits it to chosen projects.
- [ ] HTTPS in the relay follows WHALIAS-DESIGN.md section 10's Linux rule.
- [ ] `whalias ls --json` prints the same schema version 1 document as macOS. `url` is `https://<name>` with no port, or omitted. `certificate` is `container` or `whalias`, or omitted with the link. There is no `http://` Open URL. The host command then works unchanged.

## 3. Helper on Docker Desktop for Linux

Docker Engine needs no resident host process. The controller is the service, and Docker restarts it.

- [ ] A root systemd system unit, `WantedBy=multi-user.target`, owns the WireGuard interface and the route `10.254.253.0/24`.
- [ ] Prefer the kernel WireGuard device and a distro `wg` that is at least as new as the shipped floor. Use a bundled `wireguard-go` only when the kernel device is missing. Ship the upstream license texts.
- [ ] Setup, running as the user, talks to the current `docker` context and records the socket. The helper reads that record. It does not search `PATH` and does not run `context inspect desktop-linux`.
- [ ] Closing the WireGuard tunnel does not exit the helper. When the controller is gone, the helper removes the route and the interface and keeps running. It opens the tunnel again when the controller is back, or when asked. Those requests do not ask for a password. A password is only for starting or restarting the unit when it is not running or not answering.
- [ ] systemd does not restart an exit.
- [ ] Decide whether the helper needs the Mac's self-cleanup. On macOS, dragging the app to the Trash runs nothing, so the helper checks the recorded app at each start and uninstalls when it is gone. A Linux package removal can run uninstall itself.

## 4. Setup, with one password

- [ ] Find Docker with the user's `docker` client and the current context. If it is missing or not running, stop and say so. Use the Mac's sentences: "Docker was not found." and "Docker is not running."
- [ ] Write `/etc/whalias/config.env`. The image source is Docker Hub by default, or a folder with a Dockerfile. The folder path has no spaces and no `=`, because the file is passed to Docker with `--env-file`.
- [ ] Docker Engine: write `/etc/systemd/resolved.conf.d/whalias.conf` with `DNS=127.87.0.1:5387` and `Domains=~wha.internal`. That form needs systemd 246 or later. Use NetworkManager's dnsmasq plugin where resolved is not in use.
- [ ] Docker Desktop on Linux: write the drop-in section 1 decides, and install and start the helper unit.
- [ ] Pull `docker.io/whalias/whalias` at the digest this release names, or build `whalias:local` from the chosen folder. A placeholder digest is refused, as on macOS.
- [ ] Docker Engine: create `whalias-edge` and the internal `whalias` network. Docker Desktop on Linux: create one ordinary bridge named `whalias`, as on macOS. Create the `whalias-data` volume and start the `whalias` controller. Leave the person's other containers alone.
- [ ] A container already named `whalias` without `dev.whalias.role=controller` is left alone, and its certificate is not trusted.
- [ ] Read the root with `whalias ca`. Trust it only when it is one public certificate, subject and issuer `CN=Whalias,O=Whalias`, a CA with the `wha.internal` name constraint. Save it as `/etc/whalias/ca.pem`. Leave the private key in the volume.
- [ ] Add it to the system store: `/usr/local/share/ca-certificates/whalias.crt` and `update-ca-certificates` on the Debian family, `trust anchor` on the Fedora family. Add it with `certutil` to the user's NSS databases for Chrome and Firefox. A rotated root replaces the old one in every store.
- [ ] Install `/usr/local/bin/whalias`.
- [ ] A later run repairs a missing piece and does not repeat setup.
- [ ] After Remove CA trust, setup writes `/etc/whalias/ca.untrusted`. Repair does not trust the CA again while it exists. Only Trust CA or a fresh install removes it.

## 5. Health and maintenance

The Mac window is the health view. There is no `whalias doctor` on Linux either. Section 0 decides where this lives.

- [ ] Check the same four things as the Mac status popover: Docker, Controller, Tunnel (Docker Desktop only), and Name lookups.
- [ ] Use the Mac status phrases: "All set", "Docker is not running", "Docker was not found", "Controller is missing", "Controller is not running", "Controller name is taken", "Tunnel is down", and "Name lookups are missing".
- [ ] Controller actions run as the user with no password: Start, Stop, Restart, and Recreate. Rebuild appears only when the image is a local folder.
- [ ] The hosts-file fallback stays off until the person turns it on. Turning it on needs the administrator password and writes a snapshot of the current names between `# BEGIN Whalias` and `# END Whalias`. The rest of `/etc/hosts` is kept. A block that is not paired leaves the file unchanged.
- [ ] Shutdown, if Linux has one, removes the controller container and leaves the image, as the Mac's Shutdown Whalias does.

## 6. The `whalias` command

- [ ] `whalias ls [--json]`, `whalias open <name>`, `whalias ca`, and `whalias uninstall` are the only commands. Anything else prints the usage and exits.
- [ ] `whalias ls` runs `docker exec whalias whalias ls`. It refuses a list that contains an `http://` URL. With `--json` it also refuses a name outside `wha.internal` and a link that is not `https://<name>`.
- [ ] `whalias open <name>` takes the full name as `whalias ls` prints it. It refuses a name that is listed more than once, with "`<name>` is listed more than once". It opens only `https://<name>`, with `xdg-open`.
- [ ] Find the `docker` client at fixed absolute paths first, then the user's `PATH`, as on macOS.
- [ ] `whalias uninstall` asks for the password once. The root process runs `docker` as the logged-in user.

## 7. Uninstall

- [ ] `whalias uninstall` and the package removal run the same cleanup.
- [ ] That cleanup removes the resolver drop-in, the Whalias block in `/etc/hosts`, the CA from every store setup added it to, `/etc/whalias/` with `config.env`, `ca.pem`, and `ca.untrusted`, the state and log directories, and `/usr/local/bin/whalias`. On Docker Desktop for Linux it also removes the helper unit, the route, and the WireGuard interface.
- [ ] When Docker answers, it also removes the relays, the `whalias` controller, the Whalias networks, and the `whalias-data` volume. Other containers on the `whalias` network are disconnected, not stopped. It does not remove containers the person created.
- [ ] The Whalias image stays, as on macOS. WHALIAS-DESIGN.md section 11 still says Linux removes the image. Change one or the other.
- [ ] When Docker does not answer, those objects stay, and uninstall prints the Mac sentence: "Docker did not answer. The whalias container, the whalias bridge, and the whalias-data volume were left." On Docker Engine it also names the relays and `whalias-edge`.

## 8. Package it

- [ ] The packages from section 0 on a GitHub release, with SHA-256 checksums.
- [ ] The release's digest matches the Docker Hub image it pulls.
- [ ] Release notes list the supported distributions and both engines.

## 9. Call it a release only after this

Run these on a machine that did not build the packages, on Ubuntu and on Fedora, once with Docker Engine and once with Docker Desktop on Linux.

- [ ] Setup, then `https://` for a proxied name opens in Chrome and in Firefox without a certificate warning.
- [ ] `psql -h db.<project>.wha.internal -p 5432` reaches each of two projects that both use 5432.
- [ ] Recreate a Compose project. The names and the addresses stay.
- [ ] Docker Desktop on Linux: stop the controller. The route and the interface go away. Start it. They come back without a password.
- [ ] Uninstall. The drop-in, the CA in every store, the command, the controller, the relays, and the helper unit are gone. A Compose project that was already running is still there. The Whalias image is still there.
- [ ] Uninstall with Docker stopped. The host pieces are gone, and the sentence names what was left.
