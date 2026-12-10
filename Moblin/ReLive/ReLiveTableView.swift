import SwiftUI

struct ReLiveTableView: View {
    @EnvironmentObject var model: Model
    @ObservedObject var auth: ReLiveAuthManager
    @State private var tables: [ReLiveTable] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var customRtmp = ""
    @State private var showCustom = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                // Header
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("REELIVE Streamer")
                            .font(.system(size: 22, weight: .black))
                            .foregroundColor(.white)
                        Text("Tisch auswählen")
                            .font(.caption)
                            .foregroundColor(.gray)
                    }
                    Spacer()
                    Button("Abmelden") {
                        auth.logout()
                    }
                    .font(.caption)
                    .foregroundColor(.red)
                }
                .padding()
                .background(Color.white.opacity(0.05))

                if isLoading {
                    Spacer()
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Color(red: 1.0, green: 0.2, blue: 0.2)))
                    Text("Lade Tische...")
                        .foregroundColor(.gray)
                        .padding(.top, 8)
                    Spacer()
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            if let error = errorMessage {
                                Text(error)
                                    .foregroundColor(.red)
                                    .padding()
                                    .background(Color.red.opacity(0.1))
                                    .cornerRadius(10)
                                    .padding(.horizontal)
                            }

                            // Tischliste
                            ForEach(tables) { table in
                                TableCard(table: table) {
                                    selectStream(table)
                                }
                            }

                            // Manueller RTMP (nur ohne Gratis-Sperre)
                            if !reLiveLocked {
                            VStack(alignment: .leading, spacing: 8) {
                                Button(action: { showCustom.toggle() }) {
                                    HStack {
                                        Image(systemName: "plus.circle.fill")
                                            .foregroundColor(Color(red: 1.0, green: 0.2, blue: 0.2))
                                        Text("Manueller RTMP-Stream")
                                            .foregroundColor(.white)
                                        Spacer()
                                        Image(systemName: showCustom ? "chevron.up" : "chevron.down")
                                            .foregroundColor(.gray)
                                    }
                                }

                                if showCustom {
                                    TextField("rtmp://server/app/streamkey", text: $customRtmp)
                                        .textFieldStyle(ReLiveTextFieldStyle())
                                        .keyboardType(.URL)
                                        .autocapitalization(.none)
                                        .autocorrectionDisabled()

                                    Button("Stream starten") {
                                        startCustomStream()
                                    }
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .background(Color(red: 1.0, green: 0.2, blue: 0.2))
                                    .foregroundColor(.white)
                                    .cornerRadius(10)
                                    .disabled(customRtmp.isEmpty)
                                    .opacity(customRtmp.isEmpty ? 0.5 : 1)
                                }
                            }
                            .padding()
                            .background(Color.white.opacity(0.06))
                            .cornerRadius(14)
                            .padding(.horizontal)
                            }
                        }
                        .padding(.vertical, 12)
                    }
                    .refreshable { await loadTables() }
                }
            }
        }
        .task { await loadTables() }
    }

    private func loadTables() async {
        guard let token = auth.token else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        guard let url = URL(string: "\(reLiveAPIURL)/api/app/tables?include=stream_config") else { return }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return }

            if http.statusCode == 401 {
                auth.logout()
                return
            }

            let rawJson = try JSONSerialization.jsonObject(with: data)
            let arr: [[String: Any]]
            if let dict = rawJson as? [String: Any] {
                arr = dict["data"] as? [[String: Any]] ?? []
            } else if let array = rawJson as? [[String: Any]] {
                arr = array
            } else {
                arr = []
            }

            // Decode tables
            let decoded = try JSONDecoder().decode([ReLiveTable].self, from: JSONSerialization.data(withJSONObject: arr))
            tables = decoded
            syncTablesToStreams(decoded)
        } catch {
            errorMessage = "Tische konnten nicht geladen werden."
        }
    }

    private func syncTablesToStreams(_ decoded: [ReLiveTable]) {
        var changed = false
        for table in decoded {
            guard let config = table.stream_config else { continue }
            let fullUrl = "\(config.rtmp_url)/\(config.stream_key)"
            let streamName = table.name
            
            if let existing = model.database.streams.first(where: { $0.name == streamName }) {
                if existing.url != fullUrl {
                    existing.url = fullUrl
                    changed = true
                }
            } else {
                let newStream = SettingsStream(name: streamName)
                newStream.url = fullUrl
                newStream.codec = .h264avc // REELIVE: neue Tische senden H.264 (spielt überall)
                model.database.streams.append(newStream)
                changed = true
            }
        }
        if changed {
            model.storeSettings()
            model.objectWillChange.send()
        }
    }

    private func selectStream(_ table: ReLiveTable) {
        guard let config = table.stream_config else { return }
        let fullUrl = "\(config.rtmp_url)/\(config.stream_key)"
        let streamName = table.name

        let activeStream: SettingsStream
        if let existing = model.database.streams.first(where: { $0.name == streamName }) {
            existing.url = fullUrl
            activeStream = existing
        } else {
            let newStream = SettingsStream(name: streamName)
            newStream.url = fullUrl
            newStream.codec = .h264avc // REELIVE: neue Tische senden H.264 (spielt überall)
            model.database.streams.append(newStream)
            activeStream = newStream
        }

        model.setCurrentStream(stream: activeStream)

        activeStream.replay.enabled = true
        activeStream.backgroundStreaming = true

        let relayUrl = "wss://buzzershot.reelive.de/reeliveapp-remote-control-relay/streamer/\(table.id)"
        model.database.remoteControl.streamer.enabled = true
        model.database.remoteControl.streamer.url = relayUrl

        model.storeSettings()
        auth.selectedTable = table

        Task { @MainActor in
            model.reloadRemoteControlStreamer()
            await registerRemoteControl(tableId: table.id)
            // Bluetooth-Taste: Tisch-Zugang für dieses Handy holen (Halle/Admin), sonst bleibt sie aus
            if let token = auth.token {
                ReLiveDevice.shared.attach(model: model)
                await ReLiveDevice.shared.register(tableId: table.id, userToken: token)
            }
        }
    }

    private func registerRemoteControl(tableId: String) async {
        guard let token = auth.token,
              let url = URL(string: "\(reLiveAPIURL)/api/app/tables/\(tableId)/remote-control")
        else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let body: [String: String] = [
            "password": model.database.remoteControl.password,
            "bridge_id": tableId,
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await URLSession.shared.data(for: request)
    }

    private func startCustomStream() {
        let parts = customRtmp.components(separatedBy: "/")
        let key = parts.last ?? ""
        let url = parts.dropLast().joined(separator: "/")
        let table = ReLiveTable(
            id: UUID().uuidString,
            name: "Manuell",
            stream_config: ReLiveStreamConfig(rtmp_url: url, stream_key: key, overlay_url: nil)
        )
        selectStream(table)
    }
}

struct TableCard: View {
    let table: ReLiveTable
    let onSelect: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(table.name)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                if let config = table.stream_config, !reLiveLocked {
                    Text(config.rtmp_url)
                        .font(.caption2)
                        .foregroundColor(.gray)
                        .lineLimit(1)
                    if let overlay = config.overlay_url, !overlay.isEmpty {
                        Text("Overlay: \(overlay)")
                            .font(.system(size: 10))
                            .foregroundColor(.green.opacity(0.8))
                            .lineLimit(1)
                    }
                }
            }
            Spacer()
            Button("Senden ▶") {
                onSelect()
            }
            .font(.system(size: 13, weight: .bold))
            .foregroundColor(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color(red: 1.0, green: 0.2, blue: 0.2))
            .cornerRadius(8)
        }
        .padding()
        .background(Color.white.opacity(0.07))
        .cornerRadius(14)
        .padding(.horizontal)
    }
}
