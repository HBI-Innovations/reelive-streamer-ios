#!/bin/bash
set -e

IPA_PATH="/Volumes/INDMEM/ReLiveStreamer-Moblin/build/ExportedApp/Moblin.ipa"

if [ ! -f "$IPA_PATH" ]; then
    echo "Fehler: IPA-Datei nicht gefunden unter $IPA_PATH"
    exit 1
fi

echo "=== Starte Upload zu App Store Connect / TestFlight ==="

if [ ! -z "${API_KEY_ID}" ] && [ ! -z "${API_ISSUER_ID}" ]; then
    echo "Nutze API-Key Authentifizierung..."
    xcrun altool --upload-package -f "${IPA_PATH}" \
      -t ios \
      --apiKey "${API_KEY_ID}" \
      --apiIssuer "${API_ISSUER_ID}" \
      --show-progress
else
    if [ -z "${APPLE_ID}" ] || [ -z "${APP_SPECIFIC_PASSWORD}" ]; then
        echo "Fehler: Bitte setze entweder (API_KEY_ID und API_ISSUER_ID) oder (APPLE_ID und APP_SPECIFIC_PASSWORD)!"
        exit 1
    fi
    echo "Nutze Apple ID und App-spezifisches Passwort..."
    xcrun altool --upload-package -f "${IPA_PATH}" \
      -t ios \
      -u "${APPLE_ID}" \
      -p "${APP_SPECIFIC_PASSWORD}" \
      --show-progress
fi

echo "=== Upload erfolgreich abgeschlossen! ==="
