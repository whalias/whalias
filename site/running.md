# Running Whalias

The Whalias app shows your container names, tells you when something needs attention, and holds the settings. The `whalias` command gives you the same names in the terminal.

Linux and Windows support, including the command, is planned. This page describes the Mac app.

## Window and menu bar

Names keep working with the window closed. The Whalias container in Docker and a small background helper on the Mac do the work.

| When you | What happens | Names keep working? |
| --- | --- | --- |
| Close the window or quit (Cmd+W, Cmd+Q) | The window and Dock icon go away. Whalias stays in the menu bar. | Yes |
| Log out or restart the Mac | Whalias starts again when Docker does. | Yes, once Docker is running |
| Choose Shutdown Whalias | After you confirm, Whalias removes its container and quits. | No, until you open Whalias again |

When you open Whalias, it starts Docker Desktop or OrbStack if needed, then starts its container and reconnects. That does not need your password. You are asked for one only when part of the setup needs repair.

The status pill reads `All set` when everything is working. Otherwise it names the problem, such as `Docker is not running` or `Tunnel is down`. Click it to see Docker, Controller, Tunnel, and Name lookups.

Names are every `.wha.internal` name, grouped by Compose project. A container that is not part of a project gets its own card. Names that serve a website are links. Names for services such as PostgreSQL or Redis are plain text. The copy button copies a name.

The Controller menu can Start, Stop, Restart, and Recreate the Whalias container. None of those ask for a password.

The menu bar has the current status, up to five container links, Open Whalias, Settings, and Shutdown Whalias.

## Settings

General:

- Image: Docker Hub is recommended for regular use and downloads `docker.io/whalias/whalias`. A folder on this Mac is for development of a Whalias image built on this Mac, and is not normally needed. Choosing a folder adds Rebuild to the Controller menu.
- Hosts-file fallback: off by default. Turn it on if a VPN or the browser's secure DNS stops `.wha.internal` names from resolving. Whalias asks for your password, then writes the current names into `/etc/hosts`. That list does not update by itself, so turn the setting off and on again after you add containers.
- Start Whalias when you log in: on by default. This only affects the window and menu bar icon. Names work either way.
- Show menu bar icon as full color: uses the colored whale.
- Shutdown Whalias: removes the Whalias container and quits.

Maintenance:

- Repair puts back anything from setup that is missing or broken. It asks for your password.
- Restart tunnel reconnects the Mac to the containers. Usually no password.
- Trust CA and Remove CA trust add or remove the certificate. If you remove it, Repair leaves it out until you choose Trust CA again.
- Technical details show which Docker engine Whalias is using and how the helper is doing.
- Uninstall removes Whalias from the Mac and from Docker. See [Installation](install.md).

## Command line

Setup installs `whalias`. It has four commands.

| Command | What it does |
| --- | --- |
| `whalias ls` | Lists container names, the container each belongs to, and its link if it has one. |
| `whalias ls --json` | The same list as JSON. |
| `whalias open <name>` | Opens the name's link in the browser. Use the full name, for example `whalias open web.myproject.wha.internal`. |
| `whalias ca` | Prints `/etc/whalias/ca.pem` and the public certificate. `whalias ca > ca.pem` saves the certificate. See [Calling HTTPS from a container](containers.md#calling-https-from-a-container). |
| `whalias uninstall` | Removes Whalias after asking for your password. |

If a Compose service is scaled to more than one container, the service name belongs to all of them, and `whalias open` stops with `<name> is listed more than once`. Use one container's own name, such as `myproject-web-2.wha.internal`.

`ADDRESS` in `whalias ls` is the container's Whalias address, which stays the same when you recreate the container. `DNAT` is its current address inside Docker. A dash means there is no value, for example a database with no link.

`whalias ls --json` uses `schemaVersion` 1. `names` is sorted by name and can be empty. `source` is `"compose"` for a `<service>.<project>` name and `"container"` for a name made from the container name. `dnat` is left out when the container is stopped or Whalias cannot reach it. `url` and `certificate` appear only for names with a link. `certificate` is `"whalias"` when Whalias provides the HTTPS certificate, or `"container"` when the container serves its own on port 443.

```json
{
  "schemaVersion": 1,
  "names": [
    {
      "name": "web.myproject.wha.internal",
      "container": "myproject-web-1",
      "source": "compose",
      "running": true,
      "address": "10.254.253.1",
      "dnat": "172.18.0.3",
      "url": "https://web.myproject.wha.internal",
      "certificate": "whalias"
    }
  ]
}
```

## Troubleshooting

`Docker is not running` or `Docker was not found`: start Docker Desktop or OrbStack. If you have both, check `docker context show`. If you switch engines after installing, click Repair so Whalias moves to the new one.

`Controller is missing` or `Controller is not running`: use the button next to Controller. Start brings the container back. Repair creates it again if it was removed.

`Controller name is taken`: another container is already called `whalias`, and Whalias will not touch a container it did not create. Rename or remove that container, then click Repair.

`Tunnel is down` or `Name lookups are missing`: click Restart tunnel. If the problem stays, click Repair.

A new container has no link yet: Whalias looks for a website after the container starts. The link can take up to about 15 seconds. See the next two items if it still does not appear.

The site does not load, or the name has no link: many dev servers, including Vite, Flask, Django, and Rails, listen only on 127.0.0.1 inside the container. Have the server listen on `0.0.0.0`, for example `vite --host 0.0.0.0`.

A `docker run` container has no working name: a plain `docker run` uses Docker's default network, which Whalias does not use. Create a network and run the container on it: `docker network create devnet`, then `docker run --network devnet ...`. Compose creates a network for you.

Names stop working on a VPN: some VPNs, such as Zscaler, GlobalProtect, and Cisco AnyConnect, and some browser secure DNS settings skip Whalias. Turn on Hosts-file fallback, and turn it off and on again after you add containers.

Logs: `docker logs whalias` shows the container. The helper writes `/var/log/whalias/tunnel.log`.
