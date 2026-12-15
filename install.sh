#!/usr/bin/env bash
#
# Chiron ADE — one line to install it.
#
#   curl -fsSL <RAW>/install.sh | bash                      # production
#   curl -fsSL <RAW>/install.sh | bash -s -- --channel dev  # the team's build
#   wget -qO- <RAW>/install.sh | bash -s -- --channel dev   # Linux without curl
#
# WHY A SCRIPT AND NOT "DOWNLOAD THE DMG". A file a BROWSER downloads carries
# macOS's quarantine flag, and an app that is not notarised by Apple dies there
# with "the app is damaged" — the dialog that makes people give up. `curl` sets
# no such flag, so an app installed this way opens on the first double click
# with no Gatekeeper dance and no right-click ceremony. It is the same reason
# the chiron CLI installs this way and needs no Apple account.
#
# The DMG is published too, for whoever prefers dragging and does not mind the
# first-open warning. When the Developer ID certificate exists, notarised
# builds make both paths silent and this script stops being the recommended
# one — nothing else about it changes.
#
# ON LINUX (x64) the same line installs the .deb where apt exists (Ubuntu,
# Debian and what derives from them), asking for the password once, and the
# AppImage everywhere else, into ~/.local, with no password. The .deb is the
# one that works on Ubuntu 24.04+: it carries the AppArmor profile Chromium's
# sandbox needs there, which an AppImage cannot have. Ubuntu's desktop install
# ships wget but NOT curl (checked on 24.04.5): people are shown the curl line
# (Ubuntu's shell tells them to install curl), and the script itself downloads
# with whichever of the two exists, so the wget line works too.
#
# This script is the source of truth in the ADE repo; the copy that people
# actually run lives on `main` of the releases repo. Editing one and not the
# other is how the CLI once handed the dev board a production installer.
set -euo pipefail

REPO="${CHIRON_ADE_REPO:-Chiron-Team-G/chiron-ade-releases}"
CHANNEL="prod"

while [ $# -gt 0 ]; do
  case "$1" in
    --channel) CHANNEL="${2:-}"; shift 2 ;;
    --channel=*) CHANNEL="${1#*=}"; shift ;;
    -h|--help) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

case "$CHANNEL" in
  prod|beta|dev) ;;
  *) echo "Unknown channel '$CHANNEL' (expected prod, beta or dev)." >&2; exit 2 ;;
esac

# One app per channel, installed side by side on purpose: each talks to its own
# Engineers and keeps its own sessions, so a dev build can never answer for a
# production one.
case "$CHANNEL" in
  # The bundle these names produce must match what the build actually ships —
  # the product was renamed to "Chiron Studio" (electron-builder.config.cjs),
  # and this file decides what the .app is CALLED on disk. Left at the old name
  # it installs "Chiron Studio.app" as "Chiron ADE.app": it works, but the Dock
  # and the About box then disagree with the file, and the next installer looks
  # for a running copy under a name nothing answers to.
  #
  # The DATA directory keeps the old name on purpose and is unrelated — see
  # `USER_DATA_NAME` in src/main/user-data.ts. Renaming that would move the
  # keychain item and sign everybody out.
  prod) APP_NAME="Chiron Studio";      SLUG="" ;;
  beta) APP_NAME="Chiron Studio Beta"; SLUG="-beta" ;;
  dev)  APP_NAME="Chiron Studio Dev";  SLUG="-dev" ;;
esac

# Production resolves through the releases page's permanent `latest` link; the
# other channels through a rolling tag that every build replaces, so there is
# exactly one of each alive and its URL never moves.
if [ "$CHANNEL" = "prod" ]; then
  BASE="${CHIRON_ADE_RELEASES:-https://github.com/$REPO/releases/latest/download}"
else
  BASE="${CHIRON_ADE_RELEASES:-https://github.com/$REPO/releases/download/$CHANNEL}"
fi

# curl where it exists (every Mac, most Linux), wget otherwise (Ubuntu's desktop
# install has no curl). `download URL FILE [quiet]`.
download() {
  if command -v curl >/dev/null 2>&1; then
    if [ "${3:-}" = "quiet" ]; then curl -fsSL "$1" -o "$2"; else curl -fL --progress-bar "$1" -o "$2"; fi
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$2" "$1"
  else
    echo "Neither curl nor wget is installed; install one of them and run this again." >&2
    exit 1
  fi
}

