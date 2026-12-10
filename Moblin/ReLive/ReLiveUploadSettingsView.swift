import SwiftUI

/**
 Einstellungen und Stand des Replay-Uploads zu REELIVE.

 Absichtlich karg: zwei Schalter und eine ehrliche Zustandszeile. Wer wissen will, ob seine
 Aufnahmen weg sind, soll das auf einen Blick sehen und nicht in Menues suchen muessen.
 */
struct ReLiveUploadSettingsView: View {
    @ObservedObject var uploader = ReLiveReplayUploader.shared
    let replays: [ReplaySettings]

    @AppStorage(ReLiveReplayUploader.enabledKey) private var enabled = true
    @AppStorage(ReLiveReplayUploader.wifiOnlyKey) private var wifiOnly = true

    private var offen: Int { replays.filter { !uploader.isUploaded($0) }.count }

    var body: some View {
        Section {
            Toggle("Replays zu REELIVE hochladen", isOn: $enabled)
                .onChange(of: enabled) { on in
                    if on {
                        uploader.syncPending(replays)
                    }
                }
            if enabled {
                Toggle("Nur im WLAN", isOn: $wifiOnly)
                Picker("Hochladen", selection: Binding(get: { uploader.mode },
                                                      set: { uploader.mode = $0 }))
                {
                    Text("Sofort").tag("sofort")
                    Text("Nach der Sendung").tag("nicht_live")
                    Text("Nur auf Abruf").tag("spaeter")
                }
                HStack {
                    Text("Stand")
                    Spacer()
                    Text(stand).foregroundColor(.gray)
                }
                if offen > 0 {
                    Button("Wartende Clips jetzt hochladen") {
                        uploader.syncPending(replays)
                        uploader.uploadPendingNow()
                    }
                }
            }
        } header: {
            Text("REELIVE")
        } footer: {
            Text(enabled
                ? (wifiOnly
                    ? "Aufnahmen gehen im WLAN von selbst zum Server. Auf dem Gerät bleiben sie erhalten - gelöscht wird hier nichts."
                    : "Achtung: Uploads laufen auch über Mobilfunk und nehmen dem Stream Bandbreite weg.")
                : "Die Aufnahmen bleiben nur auf diesem Gerät.")
        }
    }

    private var stand: String {
        if !ReLiveAuthManager.storedToken().isNilOrEmpty {
            if uploader.busy { return "lädt hoch …" }
            if offen == 0 { return replays.isEmpty ? "keine Replays" : "alle hochgeladen" }
            if let fehler = uploader.states.values.compactMap({ state -> String? in
                if case let .failed(text) = state { return text } else { return nil }
            }).first {
                return "\(offen) offen · \(fehler)"
            }
            return "\(offen) offen"
        }
        return "nicht angemeldet"
    }
}

private extension Optional where Wrapped == String {
    var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}
