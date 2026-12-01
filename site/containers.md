# Configuring containers

Every name ends in `.wha.internal`. The `.internal` ending is set aside for private networks, so it cannot belong to a real website.

## The names you get

- Compose containers get `<service>.<project>.wha.internal`, for example `web.bookstore.wha.internal`, plus a name made from the container name, such as `bookstore-web-1.wha.internal`.
- Other containers get a name made from the container name, such as `redis.wha.internal` for `docker run --name redis`.

All of a container's names work at the same time, in the browser, in `whalias ls`, and on its HTTPS certificate.

Names are made lowercase. Characters that cannot go in a web address, such as underscores and spaces, become hyphens. A dot in a name starts a new part of the address. Very long names are shortened.

| Container or service name | Whalias name |
| --- | --- |
| `MyApp` | `myapp.wha.internal` |
| `vite_app` | `vite-app.wha.internal` |
| `__my__api__` | `my-api.wha.internal` |
| `api.v2` | `api.v2.wha.internal` |

The name `whalias` belongs to Whalias itself, so a container called `whalias` does not get a name.

## Addresses that stay put

Each container gets its own address from Whalias and keeps it. `docker compose down` and `up`, or recreating a container, gives Docker a new internal address, but the Whalias name and address stay the same. Open browser tabs, database connections, and `/etc/hosts` entries keep working.

Whalias tells containers apart by project, service, and number for Compose, and by container name otherwise. Recreate `web` in `bookstore` and it gets its old address back. An address stays reserved after you remove its container. Once a container has been gone for 180 days, Whalias releases the address and its names stop resolving. A stopped container keeps its address. There are 254 addresses. When they are all taken, a new container gets the address of the container that has been gone the longest.

With `docker compose up -d --scale web=2`, each copy gets its own name and address, such as `demo-web-1.wha.internal` and `demo-web-2.wha.internal`. The service name `web.demo.wha.internal` points at all of them. To open one copy with `whalias open`, use that copy's own name.

## Docker networks

Whalias reaches containers by joining the Docker networks they are on. It joins networks you or Compose create, shortly after they appear.

Compose creates a network for each project, so Compose containers work as they are. A plain `docker run` puts the container on Docker's default network, which Whalias does not join. The container still shows up with a name, but nothing answers and it has no link.

```bash
docker network create devnet
docker run -d --name web --network devnet nginx
```

| Network | Joined? | Notes |
| --- | --- | --- |
| Compose project networks | Yes | Created by `docker compose up`. |
| Networks you create | Yes | Including `--internal` networks. Containers on those still cannot reach the internet. |
| Docker's default network | No | Put `docker run` containers on a network you create. |
| `host` and `none` | No | Whalias cannot reach containers that use these. |
| IPv6-only networks, or networks using addresses Whalias needs | No | Rare. Create the network with a different address range if this happens. |

To keep Whalias off a network, run `docker network disconnect <network> whalias`. Whalias stays off that network until the network is removed. `docker network connect <network> whalias` puts it back.

Many dev servers listen only on 127.0.0.1, which cannot be reached from outside the container:

- Vite: `vite --host 0.0.0.0`
- Astro: `astro dev --host 0.0.0.0`
- Next.js: `next dev -H 0.0.0.0`
- Flask: `flask run --host=0.0.0.0`
- Django: `python manage.py runserver 0.0.0.0:8000`
- Rails: `rails s -b 0.0.0.0`

Whalias works with anything that runs over TCP, on any port: websites, WebSockets, Postgres, MySQL, Redis, SSH, and gRPC. UDP is not supported yet.

## HTTPS and ports

Every port the container listens on is reachable at its name, with no setup. Whalias also gives the container an `https://` link when it finds a website. It checks open ports in this order:

1. Port 443. If the container serves its own HTTPS, Whalias passes connections straight to it.
2. Ports 80, 8080, 3000, 5000, and 8000. Whalias uses the first one that is open, adds HTTPS with its own certificate, and forwards requests to that port.

If none of those are open, the container has no link, and its other ports still work. A database on port 5432 is a typical example. Apps that take a while to start get their link once they are listening, usually within about 15 seconds. You do not need `EXPOSE`.

`http://<name>.wha.internal` goes to port 80 in the container and is not redirected to HTTPS.

If the website uses another port, such as Vite's 5173, set a label. Whalias then forwards HTTPS to that port without checking the others, and shows the link once something is listening. The value has to be a plain port number. `"443"` means the container serves its own HTTPS.

```yaml
labels:
  dev.whalias.http-port: "5173"
```

When Whalias provides HTTPS, the app serves plain HTTP. Whalias adds a certificate the Mac already trusts and forwards each request. HTTP/2 and WebSockets work. The app sees the original `Host` header, plus `X-Forwarded-Proto: https` and the usual `X-Forwarded-*` headers. `whalias ls --json` reports `"certificate": "whalias"`.

When the container provides HTTPS, it listens on port 443 and no label points elsewhere. Whalias passes the encrypted connection through, so an nginx, Caddy, or Traefik setup inside the container keeps its own certificates. `whalias ls --json` reports `"certificate": "container"`.

