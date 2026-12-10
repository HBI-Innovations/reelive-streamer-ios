import AVFoundation
import Foundation
import Security
import UIKit

/**
 Das Handy als Tisch-Kamera: Bluetooth-Taste am Tisch, Buzzer-Aufträge vom Server, Replays zum Tisch.

 Absicht: Wer am Tisch auf den Knopf drückt, bekommt einen Buzzer - ohne Anmeldung, ohne App, ohne
 Scan. Dafür meldet sich das Handy mit einem Gerätezugang des Tisches an (im Portal unter
 „Tisch-Handys“ erzeugt, per QR-Code übertragen), nicht mit einem Nutzerkonto.

 Ablauf eines Drucks:
 1. Replay lokal sichern und einspielen (wie bisher), sofort - das Netz darf hier nichts verzögern.
 2. Den Druck mit eigener Kennung an den Server melden; Wiederholungen mit derselben Kennung, bis er
    antwortet. Der Server schneidet zusätzlich selbst (Ersatz, falls vom Handy nichts kommt).
 3. Kurzer Ton, sobald der Server bestätigt; tiefer Doppelton, wenn nach 5 s nichts kam.
 4. Das gesicherte Replay geht mit der Ereignis-Kennung hoch und wird dort dem Buzzer zugeordnet.

 Buzzert jemand in der App oder im Portal, holt sich das Handy den Auftrag „Replay sichern“ über
 eine offene Anfrage (Long-Poll) ab und verfährt genauso.
 */
@MainActor
final class ReLiveDevice: ObservableObject {
    static let shared = ReLiveDevice()

    @Published private(set) var tableName: String?
    private(set) var tableId: String?
    @Published private(set) var venueName: String?
    @Published private(set) var testMode = false
    @Published private(set) var connected = false
    @Published private(set) var lastMessage: String?
    @Published private(set) var pressCount = 0
    @Published private(set) var unconfirmedCount = 0

    private weak var model: Model?
    private var pollTask: Task<Void, Never>?
    private var heartbeatTask: Task<Void, Never>?
    private var started = false
    private var commandCount = 0
    private var commandFailedCount = 0
    private var lastPressAt: Date?

    private static let tokenAccount = "reelive_device_token"
    private static let serverKey = "relive.device.server"
    private static let tableKey = "relive.device.tableId"
    private static let confirmTimeout: TimeInterval = 5
    private static let reportGiveUp: TimeInterval = 60
    // Viele billige Auslöser senden je Druck zwei Lautstärke-Ereignisse kurz hintereinander
    private static let bounce: TimeInterval = 0.4

    var isConfigured: Bool { Self.storedToken() != nil }

    var server: String {
        UserDefaults.standard.string(forKey: Self.serverKey) ?? reLiveAPIURL
    }

    // MARK: - Start und Einrichtung

    /// Beim Start der App: wenn ein Gerätezugang da ist, Taste freischalten und Verbindung halten.
    func start(model: Model) {
        self.model = model
        guard isConfigured, !started else { return }
        started = true
        enableButton()
        pollTask = Task { await pollLoop() }
        heartbeatTask = Task { await heartbeatLoop() }
        Task { await fetchMe() }
    }

    private func stop() {
        pollTask?.cancel()
        heartbeatTask?.cancel()
        pollTask = nil
        heartbeatTask = nil
        started = false
        connected = false
    }

    /// Für die Einrichtung per Link, bevor die Stream-Ansicht steht.
    func attach(model: Model) {
        if self.model == nil {
            self.model = model
        }
    }

    /// Die Taste ist an einem Tisch-Handy immer an - egal, was in den Moblin-Einstellungen steht.
    private func enableButton() {
        guard let model else { return }
        if !model.database.selfieStick.enabled {
            model.database.selfieStick.enabled = true
        }
    }

    /// reelive-streamer://device-setup?server=…&token=… (QR-Code aus dem Portal)
    func handleSetupUrl(_ url: URL) -> Bool {
        guard url.scheme == "reelive-streamer", url.host == "device-setup" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let token = items.first(where: { $0.name == "token" })?.value ?? ""
        let server = items.first(where: { $0.name == "server" })?.value ?? reLiveAPIURL
        guard token.hasPrefix("rdv_"), server.hasPrefix("https://") else {
            model?.makeErrorToast(title: "Einrichtung fehlgeschlagen", subTitle: "QR-Code ist kein Tisch-Zugang")
            return true
        }
        setup(token: token, server: server)
        return true
    }