# Download one file of the release into $TMP, and check it against the
# published checksums. Missing checksums are not fatal (an older release may
# predate them); a MISMATCH always is.
fetch_verified() {
  local file="$1" label="$2" expected actual
  echo "Downloading ${label}…"
  if ! download "$BASE/$file" "$TMP/$file"; then
    echo "" >&2
    echo "There is no ${label} on the ${CHANNEL} channel yet." >&2
    echo "What is published: https://github.com/${REPO}/releases" >&2
    exit 1
  fi
  if download "$BASE/checksums.txt" "$TMP/checksums.txt" quiet 2>/dev/null; then
    expected="$(awk -v f="$file" '$2 == f || $2 == "*"f {print $1}' "$TMP/checksums.txt" | head -1)"
    if [ -n "$expected" ]; then
      if command -v sha256sum >/dev/null 2>&1; then actual="$(sha256sum "$TMP/$file" | awk '{print $1}')"
      else actual="$(shasum -a 256 "$TMP/$file" | awk '{print $1}')"; fi
      if [ "$expected" != "$actual" ]; then
        echo "Checksum mismatch — the download is not what the release published. Aborting." >&2
        exit 1
      fi
      echo "✓ checksum verified"
    fi
  fi
}

# A running copy is asked to quit the polite way (SIGTERM: Electron quits as
# from the menu, closing its agents' terminals cleanly) before it is replaced.
close_running() {
  local pattern="$1"
  if pgrep -f "$pattern" >/dev/null 2>&1; then
    echo "Closing the running ${APP_NAME}…"
    pkill -TERM -f "$pattern" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      pgrep -f "$pattern" >/dev/null 2>&1 || break
      sleep 1
    done
  fi
}

# Opened detached, and only where there is a desktop to open it on (an install
# over SSH just installs).
launch() {
  [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] || return 0
  if command -v gtk-launch >/dev/null 2>&1 && gtk-launch "$EXE" >/dev/null 2>&1; then return 0; fi
  setsid "$@" >/dev/null 2>&1 < /dev/null &
}

install_linux() {
  [ "$(uname -m)" = "x86_64" ] || { echo "Unsupported architecture: $(uname -m). Linux builds are x64 only." >&2; exit 1; }
  # The names the build gives each channel (electron-builder.config.cjs):
  # the executable, the /usr/bin link, the menu entry and the dpkg package.
  EXE="chiron-studio${SLUG}"
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT

  if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then
    local deb="chiron-ade${SLUG}-amd64-linux.deb"
    fetch_verified "$deb" "${APP_NAME} (.deb, x64)"
    # apt reads the file as its own sandbox user, which cannot enter a private
    # temporary folder; the package is world-readable for that one step.
    chmod 755 "$TMP"; chmod 644 "$TMP/$deb"
    close_running "/opt/${APP_NAME}/${EXE}"
    echo "Installing (asks for your password)…"
    sudo apt-get install -y "$TMP/$deb"
    echo "✓ $APP_NAME installed: open it from your applications menu, or run ${EXE}"
    launch "/opt/${APP_NAME}/${EXE}"
    return 0
  fi

  # No apt: the AppImage, per user. Built on the static AppImage runtime, it
  # needs no FUSE 2 (libfuse2), which a fresh Fedora does not have.
  local img="chiron-ade${SLUG}-x86_64-linux.AppImage"
  local bin_dir="$HOME/.local/bin" apps="$HOME/.local/share/applications" icons="$HOME/.local/share/icons/hicolor"
  local dest="$bin_dir/${EXE}.AppImage"
  fetch_verified "$img" "${APP_NAME} (AppImage, x64)"
  close_running "$dest"
  mkdir -p "$bin_dir" "$apps"
  install -m 755 "$TMP/$img" "$dest"
  # The icons come out of the AppImage itself, so they always match the build.
  ( cd "$TMP" && "$dest" --appimage-extract "usr/share/icons" >/dev/null 2>&1 ) || true
  if [ -d "$TMP/squashfs-root/usr/share/icons/hicolor" ]; then
    mkdir -p "$icons"; cp -R "$TMP/squashfs-root/usr/share/icons/hicolor/." "$icons/"
  fi
  # The entry's name is the app's desktopName, which is also its Wayland app_id:
  # that is what ties the window to this icon. MimeType registers chiron:// links.
  local scheme; case "$CHANNEL" in prod) scheme="chiron" ;; *) scheme="chiron-$CHANNEL" ;; esac
  cat > "$apps/${EXE}.desktop" <<DESKTOP
