#!/bin/bash
# Undoes setup.sh exactly. Must run as root. Safe to run more than once.
# Leaves the link database (in the user's Library) untouched.
#
#   1. Removes the "# BEGIN Hop" ... "# END Hop" block from /etc/hosts.
#   2. Unloads and deletes the com.hop.forwarder LaunchDaemon and deletes
#      Hop's files in /Library/Application Support/Hop.
#
# For testing, HOP_TEST_ROOT prefixes every file path and HOP_DRY_RUN=1
# prints system commands (launchctl, DNS flush) instead of running them.
set -euo pipefail
# Never fail silently: Hop shows this message to the user.
trap 'echo "teardown failed at line $LINENO" >&2' ERR

ROOT="${HOP_TEST_ROOT:-}"
HOSTS="$ROOT/etc/hosts"
HOP_DIR="$ROOT/Library/Application Support/Hop"
PLIST="$ROOT/Library/LaunchDaemons/com.hop.forwarder.plist"
LABEL="com.hop.forwarder"

sys() {
  if [[ -n "${HOP_DRY_RUN:-}" ]]; then echo "would run: $*"; else "$@"; fi
}

# --- 1. Hosts entry -------------------------------------------------------

if grep -qx '# BEGIN Hop' "$HOSTS" && grep -qx '# END Hop' "$HOSTS"; then
  TMP="$(mktemp)"
  awk '$0 == "# BEGIN Hop" { skip = 1; next }
       skip && $0 == "# END Hop" { skip = 0; next }
       !skip' "$HOSTS" > "$TMP"
  # Write in place to keep the file's owner and permissions.
  cat "$TMP" > "$HOSTS"
  rm -f "$TMP"
  echo "hosts: removed Hop entry"
else
  echo "hosts: no Hop entry"
fi

# --- 2. Forwarder ---------------------------------------------------------

sys /bin/launchctl bootout "system/$LABEL" 2>/dev/null || true
rm -f "$PLIST" "$HOP_DIR/hop-forwarder"
rmdir "$HOP_DIR" 2>/dev/null || true
echo "forwarder: removed"

sys /usr/bin/dscacheutil -flushcache
sys /usr/bin/killall -HUP mDNSResponder || true
echo "teardown complete"
