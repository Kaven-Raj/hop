<p align="center">
  <img src="docs/icon.png" width="128" alt="Hop's icon, a geometric hare's head">
</p>

<h1 align="center">Hop</h1>

<p align="center">Your own golinks, running locally on your Mac.</p>

Short links like `hop/docs` (or `h/docs`) for your Mac. Hop runs
[golink](https://github.com/tailscale/golink) locally, so your links never leave your laptop.

## Install

```bash
brew install --cask kaven-raj/hop/hop
```

If macOS won't open it the first time, go to System Settings → Privacy & Security and click
**Open Anyway**.

## Use

- Choose **Finish Setup…** from the menu bar hare and enter your password once. Then `hop/foo`
  works in your browser. In Safari, add a trailing slash: `hop/foo/`. (Setup adds `hop` and `h`
  to `/etc/hosts` and a small forwarder on `127.0.0.1:80`; **Advanced → Remove Setup…** undoes it.)
- Double-tap the right **⌘** key anywhere to open a link by name. Other shortcuts, like **⌥⌘H**,
  are under **Open Link Shortcut** in the menu. Pick a look for it, like Terminal or Retro, under
  **Launcher Theme**.
- **Share Links…** sends links to friends as a `.hop` file; opening one imports them.

Your links are stored in `~/Library/Application Support/Hop`.

## Limitations

- Needs macOS 13 or later.
- Currently tested with Safari and Chrome.
- Links live on this Mac only. Use **Share Links…** to share them with a friend.
- Setup needs port 80 on `127.0.0.1` to be free.

## Uninstall

Choose **Advanced → Remove Setup…** first, then `brew uninstall --cask hop`.

<details>
<summary>Already deleted Hop? Clean up by hand</summary>

```bash
sudo launchctl bootout system/com.hop.forwarder
sudo rm -f /Library/LaunchDaemons/com.hop.forwarder.plist
sudo rm -rf "/Library/Application Support/Hop"
sudo sed -i '' '/^# BEGIN Hop$/,/^# END Hop$/d' /etc/hosts
```

</details>

## Build from source

Needs the Xcode Command Line Tools and Go.

```bash
./scripts/build-app.sh
open build/Hop.app
```

`./scripts/package.sh` zips a release into `dist/`. golink is pinned in `scripts/build-golink.sh`,
with small patches in `scripts/golink-patches/`.
