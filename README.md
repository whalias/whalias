# Whalias

![Whalias](docs/logo.svg)

Whalias gives each Docker container a name under `wha.internal`, such as `web.myproject.wha.internal`, on every port that container listens on.

You need macOS, and Docker Desktop or OrbStack running.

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
