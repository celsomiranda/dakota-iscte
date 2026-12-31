#!/usr/bin/env bash
# Smoke test run inside the final image: every plugin file NetworkManager
# loads must exist and resolve its libraries, and the SAML browser callback
# must reach gpclient through the system-wide MIME defaults.
# Usage: podman run --rm -v ./tests:/tests:ro IMAGE bash /tests/validate-image.sh
set -euo pipefail

NM_PLUGIN_DIR="${NM_PLUGIN_DIR:-/usr/lib/x86_64-linux-gnu/NetworkManager}"
failures=0
pass() { printf 'PASS %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*" >&2; failures=$((failures + 1)); }
check() { local desc="$1"; shift; if "$@" >/dev/null 2>&1; then pass "$desc"; else fail "$desc"; fi; }

echo '== Dependencies'
name_file=/usr/lib/NetworkManager/VPN/nm-gpclient-service.name
check "NetworkManager VPN descriptor $name_file" test -f "$name_file"
# libnm resolves a relative plugin= against NetworkManager's plugin directory.
while IFS='=' read -r key value; do
  case "$key" in plugin|program|auth-dialog) ;; *) continue ;; esac
  path="$value"
  [[ "$path" == /* ]] || path="$NM_PLUGIN_DIR/$path"
  check "descriptor $key -> $path" test -e "$path"
done < <(sed 's/[[:space:]]*=[[:space:]]*/=/' "$name_file" 2>/dev/null || true)

shopt -s nullglob
binaries=(/usr/bin/gpclient /usr/bin/gpauth "$NM_PLUGIN_DIR"/libnm-*gpclient*.so
          /usr/lib/python3*/site-packages/sdbus/sd_bus_internals*.so)
shopt -u nullglob
if [[ ${#binaries[@]} -ge 6 ]]; then
  pass "found ${#binaries[@]} ELF objects"
else
  fail "expected at least 6 ELF objects, found ${#binaries[@]}"
fi
for bin in "${binaries[@]}"; do
  if missing="$(ldd "$bin" 2>&1 | grep 'not found')"; then
    fail "$bin has unresolved libraries: $missing"
  else
    pass "$bin libraries resolve"
  fi
done

check 'gpclient --version' gpclient --version
check 'gpauth --version' gpauth --version
check 'python: import sdbus' python3 -c 'import sdbus'
check 'python: Gtk 3 (auth dialog)' python3 -c \
  'import gi; gi.require_version("Gtk", "3.0"); from gi.repository import Gtk'
check 'vpnc-script executable' test -x /usr/share/vpnc-scripts/vpnc-script
check 'D-Bus policy' test -f /usr/share/dbus-1/system.d/nm-gpclient.conf
check 'D-Bus service' test -f \
  /usr/share/dbus-1/system-services/org.freedesktop.NetworkManager.gpclient.service
check 'systemd unit' test -f /usr/lib/systemd/system/nm-gpclient.service

echo '== Callback'
desktop=/usr/share/applications/gpgui.desktop
check "$desktop" test -f "$desktop"
if command -v desktop-file-validate >/dev/null 2>&1; then
  check "desktop-file-validate $desktop" desktop-file-validate "$desktop"
fi
if grep -q CALLBACK <<<"$(gpclient launch-gui --help 2>&1)"; then
  pass 'gpclient launch-gui accepts a CALLBACK argument'
else
  fail 'gpclient launch-gui does not accept a CALLBACK argument'
fi
# Resolve the handler the way GNOME and browsers do (GIO over the XDG dirs),
# so a later layer overriding the MIME defaults is caught, not just a grep.
if handler="$(python3 - <<'PY' 2>&1
import gi
gi.require_version("Gio", "2.0")
from gi.repository import Gio
app = Gio.AppInfo.get_default_for_uri_scheme("globalprotectcallback")
if app is None:
    raise SystemExit("no default handler")
print(app.get_id(), app.get_commandline(), sep="\t")
PY
)"; then
  id="${handler%%$'\t'*}" cmd="${handler#*$'\t'}"
  if [[ "$id" == gpgui.desktop ]]; then
    pass "globalprotectcallback -> $id"
  else
    fail "globalprotectcallback resolves to $id, expected gpgui.desktop"
  fi
  if [[ "$cmd" == '/usr/bin/gpclient launch-gui %u' ]]; then
    pass "handler runs: $cmd"
  else
    fail "handler runs '$cmd'"
  fi
else
  fail "globalprotectcallback has no default handler: $handler"
fi

if ((failures)); then
  printf '\n%d check(s) failed\n' "$failures" >&2
  exit 1
fi
printf '\nAll checks passed\n'
