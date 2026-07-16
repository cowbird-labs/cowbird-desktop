#!/usr/bin/env bash
# generate.sh — regenerate the screenshots/ set by driving the real app.
#
# Builds cowbird, brings up an isolated sandbox (virtual X display, throwaway
# in-memory Vault dev server, private DBus session with its own GNOME keyring,
# scratch $HOME), seeds the Vault with demo data, then drives the GUI with
# xdotool and captures each scene in dark and light themes.
#
# Nothing touches your real config, keyring, or Vault: the app runs with
# HOME/XDG_* pointed at a scratch directory and connects to a `vault server
# -dev` that forgets everything on exit.
#
# Usage:            scripts/screenshots/generate.sh
# Requirements:     Xvfb, xdotool, ImageMagick (import), vault,
#                   dbus-run-session, gnome-keyring-daemon
# Output:           screenshots/<scene>-{dark,light}.png
#
# Coordinate notes: the virtual screen is 1280x900 and the main window is
# 900x600, centered at (190,150). All click targets below are (x y) arrays in
# root (screen) space and assume those sizes. If window sizes or layouts
# change, retune the constants in the CLICK TARGETS section.

set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="$REPO/screenshots"

DPY="${COWBIRD_SHOTS_DISPLAY:-:93}"
VAULT_PORT="${COWBIRD_SHOTS_VAULT_PORT:-8213}"
VAULT_LOCAL="http://127.0.0.1:$VAULT_PORT"

UNLOCK_PW="correct-horse-battery"   # identity unlock password (seeder + UI)
KEYRING_PW="screenshots"            # scratch GNOME keyring password
DEMO_USER="demo"
DEMO_PASS="demopass"

# Fake directory entries so the share dialog has recipients. Opaque UUIDs,
# random public keys — display-only, nothing can decrypt with them.
ENTITY_ANTHONY="7c33f31e-9f9c-45c4-9138-e0e11a5f101a"
ENTITY_AUBRY="2b9f41c7-88a1-4c5e-9d3a-7f6e5d4c3b2a"
ENTITY_PAUL="c1a2e3d4-5f60-4718-9293-a4b5c6d7e8f9"

# WORK must be a SHORT path: the keyring and wayland sockets live under
# XDG_RUNTIME_DIR and unix socket paths are limited to ~108 bytes. A deep
# path makes gnome-keyring fail with a misleading "Address already in use".
WORK="$(mktemp -d /tmp/cbshots.XXXXXX)"
chmod 700 "$WORK"
HOME_DIR="$WORK/home"

# ---------------------------------------------------------------- cleanup ---
APP_PID=""
SESSION_PID=""
VAULT_PID=""
XVFB_PID=""

