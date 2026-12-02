# Windows release checklist

This mirrors the macOS release in [macos-release.md](macos-release.md). The Mac app in `app/macos` is the model for every item below that is not about the tunnel. The tray app is the install. An MSI is how it arrives from a GitHub release. First launch does the setup. There is no `install.ps1` in the product, and there is no `doctor`. Closing the window leaves names working. Shutdown Whalias removes the controller and exits, as on macOS.

Signing is out of this list. No Authenticode certificate. A downloaded unsigned app shows SmartScreen's "More info", then "Run anyway". Windows 11 with Smart App Control turned on can refuse an unsigned app outright. That limit is accepted until signing is worth paying for. The release notes say so.

The Windows tunnel is not proven yet. The Windows spike scripts are local research and are not in this repository. They have not been run. The loopback sentences in [WHALIAS-DESIGN.md](../WHALIAS-DESIGN.md) are old guesses. They are not this checklist. Section 1 below is the gate. Do not build the service or the tray on a path those spikes reject.

The shape, once the spikes pass, is the Mac one: a privileged controller container, a host WireGuard tunnel to `10.254.253.0/24`, DNS aimed at that controller, and the app as the only installer.

Nothing below is built. There is no Windows code in the tree. Compared with the macOS release on 2 December 2026, the controller image the Mac app pulls is `docker.io/whalias/whalias:0.1.3`.

The controller stays that Go image. .NET was rejected for the controller on 19 November 2026, and that rejection stands. Decided on 2 December 2026: the tray window is C# on .NET, WPF, published self-contained in the MSI. The `whalias` command stays the Go binary in `cmd/whalias-host`. The Windows service is a separate Go executable. It does not link the UI.

## 1. Prove the path

Run on Windows 11 with Docker Desktop, from an elevated PowerShell. Keep the logs in local research notes. Do not commit them.

- [ ] Run the local Windows spike scripts.
- [ ] The controller can publish DNS on `127.0.0.1` and an NRPT rule can send `wha.internal` there. The spike decides the port. macOS uses 5387. NRPT may only be able to send to port 53. Use the port the spike shows, and write it into the design. Do not keep both.
- [ ] A privileged container can terminate kernel WireGuard, the same job the Mac controller does.
- [ ] `wireguard-go.exe` with `wintun.dll` beside it can own the host tunnel and the route `10.254.253.0/24`, and a name on that route reaches a container. The route that counts is the subnet itself. On macOS a lookup of `10.254.253.1` becomes a cloned host route with no mask, and that clone is not the subnet. The Windows check has to accept the subnet route and reject that kind of clone. `0.1.2` fixed this on the Mac.
- [ ] HTTPS through the controller's CA works for a proxied name. A set `dev.whalias.http-port` that accepts proxies the Whalias name. Another TLS name on that address is passed through only when 443 accepts. With no such label, a container that accepts TCP 443 shows its own certificate.
- [ ] Stopping the controller removes the route and the adapter. The process that owns them can stay running and open the tunnel again when the controller is back, as the Mac helper does.
- [ ] If a spike fails, stop this list and change the design before writing the service.

## 2. Controller

- [x] Stable addresses expire the same way on every platform. The controller releases an address 180 days after its container is gone (`address.ReleaseAfter`, fixed, not a setting), and a full block gives the new identity the address that has been gone the longest. A recreate before then gets the same address back. Windows uses that controller unchanged, on `10.254.253.0/24`.
- [ ] The Docker Hub digest is published before the tray offers Docker Hub. The Mac app pulls `docker.io/whalias/whalias:0.1.3` by the digest in `ReleaseImage.digest`, `sha256:24c75324f61ad156f278e8bbc2841196cca6df58f365161ec79592876066d305`. An all-zero placeholder still disables Docker Hub. Docker Hub is the default on the Mac, and a local folder is for developing a Whalias image, not for a normal install. The tray uses that same rule.

## 3. Service, the Mac helper

The service is Go. It is the privileged helper, the same role as `host/macos/helper.sh`. It is not the WPF window.