Programs on the Mac that keep their own certificate list, such as Firefox, Node.js, Python, and curl, need one setting. See [Installation](install.md). A program inside a container needs [Calling HTTPS from a container](#calling-https-from-a-container).

A container can use both. Serve your own domain with your own certificate on port 443, serve plain HTTP on another port such as 8080, and set `dev.whalias.http-port: "8080"`. The container's `.wha.internal` names get the Whalias certificate and go to port 8080. Any other name, such as `app.acme.test`, goes to port 443 and gets your certificate. Point that domain at the address from `whalias ls` with a line in `/etc/hosts`. The address stays the same when you recreate the container.

## Calling HTTPS from a container

The certificate in the Mac keychain is not inside a container. A browser on the Mac can open `https://login.app.wha.internal`. The same address called from a program inside a container fails until that container trusts the Whalias certificate. .NET reports this as `PartialChain`.

Use `http://<name>.wha.internal:<port>` when the program can use a different address. When it has to use the `https://` address, install the certificate in that container. The certificate works for `.wha.internal` names only. A verifier that honors its name limit will not accept it for a public site.

`whalias ca` prints `/etc/whalias/ca.pem` and then the certificate. To save just the certificate:

```bash
whalias ca > ca.pem
```

The path stays on the screen. The saved file is the certificate. Docker Desktop does not share `/etc` until you add `/etc/whalias` in its file sharing settings, so a mount of that path is denied until you do. OrbStack can mount the file as it is. Copying `ca.pem` into the image works either way. Do not mount the `whalias-data` volume. It holds the private key.

### .NET, Go, and curl

On Debian, Ubuntu, and Alpine, copy the certificate to `/usr/local/share/ca-certificates/whalias.crt` and run `update-ca-certificates` before the process starts. Alpine needs the `ca-certificates` package installed. .NET on Linux, Go, and curl then use the system bundle. Appending the certificate to `ca-certificates.crt` by hand does not stick: the next `update-ca-certificates` removes it.

The ASP.NET image is Debian and already has that tool. This runs it, then starts the app. Put the app's real command in place of `dotnet YourApp.dll`.

```yaml
services:
  api:
    image: mcr.microsoft.com/dotnet/aspnet:8.0
    volumes:
      - /etc/whalias/ca.pem:/usr/local/share/ca-certificates/whalias.crt:ro
    entrypoint: ["sh", "-c", "update-ca-certificates && exec dotnet YourApp.dll"]
```

A read-only container cannot update the bundle. Copy the certificate in the Dockerfile instead. Run `whalias ca > ca.pem` in the build directory first.

```dockerfile
COPY ca.pem /usr/local/share/ca-certificates/whalias.crt
RUN update-ca-certificates
```

`curl --cacert` replaces the list for that one request. Use it when the request only talks to a `.wha.internal` name. After `update-ca-certificates`, curl no longer needs it.

### Node.js

Node keeps its own list and does not read the system bundle. `NODE_EXTRA_CA_CERTS` adds the Whalias certificate to the ones Node already trusts, so public HTTPS keeps working.

```yaml
volumes:
  - /etc/whalias/ca.pem:/usr/local/share/ca-certificates/whalias.crt:ro
environment:
  NODE_EXTRA_CA_CERTS: /usr/local/share/ca-certificates/whalias.crt
```

### Python

`requests` and many other libraries use `certifi`, not the system bundle. Pointing `REQUESTS_CA_BUNDLE` or `SSL_CERT_FILE` at the Whalias file alone makes public HTTPS from that container fail. Append the Whalias certificate to a copy of the certifi bundle, and point both variables at the copy.

```bash
python3 - <<'PY'
import shutil, certifi
shutil.copyfile(certifi.where(), "/tmp/whalias-ca-bundle.pem")
with open("/tmp/whalias-ca-bundle.pem", "a") as out, open("/usr/local/share/ca-certificates/whalias.crt") as extra:
    out.write("\n")
    out.write(extra.read())
PY
export REQUESTS_CA_BUNDLE=/tmp/whalias-ca-bundle.pem
export SSL_CERT_FILE=/tmp/whalias-ca-bundle.pem
```

### Java

The JVM reads `cacerts`, not the system bundle. Import the certificate when `keytool` is present. The usual store password is `changeit`. Older JDKs keep the file at `$JAVA_HOME/jre/lib/security/cacerts`. A read-only image has to do this when the image is built.

```bash
keytool -importcert -noprompt -alias whalias \
  -keystore "$JAVA_HOME/lib/security/cacerts" \
  -storepass changeit \
  -file /usr/local/share/ca-certificates/whalias.crt
```

## gRPC

Development gRPC servers usually run without encryption and speak only HTTP/2. To reach one over trusted HTTPS, add two labels. Write `h2c` in lowercase. Other values are ignored.

```yaml
labels:
  dev.whalias.http-port: "50051"
  dev.whalias.upstream: "h2c"
```

gRPC status and error messages reach the client unchanged. If the server does not speak HTTP/2, requests fail with `502 Bad Gateway`. Remove the `upstream` label for ordinary web servers. You can also skip the labels and connect without TLS, for example `grpcurl -plaintext grpc.payments.wha.internal:50051 list`.

## Recipes

### docker run

```bash
docker network create devnet
docker run -d --name hello-web --network devnet nginx:1.27-alpine
whalias open hello-web.wha.internal
```

`https://hello-web.wha.internal` uses the Whalias certificate and is forwarded to port 80. `http://hello-web.wha.internal` is port 80 directly.

### Compose project

A web app, an API, Postgres, and Redis, with no `ports:` mappings. The project name here is `bookstore`.

```yaml
services:
  web:
    image: node:22-alpine
    working_dir: /app
    volumes:
      - ./web:/app
    command: sh -c "npx serve -s . -l tcp://0.0.0.0:3000"
    environment:
      API_URL: http://api:8080

  api:
    image: golang:1.23-alpine
    working_dir: /app
    volumes:
      - ./api:/app
    command: go run ./cmd/server --addr 0.0.0.0:8080
    environment:
      DATABASE_URL: postgres://postgres:secret@db:5432/bookstore?sslmode=disable
      REDIS_ADDR: redis:6379
    depends_on:
      - db
      - redis

  db:
    image: postgres:17-alpine
    environment:
      POSTGRES_PASSWORD: secret
      POSTGRES_DB: bookstore

  redis:
    image: redis:7-alpine
```

From the Mac:

```bash
whalias open web.bookstore.wha.internal
curl https://api.bookstore.wha.internal/healthz
psql "postgres://postgres:secret@db.bookstore.wha.internal:5432/bookstore"
redis-cli -h redis.bookstore.wha.internal -p 6379 ping
```

### Vite and Astro

Vite uses port 5173 and Astro uses 4321. The `https://` link has no port number, and hot reload keeps working. Vite answers `403 Blocked request` to names it does not know, so allow `.wha.internal`.

```yaml
services:
  vite-ui:
    image: node:22-alpine
    working_dir: /app
    volumes:
      - ./ui:/app
    command: npx vite --host 0.0.0.0 --port 5173
    labels:
      dev.whalias.http-port: "5173"

  astro-docs:
    image: node:22-alpine
    working_dir: /app
    volumes:
      - ./docs:/app
    command: npx astro dev --host 0.0.0.0 --port 4321
    labels:
      dev.whalias.http-port: "4321"
```

```js
import { defineConfig } from 'vite';

export default defineConfig({
  server: {
    allowedHosts: ['.wha.internal'],
  },
});
```

```js
import { defineConfig } from 'astro/config';

export default defineConfig({
  vite: {
    server: {
      allowedHosts: ['.wha.internal'],
    },
  },
});
```

### gRPC

```yaml
services:
  grpc:
    image: golang:1.23-alpine
    working_dir: /app
    volumes:
      - .:/app
    command: go run ./cmd/payments-grpc --listen 0.0.0.0:50051
    labels:
      dev.whalias.http-port: "50051"
      dev.whalias.upstream: "h2c"
```

```bash
grpcurl grpc.payments.wha.internal:443 list
grpcurl -plaintext grpc.payments.wha.internal:50051 list
```

### nginx with your own certificate

`proxy` serves HTTPS with its own certificate, and Whalias passes connections through. `edge` serves your own domain on port 443 and plain HTTP on 8080, so its `.wha.internal` name gets the Whalias certificate. The project name here is `gateway`.

```yaml
services:
  proxy:
    image: nginx:1.27-alpine
    volumes:
      - ./certs:/certs:ro
      - ./nginx-tls.conf:/etc/nginx/conf.d/default.conf:ro

  edge:
    image: nginx:1.27-alpine
    volumes:
      - ./certs:/certs:ro
      - ./nginx-hybrid.conf:/etc/nginx/conf.d/default.conf:ro
    labels:
      dev.whalias.http-port: "8080"
```

`nginx-tls.conf` for `proxy` listens only on 443, so Whalias passes HTTPS through:

```nginx
server {
    listen 443 ssl;
    server_name proxy.gateway.wha.internal;
    ssl_certificate     /certs/tls.crt;
    ssl_certificate_key /certs/tls.key;
    location / { return 200 "served directly by container TLS\n"; }
}
```

`nginx-hybrid.conf` for `edge`:

```nginx
server {
    listen 8080;
    location / { return 200 "served through Whalias on 8080\n"; }
}
server {
    listen 443 ssl;
    server_name app.acme.test;
    ssl_certificate     /certs/app.acme.test.pem;
    ssl_certificate_key /certs/app.acme.test-key.pem;
    location / { return 200 "served by the container's own :443 TLS\n"; }
}
```

Find the `edge` container's address with `whalias ls` and add the domain to `/etc/hosts`:

```text
10.254.253.4  app.acme.test
```

`https://edge.gateway.wha.internal` uses the Whalias certificate and reaches port 8080. `https://app.acme.test` reaches nginx on port 443 with your certificate.
