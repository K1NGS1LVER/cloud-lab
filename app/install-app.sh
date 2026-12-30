#!/bin/bash
# Build Cloud Lab and install it so Spotlight, Finder, Dock, and the `cloudlab`
# command can launch/reopen it even after the window or app is closed.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
"$ROOT/build-app.sh"

SRC="$ROOT/CloudLab.app"
if [ -w "/Applications" ]; then
  DEST_DIR="/Applications"
else
  DEST_DIR="${CLOUDLAB_INSTALL_DIR:-$HOME/Applications}"
fi
mkdir -p "$DEST_DIR"
DEST="$DEST_DIR/Cloud Lab.app"

rm -rf "$DEST" "$DEST_DIR/CloudLab.app"
ditto "$SRC" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREG" ]; then
  "$LSREG" -f "$DEST" >/dev/null 2>&1 || true
fi
if command -v mdimport >/dev/null 2>&1; then
  mdimport "$DEST" >/dev/null 2>&1 || true
fi

mkdir -p "$HOME/.local/bin"
cat > "$HOME/.local/bin/cloudlab" <<'SH'
#!/bin/bash
APP="${CLOUDLAB_APP:-}"
if [ -z "$APP" ]; then
  for candidate in "/Applications/Cloud Lab.app" "$HOME/Applications/Cloud Lab.app" "/Applications/CloudLab.app" "$HOME/Applications/CloudLab.app" "$HOME/projects/cloud_computing/cloud-lab-app/app/CloudLab.app"; do
    if [ -d "$candidate" ]; then APP="$candidate"; break; fi
  done
fi
if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "Cloud Lab is not installed. Run ~/projects/cloud_computing/cloud-lab-app/app/install-app.sh first." >&2
  exit 1
fi
exec /usr/bin/open "$APP"
SH
chmod +x "$HOME/.local/bin/cloudlab"
if [ -d "/opt/homebrew/bin" ] && [ -w "/opt/homebrew/bin" ]; then
  ln -sf "$HOME/.local/bin/cloudlab" "/opt/homebrew/bin/cloudlab"
fi

echo "Installed Cloud Lab to $DEST"
echo "Launch it from Spotlight/Finder as \"Cloud Lab\", or run: cloudlab"
