#!/bin/bash
# Makes http://go/ reach Hop's local golink server. Must run as root.
# Safe to run more than once.
#
#   1. Adds "127.0.0.1 go" to /etc/hosts between "# BEGIN Hop" and
#      "# END Hop" markers, unless /etc/hosts already has an entry for "go".
#   2. Installs hop-forwarder and a LaunchDaemon (com.hop.forwarder). launchd
#      listens on 127.0.0.1:80 and hands connections to hop-forwarder, which
#      runs as the unprivileged "nobody" user and relays them to
#      127.0.0.1:<port>. launchd starts it again at every boot.
#
# Why not a pf rdr rule? On some Macs a system component sets
# "set skip on lo0", so pf never sees loopback traffic and the rule has no
# effect. The launchd socket works regardless.
#
# Usage: setup.sh <port>
#
# For testing, HOP_TEST_ROOT prefixes every file path and HOP_DRY_RUN=1
# prints system commands (launchctl, DNS flush) instead of running them.
set -euo pipefail
# Never fail silently: Hop shows this message to the user.
trap 'echo "setup failed at line $LINENO" >&2' ERR

PORT="${1:-}"
if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( PORT < 1 || PORT > 65535 )); then
  echo "usage: $0 <port>" >&2
  exit 64
fi

ROOT="${HOP_TEST_ROOT:-}"
HOSTS="$ROOT/etc/hosts"
HOP_DIR_REAL="/Library/Application Support/Hop"
HOP_DIR="$ROOT$HOP_DIR_REAL"
FORWARDER_SRC="$(cd "$(dirname "$0")" && pwd)/hop-forwarder"
PLIST="$ROOT/Library/LaunchDaemons/com.hop.forwarder.plist"
LABEL="com.hop.forwarder"

sys() {
  if [[ -n "${HOP_DRY_RUN:-}" ]]; then echo "would run: $*"; else "$@"; fi
}

fail() {
  echo "error: $*" >&2
  exit 1
}

# --- Checks (before changing anything) -------------------------------------

[[ -x "$FORWARDER_SRC" ]] || fail "hop-forwarder is missing from the app"

# Stop an earlier copy of the forwarder so its socket doesn't count as busy.
sys /bin/launchctl bootout "system/$LABEL" 2>/dev/null || true

# lsof exits 1 when nothing is listening, which is the normal case.
OWNER="$( { /usr/sbin/lsof -nP -iTCP:80 -sTCP:LISTEN -Fc 2>/dev/null || true; } | sed -n 's/^c//p' | head -1)"
[[ -z "$OWNER" ]] || fail "port 80 is already in use by $OWNER"

# --- 1. Hosts entry -------------------------------------------------------

has_go_entry() {
  # True if any non-comment line maps a name "go" (case-insensitive).
  awk '{ sub(/#.*/, "") } NF >= 2 { for (i = 2; i <= NF; i++) if (tolower($i) == "go") found = 1 }
       END { exit !found }' "$HOSTS"
}

if grep -qx '# BEGIN Hop' "$HOSTS"; then
  echo "hosts: Hop entry already present"
elif has_go_entry; then
  echo "hosts: existing entry for go left unchanged"
else
  # Start on a new line if the file doesn't end with one.
  if [[ -s "$HOSTS" && -n "$(tail -c1 "$HOSTS")" ]]; then echo >> "$HOSTS"; fi
  printf '# BEGIN Hop\n127.0.0.1\tgo\n# END Hop\n' >> "$HOSTS"
  echo "hosts: added go -> 127.0.0.1"
fi

# --- 2. Forwarder ---------------------------------------------------------

mkdir -p "$HOP_DIR" "$(dirname "$PLIST")"
chmod 755 "$HOP_DIR"
cp "$FORWARDER_SRC" "$HOP_DIR/hop-forwarder"
chmod 755 "$HOP_DIR/hop-forwarder"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$HOP_DIR_REAL/hop-forwarder</string>
		<string>$PORT</string>
	</array>
	<key>UserName</key>
	<string>nobody</string>
	<key>GroupName</key>
	<string>nobody</string>
	<key>Sockets</key>
	<dict>
		<key>Listener</key>
		<dict>
			<key>SockNodeName</key>
			<string>127.0.0.1</string>
			<key>SockServiceName</key>
			<string>80</string>
			<key>SockType</key>
			<string>stream</string>
			<key>SockFamily</key>
			<string>IPv4</string>
		</dict>
	</dict>
</dict>
</plist>
EOF
chmod 644 "$PLIST"

if [[ -z "$ROOT" ]]; then
  chown root:wheel "$HOP_DIR" "$HOP_DIR/hop-forwarder" "$PLIST"
fi

sys /bin/launchctl bootstrap system "$PLIST"
echo "forwarder: 127.0.0.1:80 -> 127.0.0.1:$PORT"

sys /usr/bin/dscacheutil -flushcache
sys /usr/bin/killall -HUP mDNSResponder || true
echo "setup complete"
