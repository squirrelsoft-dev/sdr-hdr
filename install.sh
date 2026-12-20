#!/bin/sh
# Installs sdr-hdr from the GitHub release.
#
#   curl -fsSL https://raw.githubusercontent.com/squirrelsoft-dev/sdr-hdr/main/install.sh | sh
#
# Options (environment variables):
#   VERSION      release tag to install, e.g. v0.2.0 (default: latest)
#   INSTALL_DIR  where to put the binary (default: /usr/local/bin, falling back
#                to ~/.local/bin when /usr/local/bin is not writable and sudo
#                is unavailable)
#   SHA256       expected checksum of the zip; verified when set
#
# Files fetched with curl carry no quarantine flag, so Gatekeeper never shows
# the "could not verify" dialog that a browser download triggers. The script
# still checks that the binary is signed by SquirrelSoft before installing it.

set -eu

REPO="squirrelsoft-dev/sdr-hdr"
ASSET="sdr-hdr-macos-universal.zip"
TEAM_ID="64EFV49FWE"
MIN_MACOS=27
VERSION="${VERSION:-latest}"
INSTALL_DIR="${INSTALL_DIR:-/usr/local/bin}"

say()  { printf '%s\n' "$*"; }
fail() { printf 'install.sh: %s\n' "$*" >&2; exit 1; }

# --- platform checks ---------------------------------------------------------

[ "$(uname -s)" = "Darwin" ] || fail "sdr-hdr only runs on macOS."

macos_major="$(sw_vers -productVersion | cut -d. -f1)"
if [ "$macos_major" -lt "$MIN_MACOS" ]; then
    fail "sdr-hdr needs macOS $MIN_MACOS or later; this Mac runs $(sw_vers -productVersion)."
fi

for tool in curl unzip codesign install; do
    command -v "$tool" >/dev/null 2>&1 || fail "required tool '$tool' not found"
done

# --- download ----------------------------------------------------------------

if [ "$VERSION" = "latest" ]; then
    url="https://github.com/$REPO/releases/latest/download/$ASSET"
else
    url="https://github.com/$REPO/releases/download/$VERSION/$ASSET"
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/sdr-hdr-install.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT INT TERM

say "Downloading $url"
curl -fsSL --retry 3 -o "$tmp/$ASSET" "$url" \
    || fail "download failed. Check the version name and your network connection."

if [ -n "${SHA256:-}" ]; then
    actual="$(shasum -a 256 "$tmp/$ASSET" | cut -d' ' -f1)"
    [ "$actual" = "$SHA256" ] || fail "checksum mismatch: expected $SHA256, got $actual"
    say "Checksum verified."
fi

unzip -q "$tmp/$ASSET" -d "$tmp/unpacked" || fail "could not unpack $ASSET"
binary="$(find "$tmp/unpacked" -type f -name sdr-hdr | head -n 1)"
[ -n "$binary" ] || fail "the archive did not contain an sdr-hdr binary"

# --- verify the signature ----------------------------------------------------

codesign --verify --strict "$binary" 2>/dev/null \
    || fail "the downloaded binary failed signature verification; refusing to install"
signer="$(codesign -dvv "$binary" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
[ "$signer" = "$TEAM_ID" ] \
    || fail "the binary is signed by team '$signer', not SquirrelSoft ($TEAM_ID); refusing to install"
say "Signature verified (Developer ID team $TEAM_ID)."

# --- install -----------------------------------------------------------------

use_sudo=""
if [ ! -w "$INSTALL_DIR" ]; then
    if [ "$INSTALL_DIR" = "/usr/local/bin" ]; then
        # The default location is usually root-owned. Ask for sudo when a
        # terminal is available (also true for `curl | sh`, which keeps
        # /dev/tty); otherwise fall back to a per-user directory.
        if command -v sudo >/dev/null 2>&1 && { [ -t 0 ] || [ -r /dev/tty ]; }; then
            say "$INSTALL_DIR is not writable; using sudo."
            use_sudo="sudo"
        else
            INSTALL_DIR="$HOME/.local/bin"
            say "/usr/local/bin is not writable; installing to $INSTALL_DIR instead."
            mkdir -p "$INSTALL_DIR"
        fi
    else
        # A directory the user chose: create it if missing, otherwise give up.
        mkdir -p "$INSTALL_DIR" 2>/dev/null && [ -w "$INSTALL_DIR" ] \
            || fail "cannot write to $INSTALL_DIR"
    fi
fi

$use_sudo mkdir -p "$INSTALL_DIR"
$use_sudo install -m 755 "$binary" "$INSTALL_DIR/sdr-hdr"

say "Installed $INSTALL_DIR/sdr-hdr"

case ":$PATH:" in
    *":$INSTALL_DIR:"*) ;;
    *) say "Note: $INSTALL_DIR is not on your PATH. Add this to your shell profile:"
       say "  export PATH=\"$INSTALL_DIR:\$PATH\"" ;;
esac

say ""
say "Try it:"
say "  sdr-hdr rebuild-gainmap edited.png output.heic --from original.HEIC"
say "  sdr-hdr synthesize-gainmap photo.png output.heic"
say "  sdr-hdr embed-curve hdr.png output.heic --stops 2"
