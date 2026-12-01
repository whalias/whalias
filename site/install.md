# Installation

On a Mac, the Whalias app is the installer. Open it, click Install, enter your password, approve the certificate prompt, and your containers have names.

Linux and Windows are planned. There is no installer for them yet.

## Requirements

- macOS 26 or later
- Apple Silicon (M1 or newer)
- Docker Desktop or OrbStack, running on your Mac. Whalias uses whichever one the current `docker` context points to. Colima and Rancher Desktop have not been tested.
- Nothing else. Everything Whalias needs comes with the app.

## Install from GitHub Releases

Download `Whalias.dmg` from the [latest release](https://github.com/whalias/whalias/releases/latest).

1. Open the disk image and drag Whalias to Applications. Open it from there, not from the disk image.
2. Releases are not notarized, so macOS may block the first launch. If it does, go to System Settings, Privacy & Security, and click Open Anyway. When that button is unavailable, run this on the copy in Applications, then open it from there:

```bash
sudo xattr -dr com.apple.quarantine /Applications/Whalias.app
```

3. Make sure Docker Desktop or OrbStack is running, then click Install. Leave Docker Hub selected. That is the one for regular use. A folder on this Mac is for developing a Whalias image built on this Mac, and is not normally needed. macOS asks for your administrator password, and then asks again to trust the Whalias certificate.

Open Whalias from Finder or Launchpad. If it is started with `sudo`, it shows a message and quits. Setup asks for the password it needs on its own.

## Homebrew

Homebrew puts Whalias in Applications. Open it and click Install, the same as the steps above.

```bash
brew install --cask whalias/tap/whalias
```

## What setup adds

Uninstall removes all of this.

| What | Where | What it is for |
| --- | --- | --- |
| Whalias certificate | The System keychain, named Whalias. A copy is at `/etc/whalias/ca.pem`. | Lets the browser trust HTTPS on `.wha.internal` names. It works for those names only. |
| Name lookups | `/etc/resolver/wha.internal` | Sends `.wha.internal` lookups to Whalias. Every other domain is looked up as usual. |
| Background helper | Starts with the Mac. It appears as Whalias under Login Items. | Connects the Mac to the containers, so names work while the app is closed. |
| `whalias` command | `/usr/local/bin/whalias` | `whalias ls`, `whalias open`, `whalias ca`, and `whalias uninstall`. |
| Settings and logs | `/etc/whalias/`, `/var/lib/whalias/`, and `/var/log/whalias/` | Setup choices, the Docker engine Whalias uses, and the helper's logs. |
| Container, network, and volume | The `whalias` container, the `whalias` network, and the `whalias-data` volume. | The service that names containers, issues their certificates, and forwards traffic. |

On first launch, Whalias also adds itself to Start Whalias when you log in. You can turn that off in Settings. See [Running Whalias](running.md).

## Trusting the Whalias certificate

Setup adds the certificate to the System keychain and saves a copy at `/etc/whalias/ca.pem`. Safari, Chrome, and other Chromium browsers such as Edge, Brave, and Arc trust `.wha.internal` right away. Programs written in Go also read the keychain.

Firefox: open `about:config` and set `security.enterprise_roots.enabled` to `true`. You can also import `/etc/whalias/ca.pem` under Settings, Privacy & Security, View Certificates, Authorities.

Node.js: set `NODE_EXTRA_CA_CERTS=/etc/whalias/ca.pem`. It adds the Whalias certificate to the ones Node already trusts, so it can live in a shell profile.

Python and curl: `REQUESTS_CA_BUNDLE`, `SSL_CERT_FILE`, and `curl --cacert` replace the whole certificate list. Use them on single commands that talk to `.wha.internal`. Set globally, they break HTTPS to public sites.

```bash
export NODE_EXTRA_CA_CERTS=/etc/whalias/ca.pem
curl --cacert /etc/whalias/ca.pem https://web.myproject.wha.internal/
REQUESTS_CA_BUNDLE=/etc/whalias/ca.pem python3 client.py
```

## Uninstalling

You can uninstall from the app or from the terminal. Both do the same cleanup.

1. In the app: open Settings, Maintenance, click Uninstall, and confirm.
2. In the terminal: run `whalias uninstall`. macOS asks for your password.

When it finishes, drag Whalias from Applications to the Trash.

Uninstall removes:

- The background helper and its connection to your containers.
- The Whalias container, network, and volume. The volume holds the certificate's private key. Containers you connected to the `whalias` network keep running.
- The Whalias certificate in the System keychain.
- The Whalias lines in `/etc/hosts`, if you turned on hosts-file fallback. The rest of the file stays as it was.
- `/etc/resolver/wha.internal`, `/usr/local/bin/whalias`, `/etc/whalias/`, `/var/lib/whalias/`, and `/var/log/whalias/`.

Your own containers, images, volumes, and Compose projects stay. The Whalias image stays in Docker. Remove it from Docker Desktop or OrbStack if you want the space back.

If Docker is stopped, uninstall still cleans up the Mac, then says: `Docker did not answer. The whalias container, the whalias bridge, and the whalias-data volume were left.` Start Docker and run:

```bash
docker rm -f whalias
docker network rm whalias
docker volume rm whalias-data
```

If you move the app to the Trash first, Whalias keeps working until the background helper next starts, usually at the next restart. The helper then sees the app is gone and removes the pieces above, including itself. The Docker parts are removed only if Docker is running then.
