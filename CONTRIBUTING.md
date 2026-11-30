# Contributing to Whalias

Issues and pull requests are welcome at [github.com/whalias/whalias](https://github.com/whalias/whalias). Read this before opening either.

## Legal

A person must complete a Contributor License Agreement (CLA) before a change can be accepted. The maintainer provides the CLA when a pull request is opened.

## Reporting issues

1. Search [existing issues](https://github.com/whalias/whalias/issues) (open and closed).
2. Include what you expected and what happened. For a macOS problem, include the macOS version and whether Docker Desktop or OrbStack is running.

## Development setup

You need [Go](https://go.dev/dl/) 1.26, which is the version in `go.mod`.

```bash
git clone https://github.com/whalias/whalias.git
cd whalias
go test ./...
```

## Pull requests

- Keep changes focused. Do not mix unrelated refactors with a bug fix.
- Add or update tests when behavior changes.
- Run `go test ./...` from the repository root.

## Code of conduct

See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## License

Contributions are under the [Apache License 2.0](LICENSE.txt).
