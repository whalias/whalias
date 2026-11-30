# Build the macOS app

The release is Whalias.app. This builds it and does not install it:

```sh
app/macos/build.sh
```

The result is `app/macos/.build/Whalias.app`. Open that copy. The first launch installs Whalias, asks for your password, and macOS then asks again to trust the Whalias certificate.

Docker Hub is the image. In Settings, choose a folder on this Mac when you want the app to build the controller from a clone. That folder has to contain the Dockerfile at the root of this repository.

`app/macos/package-dmg.sh` builds the same app and an unsigned disk image, `app/macos/.build/Whalias-0.1.0-arm64.dmg`.

`host/macos/build-wireguard.sh` rebuilds the bundled `wireguard-go` and `wg` from the commits in [WIREGRD-PINS.md](../host/macos/WIREGRD-PINS.md). Run it before `build.sh` when those binaries are missing.
