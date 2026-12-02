# Whalias

[![Docs](https://img.shields.io/badge/docs-whalias.dev-111827)](https://whalias.dev)
[![macOS](https://img.shields.io/badge/macOS-26%2B%20Apple%20Silicon-black)](https://whalias.dev/install.html)
[![Release](https://img.shields.io/github/v/release/whalias/whalias)](https://github.com/whalias/whalias/releases/latest)
[![License](https://img.shields.io/badge/license-Apache%202.0-blue)](LICENSE.txt)

![Whalias](docs/logo.svg)

Whalias gives each Docker container a name under `.wha.internal`, such as `web.myproject.wha.internal`, its own address, and HTTPS the browser trusts. Several projects can use the same port at once.

Documentation is at [whalias.dev](https://whalias.dev).

You need macOS 26 or later on Apple Silicon, and Docker Desktop or OrbStack running. Linux and Windows are planned.

## Homebrew

```bash
brew install --cask whalias/tap/whalias
```

Open Whalias. The first launch asks for your password, and macOS then asks again to trust the Whalias certificate. After that, the names work.

## GitHub release

1. Download `Whalias.dmg` from the [latest release](https://github.com/whalias/whalias/releases/latest).
2. Open the disk image and drag Whalias to Applications.
3. Open Whalias. If macOS blocks it, go to System Settings, Privacy & Security, and choose Open Anyway. When that button is unavailable, run this on the copy in Applications, then open it from there:

   ```bash
   sudo xattr -dr com.apple.quarantine /Applications/Whalias.app
   ```
4. The first launch asks for your password, and macOS then asks again to trust the Whalias certificate. After that, the names work.

## Uninstall

Choose Uninstall in the Whalias window, or run `whalias uninstall`.

For a Homebrew install you can also run:

```bash
brew uninstall --cask whalias
```

Dragging Whalias to the Trash does not run cleanup. The background helper removes Whalias the next time it starts, usually when you restart the Mac. The Docker container, bridge, and volume are removed only if Docker is running then. Uninstall in the window does it immediately.

## License and community

- License: [Apache License 2.0](LICENSE.txt)
- Third-party acknowledgments: [THIRD_PARTY.md](THIRD_PARTY.md)
- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Code of conduct: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- Authors: [AUTHORS.md](AUTHORS.md)
- Contributors: [CONTRIBUTORS.md](CONTRIBUTORS.md)
- Changelog: [CHANGELOG.md](CHANGELOG.md)
