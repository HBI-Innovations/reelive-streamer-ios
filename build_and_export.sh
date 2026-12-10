#!/bin/bash
set -e

# Pfade definieren
PROJECT_DIR="$(pwd)"
BUILD_DIR="${PROJECT_DIR}/build"
ARCHIVE_PATH="${BUILD_DIR}/Moblin.xcarchive"
EXPORT_PATH="${BUILD_DIR}/ExportedApp"
PLIST_PATH="${BUILD_DIR}/ExportOptions.plist"

echo "=== 1. Bereinige Build-Ordner ==="
rm -rf "${BUILD_DIR}"
mkdir -p "${BUILD_DIR}"

echo "=== 2. Erstelle ExportOptions.plist ==="
cat <<EOF > "${PLIST_PATH}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>destination</key>
    <string>export</string>
    <key>method</key>
    <string>app-store</string>
    <key>signingStyle</key>
    <string>automatic</string>
    <key>teamID</key>
    <string>Y4HCD5R2N3</string>
</dict>
</plist>
EOF

echo "=== 3. Erstelle Xcode Archiv (clean + archive) ==="
# Wir verwenden -allowProvisioningUpdates, damit Xcode die Provisioning-Profile automatisch herunterladen kann.
xcodebuild archive \
  -project "${PROJECT_DIR}/Moblin.xcodeproj" \
  -scheme "Moblin" \
  -configuration "Release" \
  -destination "generic/platform=iOS" \
  -archivePath "${ARCHIVE_PATH}" \
  -allowProvisioningUpdates \
  PAGER=cat

echo "=== 4. Exportiere IPA aus Archiv ==="
xcodebuild -exportArchive \
  -archivePath "${ARCHIVE_PATH}" \
  -exportPath "${EXPORT_PATH}" \
  -exportOptionsPlist "${PLIST_PATH}" \
  -allowProvisioningUpdates \
  PAGER=cat

echo "=== SUCCESS ==="
echo "Die IPA-Datei wurde erfolgreich generiert:"
ls -lh "${EXPORT_PATH}/Moblin.ipa"
echo "Du kannst diese Datei jetzt über die Transporter-App hochladen!"
