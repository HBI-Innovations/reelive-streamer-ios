import SwiftUI

/**
 Tisch-Handy: Stand der Verbindung zum Tisch und der Bluetooth-Taste.

 Eingerichtet wird von selbst beim Tischwählen (ReLiveTableView). Ersatzweise per QR-Code aus dem
 Portal (Tisch-Handys → Handy einrichten) oder aus der Zwischenablage.
 */
struct ReLiveDeviceSettingsView: View {
    @ObservedObject var device = ReLiveDevice.shared
    @EnvironmentObject var model: Model
    @State private var confirmRemove = false

    var body: some View {
        Section {
            if device.isConfigured {
                row("Tisch", [device.tableName, device.venueName].compactMap { $0 }.joined(separator: " · "))
                row("Verbindung", device.connected ? "verbunden" : (device.lastMessage ?? "getrennt"))
                row("Taste", "\(device.pressCount) gedrückt · \(device.unconfirmedCount) ohne Bestätigung")
                if device.testMode {
                    Text("Prüfmodus an: Lampe blinkt bei jedem Druck")
                        .foregroundColor(.orange)
                }
                if model.database.cameraControlsEnabled {
                    Text("⚠️ Kamera-Steuerung ist an – damit funktioniert die Taste nicht.")
                }
                Button("Zugang entfernen", role: .destructive) {
                    confirmRemove = true
                }
                .confirmationDialog("Tisch-Zugang von diesem Handy entfernen?", isPresented: $confirmRemove) {
                    Button("Entfernen", role: .destructive) {
                        device.remove()
                    }
                }
            } else {
                if let message = device.lastMessage {
                    Text(message).foregroundColor(.orange)
                }
                Button("Zugang aus Zwischenablage einfügen") {
                    let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if let url = URL(string: text), device.handleSetupUrl(url) {
                        return
                    }
                    if text.hasPrefix("rdv_") {
                        device.setup(token: text)
                    } else {
                        model.makeErrorToast(title: "Kein Tisch-Zugang in der Zwischenablage")
                    }
                }
            }
        } header: {
            Text("Tisch-Handy")
        } footer: {
            Text(device.isConfigured
                ? "Die Bluetooth-Taste am Tisch löst einen Buzzer aus – ohne Anmeldung. Kurzer Ton: angekommen. Tiefer Doppelton: nicht angekommen."
                : "Wird beim Tischwählen von selbst eingerichtet, wenn ein Konto der Halle (Inhaber/Personal) oder ein Admin angemeldet ist. Sonst im Portal unter „Tisch-Handys“ → „Handy einrichten“ den QR-Code mit der Kamera scannen.")
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value).foregroundColor(.gray).multilineTextAlignment(.trailing)
        }
    }
}
