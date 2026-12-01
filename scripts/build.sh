#!/bin/zsh
# Builds Murmur.app. Pass --install to copy it into ~/Applications and relaunch it.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release

APP=build/Murmur.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Murmur "$APP/Contents/MacOS/Murmur"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [[ ! -f build/AppIcon.icns ]]; then
  rm -rf build/AppIcon.iconset
  swift scripts/make-icon.swift build/AppIcon.iconset
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Sign with a stable self-signed certificate so macOS keeps the Accessibility and
# Microphone permissions across rebuilds (an ad-hoc signature changes every build).
# The certificate lives in its own keychain file; the login keychain is not touched.
SIGN_DIR="$HOME/Library/Application Support/Murmur/Signing"
KEYCHAIN="$SIGN_DIR/murmur-signing.keychain-db"
KC_PASS="murmur-local"
IDENTITY="Murmur Local Signing"

if [[ ! -f "$KEYCHAIN" ]]; then
  mkdir -p "$SIGN_DIR"
  TMP=$(mktemp -d)
  cat > "$TMP/cert.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = Murmur Local Signing
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cert.cnf" \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
  openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" -passout pass:$KC_PASS
  # create-keychain may add itself to the search list; restore the list afterwards.
  SEARCH_LIST=("${(@f)$(security list-keychains -d user | sed 's/^[[:space:]]*"//; s/"$//')}")
  security create-keychain -p "$KC_PASS" "$KEYCHAIN"
  security list-keychains -d user -s "${SEARCH_LIST[@]}"
  security set-keychain-settings "$KEYCHAIN"
  security unlock-keychain -p "$KC_PASS" "$KEYCHAIN"
  security import "$TMP/id.p12" -k "$KEYCHAIN" -P "$KC_PASS" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KEYCHAIN" >/dev/null
  rm -rf "$TMP"
fi

security unlock-keychain -p "$KC_PASS" "$KEYCHAIN"
if ! codesign --force --sign "$IDENTITY" --keychain "$KEYCHAIN" --identifier dev.murmur.app "$APP" 2>/dev/null; then
  echo "warning: falling back to ad-hoc signing (permissions will reset after each rebuild)"
  codesign --force --sign - --identifier dev.murmur.app "$APP"
fi
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  mkdir -p ~/Applications
  pkill -x Murmur 2>/dev/null && sleep 0.5 || true
  rm -rf ~/Applications/Murmur.app
  cp -R "$APP" ~/Applications/Murmur.app
  open ~/Applications/Murmur.app
  echo "Installed and launched ~/Applications/Murmur.app"
fi