- [ ] A Windows service, running as SYSTEM, owns Wintun, the route `10.254.253.0/24`, and `wireguard-go`.
- [ ] Ship `wireguard-go.exe`, `wg.exe`, and `wintun.dll` in the app, with the upstream license texts. The service runs the copies it installed next to each other.
- [ ] Prefer an already installed pair only when it is at least as new as the shipped pair and `wintun.dll` is beside that `wireguard-go.exe`. Otherwise use the shipped copies.
- [ ] The tray app, as the user, talks to the current `docker` context and records the socket. The service reads that record. It does not look for a fixed Docker Desktop path.
- [ ] Closing the WireGuard tunnel does not stop the service. When the controller is gone, the service removes the route and the adapter and keeps running. It opens the tunnel again when the controller is back, or when the tray asks.
- [ ] The tray asks the running service to start, stop, or restart the tunnel over a local control channel. Those requests do not show a UAC prompt. UAC is only for starting or restarting the service when it is not running or not answering.
- [ ] Windows does not restart the service after it exits.
- [ ] Setup records the tray app's install path. On each start, including boot, if that app is gone, the service runs uninstall and then removes itself. A path the service cannot trust counts as gone. A path it cannot check is logged and does not run uninstall.
- [ ] Record only a path the service can check at boot. The Mac refuses an App Translocation copy, a disk image, and a bundle on another volume.
- [ ] When the installed service files differ from the tray's copy, or the installed `whalias` command differs from the tray's copy, the tray updates them through Repair, with one UAC prompt. The Mac app does this for the helper and for `/usr/local/bin/whalias`.

## 4. The tray app

The window is C# on .NET, WPF, with the WinForms notify icon for the tray. Publish it self-contained so the MSI does not ask for a separate .NET install. It calls the bundled `whalias.exe` for `ls`, `open`, `ca`, and `uninstall`.

The window, the tray menu, and the flows copy [host-app.md](host-app.md) under Shared surface. The Mac app is the reference. Use its labels and its order. Do not rename an action for Windows. The tray icon is the same navy whale, drawn in color. WPF supplies the controls.

- [ ] A tray app in the user session. Closing the window, or Alt+F4, hides it and leaves the tray. That matches the Mac, where Cmd+W and Cmd+Q only hide the window.
- [ ] The tray menu matches the Shared surface: the status phrase, a separator, up to five names with a link (running containers first), a separator, Open Whalias, Settings…, a separator, and Shutdown Whalias. Shutdown asks "Shutdown Whalias?" and the confirm button is "Shutdown Whalias".
- [ ] Shutdown Whalias asks first, then stops and removes the `whalias` controller container and exits. The image stays. The service stays running with the tunnel closed. Opening Whalias again recreates the controller and opens the tunnel without UAC.
- [ ] A Windows sign-out, restart, or shutdown lets the app exit without removing the controller.
- [ ] Started elevated, the tray says to open it as the signed-in user and exits. The Mac app does that as root with "Open Whalias as the logged-in user."
- [ ] Start Whalias when you sign in. On by default, registered on first launch. Turning it off is remembered. It starts the tray only. Names work either way.
- [ ] Each launch starts Docker Desktop when it is installed and not running, starts the controller when it is stopped, and recreates it when it is missing. None of that asks for UAC. UAC appears only when a setup piece is missing, the service is not answering, or the installed service or `whalias` command differs from the tray's copy.
- [ ] If the recorded install is another copy that still exists, the window says so. Repair points the service at this copy.
- [ ] First launch is the whole setup, with one administrator prompt. The Mac then shows a second prompt for the keychain. Whether Windows shows a second dialog for the Local Machine root is not decided, so this list still uses one UAC prompt:
  - [ ] Find Docker. If it is missing or not running, stop and say so.
  - [ ] Write `C:\ProgramData\Whalias\config.env`.
  - [ ] Install and start the service.
  - [ ] Add the NRPT rule for `wha.internal` from section 1.
  - [ ] Pull `docker.io/whalias/whalias` at the digest this release names. Docker Hub is the default. A folder on this PC is for developing a Whalias image and is not the normal choice. The folder path has no spaces and no `=`, because the config file is passed to Docker with `--env-file`.
  - [ ] Create the `whalias` bridge and the `whalias-data` volume, and start the `whalias` controller. Leave the person's other containers alone.
  - [ ] A container already named `whalias` without `dev.whalias.role=controller` is left alone, and its certificate is not trusted.
  - [ ] Trust the root only when it is one public certificate, subject and issuer `CN=Whalias,O=Whalias`, a CA with the `wha.internal` name constraint. Save it as `C:\ProgramData\Whalias\ca.pem` and add it to the Local Machine root store. Leave the private key in the volume. A rotated root replaces the old one.
  - [ ] Install a `whalias` command on the user's `PATH`.
