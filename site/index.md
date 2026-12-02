# Whalias

Whalias gives each Docker container a `.wha.internal` name, its own address, and HTTPS your browser trusts. Run several projects on the same ports at once, without `-p` mappings or a proxy to configure.

It is available for macOS 26 or later on Apple Silicon, with Docker Desktop or OrbStack. The license is Apache-2.0. Linux and Windows are planned.

- Download: [latest GitHub release](https://github.com/whalias/whalias/releases/latest)
- Docs: [Overview](docs.md), [Installation](install.md), [Running Whalias](running.md), [Configuring containers](containers.md)
- Plain-text summary: [llms.txt](llms.txt)

## How it works

Start containers the way you already do. Whalias gives each one a name and its own address on your computer, so browsers, terminals, and database clients reach it directly.

A Compose project with no `ports:` section still gets names. For a project called `bookstore` and a service called `web`, the name is `web.bookstore.wha.internal`. A second project can use port 3000 at the same time, at its own name.

Open a web app by name, over trusted HTTPS:

1. Open `https://web.bookstore.wha.internal`. There is no `localhost:3000` to remember.
2. Whalias presents a certificate your computer already trusts.
3. The request reaches the app on port 3000. Whalias finds ports 80, 8080, 5000, and 8000 the same way. Other ports need one label.
4. WebSockets, hot reload, and HTTP/2 work. `web.analytics.wha.internal` can run beside it on its own port 3000.

A dev server on another port, such as Vite on 5173, needs a label and must listen on `0.0.0.0`:

```yaml
services:
  frontend:
    image: node:22-alpine
    command: npx vite --host 0.0.0.0 --port 5173
    labels:
      dev.whalias.http-port: "5173"
```

Databases and other TCP services are reached by name on their usual port, with no HTTPS link. A container that serves its own certificate on port 443 keeps that certificate. gRPC can use the labels `dev.whalias.http-port` and `dev.whalias.upstream: "h2c"`. Details are in [Configuring containers](containers.md).

## How it compares

OrbStack is a Docker and Linux runtime for macOS with built-in `.orb.local` names. Those names are part of the OrbStack engine. Whalias is open source and runs on Docker Desktop or OrbStack. If you already use OrbStack, its built-in names may be all you need.

Reverse proxies such as Caddy, Traefik, and nginx-proxy route HTTP by hostname. They usually listen on ports 80 and 443 on the computer, and each project needs labels or a shared network. Databases still need their own host ports.

mkcert, localias, and dnsmasq are for certificates, names, and DNS that you set up by hand. Everything shares `127.0.0.1`, so two projects cannot both use port 5432.

docker-mac-net-connect lets macOS reach Docker networks by IP address. The address can change when a container is recreated. Names and HTTPS are separate.

The longer comparison is in [Overview](docs.md).

## Good to know before you install

- Needs macOS 26 or later on Apple Silicon. Linux and Windows are planned.
- Handles TCP on every port. UDP services, including HTTP/3, are not supported yet.
- Firefox, Node.js, and Python keep their own certificate lists, so each needs [one extra setting](install.md).
- Setup asks for your administrator password, and macOS then asks again to trust the Whalias certificate.
- Releases are not notarized by Apple yet, so macOS may ask you to approve the first launch.
- `.wha.internal` names are for your computer. Containers reach each other by their usual Docker names.
- Plain `docker run` containers need a network you create. Compose creates one for you.
- Tested so far with Docker Desktop and OrbStack on macOS.

## Why .wha.internal

`.internal` was set aside by ICANN in 2024 for private networks, so no public website can use it. It works through normal DNS, so browsers, curl, and database clients understand it.

`.localhost` is sent to `127.0.0.1` by browsers, so every container would share one address. `.local` belongs to Bonjour. `.dev` is a real public domain, and browsers force HTTPS for it.

## After setup

- Compose files and existing `docker run` commands can stay as they are. Ports you already publish keep working on localhost.
- The certificate authority works for `.wha.internal` names only. A browser rejects it for any public site. Uninstall removes it.
- Close the window or quit the app, and the names keep working. Choose Shutdown Whalias when you want them off.
- Each container has its own address, and every TCP port it listens on is reachable. You do not need `-p` or `EXPOSE`.
- Tear a project down and bring it back. The name and the address stay the same.
- Whalias uses whichever engine `docker` points to. If you switch between Docker Desktop and OrbStack, use Repair in Settings.

Install from the [disk image](https://github.com/whalias/whalias/releases/latest) or with Homebrew. The steps are in [Installation](install.md).