cleanup() {
  [ -n "$APP_PID" ] && kill "$APP_PID" 2>/dev/null || true
  [ -n "$SESSION_PID" ] && kill "$SESSION_PID" 2>/dev/null || true
  [ -n "$VAULT_PID" ] && kill "$VAULT_PID" 2>/dev/null || true
  [ -n "$XVFB_PID" ] && kill "$XVFB_PID" 2>/dev/null || true
  # Killing dbus-run-session does not reap everything it spawned: the inner
  # bash keepalive and dbus-activated daemons (gvfsd, portals) live on. Kill
  # anything whose command line references the work dir. (Our own command
  # line says generate.sh, not $WORK, so this is self-safe.)
  pkill -f "$WORK" 2>/dev/null || true
  sleep 0.5
  # Session daemons fuse-mount portal/gvfs dirs into the runtime dirs.
  for m in "$WORK"/rt-*/doc "$WORK"/rt-*/gvfs; do
    fusermount -u "$m" 2>/dev/null || true
  done
  rm -rf "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

# ------------------------------------------------------------------ helpers -
need() { command -v "$1" >/dev/null || { echo "missing dependency: $1" >&2; exit 1; }; }

click() { # click X Y [sleep]
  DISPLAY=$DPY xdotool mousemove "$1" "$2" click 1
  sleep "${3:-0.6}"
}

typestr() { # typestr TEXT [sleep]
  DISPLAY=$DPY xdotool type --delay 20 "$1"
  sleep "${2:-0.3}"
}

key() { DISPLAY=$DPY xdotool key "$1"; sleep "${2:-0.4}"; }

wheel_down() { # wheel_down X Y COUNT
  DISPLAY=$DPY xdotool mousemove "$1" "$2"
  for _ in $(seq 1 "$3"); do DISPLAY=$DPY xdotool click 5; sleep 0.1; done
  sleep 0.5
}

shot() { # shot WINDOW-NAME-REGEX OUTFILE — captures just that window
  local wid
  wid=$(DISPLAY=$DPY xdotool search --name "$1" | head -1)
  [ -n "$wid" ] || { echo "no window matching '$1'" >&2; exit 1; }
  DISPLAY=$DPY import -window "$wid" "$2"
  echo "  captured $(basename "$2")"
}

write_config() {
  # Rewritten before each pass so both passes start from identical settings.
  mkdir -p "$HOME_DIR/.config/cowbird"
  cat > "$HOME_DIR/.config/cowbird/config.toml" <<EOF
[vault]
address = "$VAULT_LOCAL"
mount_path = "cowbird"
auth_method = "Username & Password"
request_timeout = "10s"

[generator]
mode = "password"
length = 20
lower = true
upper = true
digits = true
symbols = true
exclude_ambiguous = false
words = 5
separator = "-"
capitalize = true
include_number = true

[ui]
system_tray = false
auto_lock = false
clipboard_clear = false
EOF
}

sandbox_env() { # sandbox_env RUNTIME-DIR CMD... — run CMD inside the sandbox env
  local rt="$1"; shift
  env -u WAYLAND_DISPLAY -u DBUS_SESSION_BUS_ADDRESS \
    HOME="$HOME_DIR" XDG_CONFIG_HOME="$HOME_DIR/.config" \
    XDG_RUNTIME_DIR="$rt" DISPLAY="$DPY" LIBGL_ALWAYS_SOFTWARE=1 \
    "$@"
}

# ------------------------------------------------------------ click targets -
# (x y) pairs in root coordinates; expanded as "${NAME[@]}" into click.
# Main window 900x600 at (190,150). Menu popup anchors under the burger.
BTN_NEW=(212 171);           BTN_LOCK=(291 171);         BTN_MENU=(1067 171)
ROW0=(278 294)                                    # first list row (reddit)
MENU_GENERATE=(994 207);     MENU_CHANGE_PW=(994 246);   MENU_ROTATE=(994 285)
MENU_EXPORT_KEY=(994 324);   MENU_IMPORT=(994 363);      MENU_EXPORT=(994 402)
MENU_LABELS=(994 486)
NEWITEM_CANCEL=(595 574)
DETAIL_SCROLL=(798 450)                           # pointer parking spot for wheel
SHARE_BUTTON=(798 675)                            # Share… after scrolling to bottom
SHAREDLG_CANCEL=(595 487)
IMPORT_SELECT=(699 467);     IMPORT_CANCEL=(573 507)
EXPORT_SELECT=(676 428);     EXPORT_CANCEL=(588 545)
GEN_RADIO_PASSPHRASE=(570 283); GEN_CLOSE=(639 651)
CHANGEPW_CANCEL=(639 606);   ROTATE_CANCEL=(639 615);    EXPORTKEY_CANCEL=(639 616)
LABELS_CANCEL=(595 631)
# Unlock window 380x360 at (450,270).
UNLOCK_ENTRY=(640 441);      UNLOCK_CONN_SETTINGS=(733 603)
# Setup window 440x500 at (420,200).
SETUP_ADDRESS=(698 226);     SETUP_METHOD=(698 304);     SETUP_METHOD_TOKEN=(571 377)
SETUP_FIELD1=(640 387);      SETUP_FIELD2=(640 464);     SETUP_CONNECT=(640 510)
# GNOME keyring "create keyring" prompt (top-left of the screen).
KEYRING_FIELD1=(486 91);     KEYRING_FIELD2=(486 131);   KEYRING_CONTINUE=(778 181)

# --------------------------------------------------------------- one pass ---
run_pass() { # run_pass dark|light
  local theme="$1"
  echo "=== $theme pass ==="

  local rt="$WORK/rt-$theme"
  mkdir -p "$rt" && chmod 700 "$rt"

  write_config
  # Fresh keyring each pass so the flow is deterministic (always the same
  # "create keyring" prompt, then the app's setup window asking for creds).
  rm -rf "$HOME_DIR/.local/share/keyrings"

  # The Fyne theme variant follows the desktop color-scheme via the XDG
  # portal (it overrides FYNE_THEME), so set the preference in the sandbox
  # dconf. gsettings needs a session bus of its own to reach dconf.
  sandbox_env "$rt" dbus-run-session -- \
    gsettings set org.gnome.desktop.interface color-scheme "prefer-$theme" 2>/dev/null

  # Persistent session bus + unlocked keyring for the whole pass. The
  # keepalive is a tail on the bus file (not `sleep infinity`) so its
  # command line references the work dir and cleanup's pkill can find it.
  local busfile="$WORK/bus-$theme"
  # shellcheck disable=SC2016 # $DBUS_SESSION_BUS_ADDRESS must expand in the child shell
  sandbox_env "$rt" dbus-run-session -- bash -c '
    echo "$DBUS_SESSION_BUS_ADDRESS" > '"$busfile"'
    eval "$(printf %s "'"$KEYRING_PW"'" | gnome-keyring-daemon --unlock --replace --components=secrets)"
    exec tail -f '"$busfile"'
  ' &
  SESSION_PID=$!
  for _ in $(seq 1 20); do [ -s "$busfile" ] && break; sleep 0.5; done
  [ -s "$busfile" ] || { echo "session bus did not come up" >&2; exit 1; }

  sandbox_env "$rt" env DBUS_SESSION_BUS_ADDRESS="$(cat "$busfile")" \
    "$WORK/cowbird" > "$WORK/app-$theme.log" 2>&1 &
  APP_PID=$!
  sleep 5

  # Setup window (address/mount/method prefilled from config; creds absent
  # because the keyring is fresh). Fill creds and connect.
  click "${SETUP_FIELD1[@]}" 0.3; typestr "$DEMO_USER"
  click "${SETUP_FIELD2[@]}" 0.3; typestr "$DEMO_PASS"
  click "${SETUP_CONNECT[@]}" 2
  # Saving the credentials triggers the keyring-creation prompt.
  click "${KEYRING_FIELD1[@]}" 0.3; typestr "$KEYRING_PW"
  click "${KEYRING_FIELD2[@]}" 0.3; typestr "$KEYRING_PW"
  click "${KEYRING_CONTINUE[@]}" 4

  # Unlock window (identity already exists — the seeder created it).
  shot "Unlock Cowbird" "$OUT/unlock-$theme.png"
  click "${UNLOCK_ENTRY[@]}" 0.3; typestr "$UNLOCK_PW"
  key Return 5

  # --- main-window scenes ---
  click "${ROW0[@]}" 1.2
  shot '^Cowbird$' "$OUT/item-view-$theme.png"

  click "${BTN_NEW[@]}" 1
  shot '^Cowbird$' "$OUT/item-new-$theme.png"
  click "${NEWITEM_CANCEL[@]}" 0.8

  # Share dialog: scroll the reddit detail to the bottom so the Share… button
  # (last element of the pane) sits just above the action bar.
  wheel_down "${DETAIL_SCROLL[@]}" 12
  click "${SHARE_BUTTON[@]}" 1.5
  shot '^Cowbird$' "$OUT/item-share-$theme.png"
  click "${SHAREDLG_CANCEL[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_IMPORT[@]}" 1
  click "${IMPORT_SELECT[@]}" 0.6
  shot '^Cowbird$' "$OUT/items-import-$theme.png"
  key Escape 0.4; click "${IMPORT_CANCEL[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_EXPORT[@]}" 1
  click "${EXPORT_SELECT[@]}" 0.6
  shot '^Cowbird$' "$OUT/items-export-$theme.png"
  key Escape 0.4; click "${EXPORT_CANCEL[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_GENERATE[@]}" 1.2
  shot '^Cowbird$' "$OUT/generator-password-$theme.png"
  click "${GEN_RADIO_PASSPHRASE[@]}" 1
  shot '^Cowbird$' "$OUT/generator-passphrase-$theme.png"
  click "${GEN_CLOSE[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_CHANGE_PW[@]}" 1
  shot '^Cowbird$' "$OUT/unlock-password-change-$theme.png"
  click "${CHANGEPW_CANCEL[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_ROTATE[@]}" 1
  shot '^Cowbird$' "$OUT/key-rotate-$theme.png"
  click "${ROTATE_CANCEL[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_EXPORT_KEY[@]}" 1
  shot '^Cowbird$' "$OUT/key-export-$theme.png"
  click "${EXPORTKEY_CANCEL[@]}" 0.8

  click "${BTN_MENU[@]}" 0.8; click "${MENU_LABELS[@]}" 1
  shot '^Cowbird$' "$OUT/labels-management-$theme.png"
  click "${LABELS_CANCEL[@]}" 0.8

  # Lock, then stage the connection-settings scene with a display-only
  # example server (nothing is submitted).
  click "${BTN_LOCK[@]}" 3
  click "${UNLOCK_CONN_SETTINGS[@]}" 2
  click "${SETUP_ADDRESS[@]}" 0.3
  key ctrl+a 0.2; key Delete 0.2
  typestr "https://vault.example.net:8200"
  click "${SETUP_METHOD[@]}" 0.6; click "${SETUP_METHOD_TOKEN[@]}" 0.6
  click "${SETUP_FIELD1[@]}" 0.3; typestr "hvs.EXAMPLEexampletoken0123456"
  click "${SETUP_METHOD[@]}" 0.6
  shot "Cowbird Setup" "$OUT/connect-to-vault-$theme.png"

  kill "$APP_PID" 2>/dev/null || true; APP_PID=""
  kill "$SESSION_PID" 2>/dev/null || true; SESSION_PID=""
  sleep 1
}

# ------------------------------------------------------------------- main ---
for dep in Xvfb xdotool import vault dbus-run-session gnome-keyring-daemon go; do
  need "$dep"
done
mkdir -p "$OUT" "$HOME_DIR"

echo "=== building ==="
(cd "$REPO" && go build -o "$WORK/cowbird" . && go build -o "$WORK/seed" ./scripts/screenshots/seed)

echo "=== starting X display $DPY ==="
Xvfb "$DPY" -screen 0 1280x900x24 &
XVFB_PID=$!
sleep 1

echo "=== starting throwaway vault on $VAULT_LOCAL ==="
vault server -dev -dev-listen-address="127.0.0.1:$VAULT_PORT" \
  -dev-root-token-id=cbshots-root > "$WORK/vault.log" 2>&1 &
VAULT_PID=$!
export VAULT_ADDR="$VAULT_LOCAL" VAULT_TOKEN="cbshots-root"
for _ in $(seq 1 20); do vault status >/dev/null 2>&1 && break; sleep 0.5; done

vault secrets enable -path=cowbird -version=2 kv >/dev/null
vault policy write cowbird-user-access "$REPO/cowbird-user-access.hcl" >/dev/null
vault auth enable userpass >/dev/null
vault write "auth/userpass/users/$DEMO_USER" password="$DEMO_PASS" \
  token_policies=cowbird-user-access >/dev/null

# Publish fake directory entries so the share dialog has recipients.
for entry in "anthony:$ENTITY_ANTHONY" "aubry:$ENTITY_AUBRY" "paul:$ENTITY_PAUL"; do
  name="${entry%%:*}"
  eid="${entry#*:}"
  pub="$(head -c 32 /dev/urandom | base64)"
  vault kv put -mount=cowbird "pubkeys/$eid" v="{\"pub\":\"$pub\",\"name\":\"$name\"}" >/dev/null
done

echo "=== seeding items ==="
"$WORK/seed" -addr "$VAULT_LOCAL" -user "$DEMO_USER" -pass "$DEMO_PASS" \
  -unlock "$UNLOCK_PW" -share-to "$ENTITY_AUBRY"

run_pass dark
run_pass light

# Keep the docs site's copies (referenced by docs/index.html) in sync.
DOCS_SHOTS="$REPO/docs/screenshots"
if [ -d "$DOCS_SHOTS" ]; then
  for scene in item-view item-share generator-password items-import; do
    cp "$OUT/$scene-dark.png" "$OUT/$scene-light.png" "$DOCS_SHOTS/"
  done
  echo "=== synced docs/screenshots ==="
fi

echo "=== done — screenshots written to $OUT ==="
ls -1 "$OUT"/*-dark.png "$OUT"/*-light.png
