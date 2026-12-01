# Overview

Whalias gives each Docker container on your Mac a name like `web.myproject.wha.internal`. Open it in a browser over trusted HTTPS, or connect to any port it listens on. Two projects can both use port 3000 or 5432 at the same time, and you can leave out the `-p` mappings.

Available today: macOS 26 or later on Apple Silicon. Linux and Windows are planned.

- [Installation](install.md)
- [Running Whalias](running.md)
- [Configuring containers](containers.md)
- [GitHub releases](https://github.com/whalias/whalias/releases)

## Quick start

With Whalias installed and Docker Desktop or OrbStack running, start a Compose project with no `ports:` section:

```yaml
services:
  web:
    image: nginx:alpine
  db:
    image: postgres:17-alpine
    environment:
      POSTGRES_PASSWORD: dev
```

Bring it up, then list the names and open one:

```bash
docker compose up -d
whalias ls
whalias open web.myproject.wha.internal
psql -h db.myproject.wha.internal -p 5432 -U postgres
```

Each container has its own address on your Mac. The `.internal` domain is reserved for private networks, so these names stay on your machine.

## How Whalias compares

OrbStack is a fast Docker and Linux runtime for macOS, with built-in `.orb.local` names and HTTPS. It inspired Whalias. The names are part of the OrbStack engine, so you get them when containers run in OrbStack. OrbStack is free for personal use, needs a paid license for commercial use, and is closed source. Whalias is open source and runs on Docker Desktop or OrbStack. If you already use OrbStack, its built-in names may be all you need.

Caddy, Traefik, and nginx-proxy send each web request to the right container by hostname. They listen on ports 80 and 443 on your Mac, and each project usually needs labels or a shared network in its compose.yaml. Databases and caches such as Postgres (5432) and Redis (6379) do not send a hostname, so each one still needs its own host port.

mkcert, localias, and dnsmasq are small tools for local certificates, friendly names, and custom DNS. You set up each name and port by hand. Everything shares 127.0.0.1, so two projects cannot both use port 5432. mkcert's CA is trusted for every domain, so its key needs careful handling.

docker-mac-net-connect lets macOS reach Docker's container networks directly. You connect by a Docker IP address, such as 172.18.0.3, which can change when a container is recreated. Names and HTTPS are up to you.

Whalias is open source under Apache-2.0 and works with the Compose files you already have. It provides HTTPS and every TCP port for each container, and leaves ports 80 and 443 on your Mac free. Names and addresses stay the same when containers are recreated. The local CA only works for `.wha.internal`. It needs macOS 26 or later on Apple Silicon. Linux and Windows are planned. It is built for TCP, works with Docker Desktop and OrbStack, and asks for an administrator password during setup. Releases are not notarized, so you approve the first launch in System Settings, or remove the quarantine flag from the copy in Applications.

## Why .wha.internal

| Domain | How browsers and your Mac treat it |
| --- | --- |
| `.wha.internal` | Part of `.internal`, which ICANN set aside in 2024 for private networks. It works like any other domain in browsers, terminals, and database clients. |
| `.localhost` | Browsers send every `*.localhost` name to 127.0.0.1, so projects share one address and their ports collide. |
| `.local` | Used by Bonjour. Lookups can be slow and differ from one tool to the next. |
| `.dev` and `.app` | Real public domains. Browsers force HTTPS, and a name you make up may belong to a real website. |

## Security

Browsers need a trusted certificate for HTTPS. Public authorities cannot issue certificates for a private name such as `.wha.internal`, so setup creates a certificate authority on your Mac and adds it to the System keychain. Safari and Chrome trust it right away. Firefox, Node.js, and Python each need one setting. See [Installation](install.md). A program inside a container does not use the Mac keychain. See [Calling HTTPS from a container](containers.md#calling-https-from-a-container).

The CA certificate has a name constraint that limits it to `.wha.internal`. macOS and browsers reject any certificate from this CA for github.com, a bank, or any other site.

Each Mac creates its own CA during setup. The private key is stored in the `whalias-data` Docker volume, and only the public certificate is copied to the Mac. Uninstall deletes the volume and the CA. Whalias is a development tool for your own Mac. It is not meant for servers or shared machines.

The app runs as you. Setup asks for an administrator password so it can:

- Add the Whalias CA to the System keychain. macOS asks again for this step, in its own certificate prompt.
- Tell the Mac where to look up `.wha.internal` names.
- Install the background helper, so names keep working when the app is closed.
- Install the `whalias` command.

Starting, stopping, and restarting Whalias do not need a password. Repair, the CA buttons, and the hosts-file setting ask again because they change system files.

## What Whalias handles

- Every TCP port. Web servers, databases, caches, SSH, and gRPC are reachable by name. You do not need `ports:` or `EXPOSE`.
- TCP only. UDP services, including HTTP/3, are not supported yet.
- Connections from your Mac. Containers keep reaching each other by their usual Compose names, such as `db`.
- Ports you already publish with `-p` or `ports:` keep working.
- Compose projects work as they are. For `docker run`, put the container on a network you created. See [Configuring containers](containers.md).
- Docker Desktop and OrbStack, through the current local Docker context. Colima and Rancher Desktop have not been tested. Remote contexts cannot be used.

## Platform support

| Platform | Status | Requirements | What you get |
| --- | --- | --- | --- |
| macOS | Available | macOS 26 or later on Apple Silicon, with Docker Desktop or OrbStack | The app, the menu bar icon, `.wha.internal` names with HTTPS, and the `whalias` command |
| Linux | Planned | Not announced | No installer yet |
| Windows | Planned | Not announced | No installer yet |