- [ ] The window header has a status pill. It uses the Shared surface phrases, including "Checking…" and "All set", and no other wording.
- [ ] Clicking the pill shows four rows, Docker, Controller, Tunnel, and Name lookups, and one fix button when there is one: Start, Repair, or Restart tunnel.
- [ ] The window lists the names grouped by Compose project, each with a copy button. A container with no Compose name is its own card. A name is a link only when `whalias ls --json` gives it `https://<name>`. There is no `http://` Open URL.
- [ ] A Controller menu in the window: Start, Stop, Restart, and Recreate. Rebuild appears only when the image is a local folder. None ask for UAC.
- [ ] Settings, General tab:
  - [ ] Image: Docker Hub, recommended for regular use, or a folder on this PC that contains a Dockerfile. The folder is for developing a Whalias image and is not normally needed. The folder path has no spaces and no `=`, because the config file is passed to Docker with `--env-file`.
  - [ ] Hosts-file fallback: off until the person turns it on. It asks for UAC and writes a snapshot of the current names between `# BEGIN Whalias` and `# END Whalias` in `C:\Windows\System32\drivers\etc\hosts`. The rest of the file is kept. A block that is not paired leaves the file unchanged.
  - [ ] Start Whalias when you sign in.
  - [ ] Shutdown Whalias.
  - [ ] The Mac's "Show menu bar icon as full color" has no Windows match. Tray icons are in color.
- [ ] Settings, Maintenance tab:
  - [ ] Repair puts back a missing setup piece. UAC.
  - [ ] Restart tunnel asks the running service. UAC only when the service is not answering.
  - [ ] Trust CA and Remove CA trust. UAC. Remove CA trust is remembered, so Repair does not add the CA back. Only Trust CA or a fresh install does.
  - [ ] Technical details: the recorded Docker socket, the service state, and the other installed copy when there is one.
  - [ ] Uninstall, after a confirmation that says what it removes and that other containers stay.
- [ ] `whalias ls`, `whalias open`, `whalias ca`, and `whalias uninstall` are the only commands. Anything else prints the usage and exits. `whalias ca` prints `C:\ProgramData\Whalias\ca.pem` and the public certificate. Redirecting its output saves the certificate alone. The private key stays in the volume.
- [ ] `whalias open <name>` takes the full name as `whalias ls` prints it, refuses a name that is listed more than once, and opens only `https://<name>`.

## 5. Uninstall

- [ ] Uninstall in the window, `whalias uninstall`, removing the app from Settings > Apps, and the winget uninstall run the same cleanup.
- [ ] `whalias uninstall` asks for UAC once. The elevated process runs `docker` as the signed-in user.
- [ ] That cleanup removes the service, the route, the adapter, the NRPT rule, the Whalias block in the hosts file, the CA trust, the config, `ca.pem`, the key directory, the logs, and the `whalias` command.
- [ ] When Docker answers, it also removes the `whalias` controller, the `whalias` bridge, and the `whalias-data` volume. Other containers on the bridge are disconnected, not stopped. It does not remove containers the person created.
- [ ] The Whalias image stays, as on macOS.
- [ ] When Docker does not answer, those three objects stay, and uninstall prints the Mac sentence: "Docker did not answer. The whalias container, the whalias bridge, and the whalias-data volume were left."
- [ ] Deleting the app without Uninstall does not run cleanup. The service's next start does, as in section 3. Document that leftovers sit until the next boot, and that a boot with Docker down leaves the controller behind.

## 6. Package it, still unsigned

- [ ] GitHub release with an unsigned MSI. Release notes include the SmartScreen "More info", then "Run anyway" steps, and they say Smart App Control can block the app.
- [ ] A winget manifest that installs the app and whose uninstall runs the cleanup above. It does not require a separate WireGuard install.
- [ ] The release app's digest matches the Docker Hub image it pulls.

## 7. Call it a release only after this

Run these on a Windows 11 machine that did not build the app, once from the GitHub download and once from winget.

- [ ] Docker Desktop: first launch, then `https://` for a proxied name opens in Edge or Chrome without a certificate warning.
- [ ] Close the window. The name still resolves and the page still loads.
- [ ] Stop the controller. The route and the adapter go away. Start it. They come back without UAC.
- [ ] Shutdown Whalias. The controller is gone and the name stops resolving. Open Whalias. The name works again without UAC.
- [ ] Remove CA trust, then Repair. The CA stays untrusted until Trust CA.
- [ ] Uninstall from the app. The service, the NRPT rule, the CA, the command, and the controller are gone. A Compose project that was already running is still there. The Whalias image is still there.
- [ ] Uninstall with Docker Desktop stopped. The host pieces are gone, and the Docker sentence is shown.
- [ ] Install again, delete the app without Uninstall, reboot with Docker running. The service, the command, the CA, the NRPT rule, and the controller are gone.
- [ ] Firefox is documented as its own certificate store. It is not a release blocker.
