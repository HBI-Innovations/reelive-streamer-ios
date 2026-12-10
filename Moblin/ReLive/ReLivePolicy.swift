import Foundation

// REELIVE: Grundregeln der Gratisversion.
// Die App sendet ausschließlich zu REELIVE. Jede Weiterleitung (YouTube, Facebook, …) macht der Server.

/// Gratisversion: Sperren aktiv. Premium kann das später lockern.
let reLiveLocked = true

private let reLiveAllowedSchemes: Set<String> = ["rtmp", "rtmps", "srt", "srtla"]

/// Nur REELIVE-Server (reelive.de und Unterdomänen) sind als Ziel erlaubt.
func reLiveIsAllowedDestination(_ urlString: String) -> Bool {
    guard let components = URLComponents(string: urlString.trimmingCharacters(in: .whitespaces)),
          let scheme = components.scheme?.lowercased(),
          reLiveAllowedSchemes.contains(scheme),
          let host = components.host?.lowercased(),
          !host.isEmpty
    else {
        return false
    }
    return host == "reelive.de" || host.hasSuffix(".reelive.de")
}

/// Schnellknöpfe der Gratisversion.
let reLiveQuickButtons: Set<SettingsQuickButtonType> = [
    .torch, .mute, .mic, .instantReplay, .lockScreen, .grid, .cameraLevel,
    .bitrate, .record, .recordings, .snapshot, .blackScreen, .cameraPreview, .replay,
]

extension Model {
    /// Prüft vor jedem Start (auch Wiederverbinden), ob das Ziel erlaubt ist.
    func reLiveCheckDestination() -> Bool {
        guard reLiveLocked else {
            return true
        }
        guard reLiveIsAllowedDestination(stream.url) else {
            makeErrorToast(
                title: String(localized: "Dieses Ziel ist nicht erlaubt"),
                subTitle: String(localized: "Die App sendet nur zu REELIVE. Bitte einen Tisch auswählen.")
            )
            return false
        }
        return true
    }
}
