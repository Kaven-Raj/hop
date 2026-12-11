# Hop

A macOS menu bar app that runs a private [tailscale/golink](https://github.com/tailscale/golink)
server on your own Mac, so `hop/foo` (or `h/foo`) opens your links and no link data leaves the
laptop.

## Building

Requires macOS 13+, the Xcode Command Line Tools (`xcode-select --install`) and Go
(`brew install go`; the build fetches whatever Go version golink needs).

```bash
./scripts/build-app.sh
open build/Hop.app
```

This produces a universal, ad hoc signed `build/Hop.app` with golink bundled inside.

## Setting up hop/

Until setup runs, golink is at <http://127.0.0.1:18080/>. Choose **Finish Setup…** from the
menu and enter your admin password once. Hop then:

1. Adds `127.0.0.1 hop h` to `/etc/hosts`, between `# BEGIN Hop` and `# END Hop` markers.
2. Installs a LaunchDaemon, `com.hop.forwarder`, which listens on `127.0.0.1:80` and relays
   connections to golink. The forwarder runs as the unprivileged `nobody` user.

Hop itself never runs as root, and nothing listens on anything but `127.0.0.1`.

Browsers treat a bare word as a search until they know it's a site. Chrome learns after you
open `http://hop/` once (Hop does this for your default browser after setup). Safari never
learns, so add a trailing slash there: `hop/foo/`.

Or press ⌥⌘H in any app to open a link by name. Change the shortcut under **Open Link Shortcut**
in the menu.

**Advanced → Remove Setup…** undoes both changes and leaves your links alone.

If you delete Hop without removing setup first, clean up by hand:

```bash
sudo launchctl bootout system/com.hop.forwarder
sudo rm -f /Library/LaunchDaemons/com.hop.forwarder.plist
sudo rm -rf "/Library/Application Support/Hop"
sudo sed -i '' '/^# BEGIN Hop$/,/^# END Hop$/d' /etc/hosts
```

## Data

| What | Where |
| --- | --- |
| Links | `~/Library/Application Support/Hop/golink.db` |
| Server log | `~/Library/Logs/Hop/golink.log` |

**Share Links…** in the menu saves or sends the links you pick as a `.hop` file. Opening one
(or **Import Links…**) previews what it adds before anything changes. Share with Select All
doubles as a backup.

golink shows every link as owned by `foo@example.com`, its built-in local user.

## Development

- **Port:** 18080, set once in `ServerConfig.port` (`Hop/Paths.swift`). Run Finish Setup…
  again after changing it.
- **Updating golink:** set `GOLINK_COMMIT` in `scripts/build-golink.sh` to a new commit
  (`git ls-remote https://github.com/tailscale/golink HEAD`) and rebuild. Small patches in
  `scripts/golink-patches/` are applied on top; the build stops if one no longer applies.
