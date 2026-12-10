# Hop

A macOS menu bar app that runs a private [tailscale/golink](https://github.com/tailscale/golink)
server on your own Mac, so `go/foo` works in any browser and no link data leaves the laptop.

## Requirements

- macOS 13 or later
- Xcode or the Xcode Command Line Tools (`xcode-select --install`), with Swift 5.9 or later
- Go (any recent version, e.g. `brew install go`). The build script sets `GOTOOLCHAIN=auto`,
  so Go downloads the exact toolchain golink requires.

## Building and running Hop

```bash
./scripts/build-app.sh
open build/Hop.app
```

`build-app.sh` builds golink if needed, compiles Hop for arm64 and x86_64, merges them into a
universal binary, assembles `build/Hop.app` with golink inside it, and signs both ad hoc.
Pass `debug` to build a debug configuration.

Hop appears only in the menu bar (a hare icon). From the menu you can start and stop the
server, open golink's web UI, open the data folder, and view the server log in Console.

### Files

| What | Where |
| --- | --- |
| Link database | `~/Library/Application Support/Hop/golink.db` |
| Server PID file | `~/Library/Application Support/Hop/golink.pid` |
| Server log | `~/Library/Logs/Hop/golink.log` (rotated to `golink.log.1` at 5 MB) |

The server port (18080) is defined once, in `ServerConfig.port` in `Hop/Paths.swift`.

## Building golink

```bash
./scripts/build-golink.sh
```

This clones golink into `.build/golink-src`, checks out the pinned commit, builds
`./cmd/golink` for arm64 and amd64, merges them with `lipo` into `Hop/Resources/golink`, and
records the commit in `Hop/Resources/golink.commit`. It does nothing if the binary already
matches the pinned commit; pass `--force` to rebuild anyway.

### Updating golink

1. Find the new commit: `git ls-remote https://github.com/tailscale/golink HEAD`
2. Set `GOLINK_COMMIT` in `scripts/build-golink.sh` to it.
3. Run `./scripts/build-golink.sh` (the changed commit triggers a rebuild).

## Running golink by hand

```bash
mkdir -p ~/Library/Application\ Support/Hop
Hop/Resources/golink -dev-listen 127.0.0.1:18080 \
  -sqlitedb ~/Library/Application\ Support/Hop/golink.db
```

Then open <http://127.0.0.1:18080/>.

## How Hop runs golink

Hop runs golink unmodified, in its local dev mode:

- **Storage:** links are kept in the SQLite file passed with `-sqlitedb` and persist across
  restarts. golink only uses a temporary database when `-sqlitedb` is empty.
- **Network:** golink listens only on the `-dev-listen` address (`127.0.0.1:18080`). Dev mode
  skips Tailscale entirely, so it makes no outbound connections.
- **Owner:** golink records every link as owned by `foo@example.com`, its built-in local
  user. Adding, editing and deleting links all work normally.
- **Backups:** `/.export` returns every link as one JSON object per line.