    func setup(token: String, server: String = reLiveAPIURL, quiet: Bool = false) {
        stop()
        Self.saveToken(token)
        UserDefaults.standard.set(server, forKey: Self.serverKey)
        tableName = nil
        pressCount = 0
        unconfirmedCount = 0
        if let model {
            start(model: model)
        }
        Task {
            if await fetchMe() {
                if let id = tableId {
                    UserDefaults.standard.set(id, forKey: Self.tableKey)
                }
                if quiet { return }
                model?.makeToast(title: "Tisch-Handy eingerichtet", subTitle: tableName.map { "Tisch \($0)" })
            } else {
                model?.makeErrorToast(title: "Tisch-Zugang wird nicht angenommen", subTitle: lastMessage)
            }
        }
    }

    /**
     Beim Tischwählen in der Streamer-App: Das Handy weiß über Anmeldung und Tischwahl, welcher Tisch
     es ist, und holt sich damit selbst den Gerätezugang - kein QR-Code nötig. Darf der Angemeldete
     das nicht (nur Halle/Admin), bleibt die Taste aus.
     */
    func register(tableId: String, userToken: String) async {
        if isConfigured, UserDefaults.standard.string(forKey: Self.tableKey) == tableId, await fetchMe() {
            return
        }
        guard let url = URL(string: "\(reLiveAPIURL)/api/app/device/register") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(userToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "tableId": tableId,
            "deviceName": "\(UIDevice.current.model) · Streamer \(Self.appVersion)",
        ])
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard let http = response as? HTTPURLResponse, http.statusCode == 201,
                  let token = json["token"] as? String
            else {
                // Zugang eines anderen Tisches darf nicht weiterbuzzern
                if UserDefaults.standard.string(forKey: Self.tableKey) != tableId {
                    remove()
                }
                lastMessage = json["error"] as? String ?? "Taste nicht freigeschaltet"
                return
            }
            setup(token: token, quiet: true)
            UserDefaults.standard.set(tableId, forKey: Self.tableKey)
        } catch {
            if UserDefaults.standard.string(forKey: Self.tableKey) != tableId {
                remove()
            }
            lastMessage = Self.short(error)
        }
    }

    func remove() {
        stop()
        Self.deleteToken()
        UserDefaults.standard.removeObject(forKey: Self.tableKey)
        tableName = nil
        venueName = nil
        lastMessage = nil
    }

    /// 401 vom Server: Zugang ist widerrufen. Nur verwerfen, wenn inzwischen kein neuer da ist.
    private func unauthorized(tokenUsed: String?) {
        guard let tokenUsed, Self.storedToken() == tokenUsed else {
            return
        }
        remove()
        lastMessage = "Tisch-Zugang widerrufen – bitte Tisch neu wählen"
        model?.makeErrorToast(title: "Tisch-Zugang widerrufen", subTitle: "Bitte den Tisch neu wählen.")
    }

    private func vibrate() {
        try? AVAudioSession.sharedInstance().setAllowHapticsAndSystemSoundsDuringRecording(true)
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.success)
    }

    @discardableResult
    private func fetchMe() async -> Bool {
        do {
            let (json, _) = try await request("GET", "/me")
            let table = json["table"] as? [String: Any]
            let device = json["device"] as? [String: Any]
            tableName = table?["name"] as? String
            tableId = table?["id"] as? String
            venueName = table?["venue"] as? String
            testMode = device?["testMode"] as? Bool ?? false
            connected = true
            lastMessage = nil
            return true
        } catch {
            connected = false
            lastMessage = Self.short(error)
            return false
        }
    }

    // MARK: - Taste

    /// Lauter-Taste des Bluetooth-Auslösers (über die Selfie-Stick-Erkennung von Moblin).
    func buttonPressed() {
        let now = Date()
        if let lastPressAt, now.timeIntervalSince(lastPressAt) < Self.bounce {
            return
        }
        lastPressAt = now
        pressCount += 1
        vibrate()
        let clientEventId = UUID()
        let deviceTime = ISO8601DateFormatter().string(from: now)

        // 1. sofort lokal sichern und einspielen; die Zuordnung zum Buzzer kommt nach
        let saving = saveLocally { replay in
            ReLiveReplayUploader.shared.awaitEvent(replay, clientEventId: clientEventId)
        }
        if testMode {
            flash()
        }

        // 2. dem Server melden
        Task {
            let eventId = await report(clientEventId: clientEventId, deviceTime: deviceTime)
            ReLiveReplayUploader.shared.eventKnown(clientEventId: clientEventId, eventId: eventId)
            if eventId == nil, !saving {
                lastMessage = "Buzzer nicht gemeldet und kein Replay gesichert"
            }
        }
    }

    /// Meldet den Druck, bis der Server antwortet (gleiche Kennung - der Server zählt ihn nur einmal).
    private func report(clientEventId: UUID, deviceTime: String) async -> String? {
        let started = Date()
        let tokenUsed = Self.storedToken()
        var warned = false
        let body: [String: Any] = ["clientEventId": clientEventId.uuidString.lowercased(), "deviceTime": deviceTime]
        while Date().timeIntervalSince(started) < Self.reportGiveUp {
            let remaining = Self.confirmTimeout - Date().timeIntervalSince(started)
            do {
                let (json, _) = try await request("POST", "/events", body: body,
                                                  timeout: warned ? 10 : max(remaining, 1.5))
                if let eventId = json["eventId"] as? String {
                    connected = true
                    beep(ok: true)
                    lastMessage = nil
                    return eventId
                }
            } catch let DeviceError.http(status, text) where status == 401 || status == 403 {
                lastMessage = text
                if status == 401 {
                    unauthorized(tokenUsed: tokenUsed)
                }
                break
            } catch {
                lastMessage = Self.short(error)
            }
            if !warned, Date().timeIntervalSince(started) >= Self.confirmTimeout {
                warned = true
                unconfirmedCount += 1
                beep(ok: false)
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        if !warned {
            unconfirmedCount += 1
            beep(ok: false)
        }
        connected = false
        return nil
    }

    /// Replay sichern und wie bisher in den Stream einspielen. false: gerade beschäftigt.
    private func saveLocally(onSaved: @escaping @MainActor (ReplaySettings) -> Void) -> Bool {
        guard let model else { return false }
        guard model.stream.replay.enabled else {
            model.makeReplayIsNotEnabledToast()
            return false
        }
        return model.instantReplay(onSaved: onSaved)
    }

    // MARK: - Aufträge vom Server

    private func pollLoop() async {
        var failures = 0
        while !Task.isCancelled {
            let tokenUsed = Self.storedToken()
            do {
                let (json, _) = try await request("GET", "/commands?wait=25", timeout: 35)
                connected = true
                failures = 0
                for command in json["commands"] as? [[String: Any]] ?? [] {
                    await handle(command: command)
                }
            } catch let DeviceError.http(status, text) where status == 401 {
                // Zugang widerrufen: verwerfen, damit er nicht im Schlüsselbund hängen bleibt
                connected = false
                lastMessage = text
                unauthorized(tokenUsed: tokenUsed)
                return
            } catch {
                if Task.isCancelled { return }
                connected = false
                lastMessage = Self.short(error)
                failures += 1
                let wait = min(UInt64(failures) * 2, 15)
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            }
        }
    }

    private func handle(command: [String: Any]) async {
        guard let id = command["id"] as? String else { return }
        commandCount += 1
        if let model {
            switch command["type"] as? String {
            case "streamConfig":
                if let config = command["config"] as? [String: Any] {
                    ReLiveRemoteSettings.shared.receive(config, model: model)
                    await ack(id, accepted: true, error: nil)
                } else {
                    await ack(id, accepted: false, error: "Sollzustand fehlt")
                }
                return
            case "upload_mode":
                ReLiveReplayUploader.shared.mode = command["mode"] as? String ?? ""
                await ack(id, accepted: true, error: nil)
                return
            case "upload_pending":
                ReLiveReplayUploader.shared.uploadPendingNow()
                await ack(id, accepted: true, error: nil)
                return
            case "restartStream":
                let revision = command["revision"] as? Int ?? 0
                if let config = command["config"] as? [String: Any] {
                    ReLiveRemoteSettings.shared.receive(config, model: model)
                }
                let (ok, info) = await ReLiveRemoteSettings.shared.restart(revision: revision, model: model)
                await ack(id, accepted: ok, error: info)
                return
            default:
                break
            }
        }
        guard command["type"] as? String == "saveReplay", let eventId = command["eventId"] as? String else {
            await ack(id, accepted: false, error: "Unbekannter Auftrag")
            return
        }
        let saving = saveLocally { replay in
            ReLiveReplayUploader.shared.buzzerReplay(replay, eventId: eventId)
        }
        if saving {
            beep(ok: true)
            if testMode {
                flash()
            }
        } else {
            commandFailedCount += 1
        }
        await ack(id, accepted: saving, error: saving ? nil : "Replay wird gerade gesichert oder ist aus")
    }

    private func ack(_ commandId: String, accepted: Bool, error: String?) async {
        var body: [String: Any] = ["result": accepted ? "accepted" : "failed"]
        if let error {
            body["error"] = error
        }
        for _ in 0 ..< 3 {
            if (try? await request("POST", "/commands/\(commandId)/ack", body: body)) != nil {
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    // MARK: - Lebenszeichen für den Prüfmodus

    private func heartbeatLoop() async {
        while !Task.isCancelled {
            let uploader = ReLiveReplayUploader.shared
            let body: [String: Any] = [
                "pressCount": pressCount,
                "unconfirmedCount": unconfirmedCount,
                "commandCount": commandCount,
                "commandFailedCount": commandFailedCount,
                "uploadQueue": uploader.queueLength,
                "uploadError": uploader.lastError ?? NSNull(),
                "buttonConnected": reLiveButtonConnected(),
                "uploadMode": uploader.mode,
                "pendingCount": uploader.queueLength,
                "pendingBytes": uploader.pendingBytes,
                "replayEnabled": model?.stream.replay.enabled ?? false,
                "live": model?.isLive ?? false,
                "sentAt": ISO8601DateFormatter().string(from: Date()),
            ]
            var fullBody = body
            uploader.kick()
            if let model {
                ReLiveRemoteSettings.shared.apply(model: model)
                fullBody["stream"] = ReLiveRemoteSettings.shared.report(model: model)
                fullBody["streamUrlHost"] = URLComponents(string: model.stream.url)?.host ?? NSNull()
                fullBody["overlayError"] = ReLiveOverlayStatus.lastError ?? NSNull()
            }
            let tokenUsed = Self.storedToken()
            do {
                let (json, _) = try await request("POST", "/heartbeat", body: fullBody)
                testMode = json["testMode"] as? Bool ?? false
                if let model, let config = json["streamConfig"] as? [String: Any] {
                    ReLiveRemoteSettings.shared.receive(config, model: model)
                }
            } catch let DeviceError.http(status, _) where status == 401 {
                unauthorized(tokenUsed: tokenUsed)
                return
            } catch {}
            try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    // MARK: - Rückmeldung am Tisch

    private lazy var okSound = Self.tone(frequencies: [1760], length: 0.12)
    private lazy var failSound = Self.tone(frequencies: [440, 0, 330], length: 0.15)
    private var player: AVAudioPlayer?

    private func beep(ok: Bool) {
        guard let data = ok ? okSound : failSound, let player = try? AVAudioPlayer(data: data) else { return }
        self.player = player
        player.volume = 1
        player.play()
    }

    /// Nur im Prüfmodus: die Lampe leuchtet ins eigene Bild.
    private func flash() {
        guard let model else { return }
        let wasOn = model.streamOverlay.isTorchOn
        model.setTorch(on: !wasOn)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            model.setTorch(on: wasOn)
        }
    }

    /// Kurzer Sinuston als WAV im Speicher (0 = Pause).
    private static func tone(frequencies: [Double], length: Double) -> Data? {
        let rate = 44100.0
        var samples: [Int16] = []
        for frequency in frequencies {
            let count = Int(rate * length)
            for i in 0 ..< count {
                let fade = min(1, Double(min(i, count - i)) / (rate * 0.01))
                let value = frequency == 0 ? 0 : sin(2 * .pi * frequency * Double(i) / rate) * 0.8 * fade
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let dataSize = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36) + dataSize)
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate) * 2)
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(dataSize)
        for sample in samples {
            append(sample)
        }
        return data
    }

    // MARK: - Netz

    enum DeviceError: Error {
        case notConfigured, badUrl
        case http(Int, String)
    }

    func request(_ method: String, _ path: String, body: [String: Any]? = nil,
                 timeout: TimeInterval = 10) async throws -> ([String: Any], HTTPURLResponse)
    {
        guard let token = Self.storedToken() else { throw DeviceError.notConfigured }
        guard let url = URL(string: "\(server)/api/app/device\(path)") else { throw DeviceError.badUrl }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeout
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(Self.appVersion, forHTTPHeaderField: "X-App-Version")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeviceError.http(0, "keine Antwort") }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200 ..< 300).contains(http.statusCode) else {
            throw DeviceError.http(http.statusCode, json["error"] as? String ?? "HTTP \(http.statusCode)")
        }
        return (json, http)
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    static func short(_ error: Error) -> String {
        switch error {
        case DeviceError.notConfigured: return "nicht eingerichtet"
        case DeviceError.badUrl: return "Adresse ungültig"
        case let DeviceError.http(_, text): return text
        default: return (error as NSError).localizedDescription
        }
    }

    // MARK: - Schlüsselbund

    static func storedToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        SecItemCopyMatching(query as CFDictionary, &result)
        guard let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty else {
            return nil
        }
        return token
    }

    private static func saveToken(_ token: String) {
        deleteToken()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenAccount,
            kSecValueData as String: Data(token.utf8),
            // Auch nach einem Neustart ohne Entsperren nutzbar (Tisch-Handy hängt dauerhaft am Strom)
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private static func deleteToken() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: tokenAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