[Desktop Entry]
Name=${APP_NAME}
Exec="${dest}" %U
Terminal=false
Type=Application
Icon=${EXE}
StartupWMClass=${EXE}
MimeType=x-scheme-handler/${scheme};
Categories=Development;
DESKTOP
  update-desktop-database "$apps" >/dev/null 2>&1 || true
  echo "✓ $APP_NAME installed at $dest"
  launch "$dest"
}

case "$(uname -s)" in
  Darwin) ;;
  Linux) install_linux; exit 0 ;;
  *) echo "This installer is for macOS and Linux. On Windows, use the PowerShell line from https://github.com/$REPO/releases" >&2; exit 1 ;;
esac

case "$(uname -m)" in
  arm64) ARCH="arm64" ;;
  x86_64) ARCH="x64" ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

ZIP="chiron-ade${SLUG}-${ARCH}-mac.zip"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Downloading ${APP_NAME} (${ARCH})…"
if ! curl -fL --progress-bar "$BASE/$ZIP" -o "$TMP/$ZIP"; then
  # A missing file is almost always ONE thing: this channel has no build for
  # this architecture yet. Saying so beats printing a URL, because the person
  # reading it is on an Intel Mac and cannot act on a 404.
  echo "" >&2
  echo "There is no ${ARCH} build of ${APP_NAME} on the ${CHANNEL} channel yet." >&2
  if [ "$ARCH" = "x64" ]; then
    echo "Intel Macs are not built yet; Apple Silicon is." >&2
  fi
  echo "What is published: https://github.com/${REPO}/releases" >&2
  exit 1
fi

# Checksums are published beside the artifacts. Missing ones are not fatal —
# an older release may predate them — but a MISMATCH always is.
if curl -fsSL "$BASE/checksums.txt" -o "$TMP/checksums.txt" 2>/dev/null; then
  expected="$(awk -v f="$ZIP" '$2 == f || $2 == "*"f {print $1}' "$TMP/checksums.txt" | head -1)"
  if [ -n "$expected" ]; then
    actual="$(shasum -a 256 "$TMP/$ZIP" | awk '{print $1}')"
    if [ "$expected" != "$actual" ]; then
      echo "Checksum mismatch — the download is not what the release published. Aborting." >&2
      exit 1
    fi
    echo "✓ checksum verified"
  fi
fi

# `ditto` rather than `unzip`: it is what created the archive and the only one
# that restores an app bundle's symlinks and extended attributes intact.
mkdir -p "$TMP/unpacked"
ditto -x -k "$TMP/$ZIP" "$TMP/unpacked"
SRC="$(/usr/bin/find "$TMP/unpacked" -maxdepth 2 -name "*.app" -print -quit)"
[ -n "$SRC" ] || { echo "The archive did not contain an app." >&2; exit 1; }

# /Applications when it is writable (the usual case for the person who set the
# Mac up), the home folder otherwise — never sudo. An installer that asks for a
# password to copy a file teaches people to type it for anything.
if [ -w "/Applications" ]; then DEST_DIR="/Applications"; else DEST_DIR="$HOME/Applications"; mkdir -p "$DEST_DIR"; fi
DEST="$DEST_DIR/$APP_NAME.app"

# A running copy cannot be replaced under its own feet. Ask it to quit the
# polite way first: the app closes its agents' terminals cleanly instead of
# having them killed with the bundle.
if pgrep -f "$APP_NAME.app/Contents/MacOS/" >/dev/null 2>&1; then
  echo "Closing the running ${APP_NAME}…"
  osascript -e "quit app \"$APP_NAME\"" >/dev/null 2>&1 || true
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    pgrep -f "$APP_NAME.app/Contents/MacOS/" >/dev/null 2>&1 || break
    sleep 1
  done
fi

rm -rf "$DEST"
ditto "$SRC" "$DEST"

# Defensive: `curl` sets no quarantine flag, but the same zip re-run from a
# browser download would, and one stale flag is the whole "app is damaged"
# experience.
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

echo "✓ $APP_NAME installed at $DEST"
open "$DEST"
