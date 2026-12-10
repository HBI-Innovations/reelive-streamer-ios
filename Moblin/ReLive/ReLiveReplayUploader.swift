import Foundation
import Network
import UIKit

/**
 Laedt Replays, die auf dem Handy aufgenommen wurden, zu REELIVE hoch.

 Absicht: Ein Replay soll nicht auf dem Geraet liegen bleiben. Es wandert von selbst weg, sobald
 die Bedingungen stimmen - ohne dass jemand daran denken muss.

 Regeln, bewusst so gewaehlt:
 - Standardmaessig nicht ueber Mobilfunk. Beim IRL-Streamen ist die Mobilfunkverbindung fuer den
   Stream da, nicht fuer Uploads. WLAN und LAN-Kabel gehen. Umschaltbar in den Replay-Einstellungen.
 - Auf dem Geraet wird nichts geloescht. Der Upload ist eine Kopie, kein Umzug.
 - Wiederholbar: Die Kennung des Replays ist auch die Kennung auf dem Server. Ein zweiter Versuch
   fuer dasselbe Replay legt nichts doppelt an, der Server erkennt es.
 - Eins nach dem anderen, nie parallel - ein hochladendes Geraet soll den Stream nicht stoeren.

 Tisch-Handy (siehe ReLiveDevice): Ist ein Geraetezugang eingerichtet, gehen alle Replays an den
 Tisch statt an ein Nutzerkonto. Replays eines Buzzers haben Vorrang und tragen die Kennung des
 Buzzers mit, damit der Server sie ihm zuordnet. Ein Buzzer-Replay wartet, bis der Server den Druck
 bestaetigt hat (meist laengst geschehen, wenn das Replay fertig ist).
 */
@MainActor
final class ReLiveReplayUploader: ObservableObject {
    static let shared = ReLiveReplayUploader()

    enum State: Equatable {
        case waiting, uploading(Double), done, failed(String)
    }

    @Published private(set) var states: [UUID: State] = [:]
    @Published private(set) var busy = false
    @Published private(set) var lastError: String?

    private var queue: [ReplaySettings] = []
    private var uploadedIds: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: doneKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: doneKey) }
    }

    /// Replay-Kennung -> Buzzer-Kennung; gespeichert, damit ein Neustart die Zuordnung nicht verliert
    private var eventFor: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: eventKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: eventKey) }
    }

    /// Buzzer-Replays, deren Druck der Server noch nicht bestaetigt hat (Druck-Kennung -> Replay)
    private var awaiting: [UUID: UUID] = [:]
    private var held: Set<UUID> = []
    /// Antworten des Servers, die vor dem fertigen Replay kamen (nil = Server hat nicht geantwortet)
    private var answered: [UUID: String?] = [:]
    private var retryTask: Task<Void, Never>?

    private let doneKey = "relive.upload.done"
    private let eventKey = "relive.upload.events"
    static let enabledKey = "relive.upload.enabled"
    static let wifiOnlyKey = "relive.upload.wifiOnly"
    /// Wann hochgeladen wird: "sofort", "nicht_live" (erst nach der Sendung) oder "spaeter" (nur auf Abruf).
    static let modeKey = "relive.upload.mode"
    /// Einmaliger Abruf (Knopf oder Auftrag vom Server): lädt trotz Modus alles Wartende hoch.
    private var forced = false

    private init() {
        // Standard: an, und nicht ueber Mobilfunk. Erst registrieren, damit die Abfrage unten nicht false liefert.
        UserDefaults.standard.register(defaults: [Self.enabledKey: true, Self.wifiOnlyKey: true,
                                                  Self.modeKey: "nicht_live"])
    }

    var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }
    var wifiOnly: Bool { UserDefaults.standard.bool(forKey: Self.wifiOnlyKey) }
    var queueLength: Int { queue.count }

    var mode: String {
        get { UserDefaults.standard.string(forKey: Self.modeKey) ?? "nicht_live" }
        set {
            guard ["sofort", "nicht_live", "spaeter"].contains(newValue) else { return }
            UserDefaults.standard.set(newValue, forKey: Self.modeKey)
            objectWillChange.send()
            kick()
        }
    }

    /// Darf gerade hochgeladen werden? Während der Sendung nicht (Bandbreite gehört dem Stream).
    private var mayUploadNow: Bool {
        if forced {
            return true
        }
        switch mode {
        case "sofort":
            return true
        case "spaeter":
            return false
        default:
            return !(MoblinApp.globalModel?.isLive ?? false)
        }
    }

    /// Wartende Clips jetzt hochladen (Knopf in der App oder Auftrag `upload_pending`).
    func uploadPendingNow() {
        forced = true
        kick()
    }

    /// Regelmäßig (Heartbeat) und nach Sendeende: Warteschlange anstoßen, falls jetzt erlaubt.
    func kick() {
        guard !queue.isEmpty else {
            forced = false
            return
        }
        Task { await drain() }
    }

    /// Anzahl und Größe der wartenden Clips (für Anzeige und Heartbeat).
    var pendingBytes: Int64 {
        queue.reduce(0) { sum, replay in
            let attributes = try? FileManager.default.attributesOfItem(atPath: replay.url().path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }

    func isUploaded(_ replay: ReplaySettings) -> Bool {
        uploadedIds.contains(replay.id.uuidString)
    }

    /// Neues Replay wurde gerade gespeichert.
    func replayAdded(_ replay: ReplaySettings) {
        enqueue([replay])
    }

    /// Beim Start und beim Zurueckkehren in den Vordergrund: alles Liegengebliebene nachholen.
    func syncPending(_ replays: [ReplaySettings]) {
        enqueue(replays.filter { !isUploaded($0) })
    }

    // MARK: - Buzzer-Replays (Tisch-Handy)

    /// Replay eines Buzzers, dessen Kennung schon bekannt ist (Auftrag vom Server).
    func buzzerReplay(_ replay: ReplaySettings, eventId: String) {
        eventFor[replay.id.uuidString] = eventId
        prioritize(replay)
    }

    /// Replay eines Tastendrucks: wartet auf die Bestaetigung des Servers.
    func awaitEvent(_ replay: ReplaySettings, clientEventId: UUID) {
        if let answer = answered.removeValue(forKey: clientEventId) {
            if let eventId = answer {
                eventFor[replay.id.uuidString] = eventId
            }
            prioritize(replay)
            return
        }
        awaiting[clientEventId] = replay.id
        held.insert(replay.id)
        prioritize(replay)
    }

    /// Der Server hat den Druck bestaetigt (oder nach langem Warten nicht: eventId nil).
    func eventKnown(clientEventId: UUID, eventId: String?) {
        guard let replayId = awaiting.removeValue(forKey: clientEventId) else {
            // Replay noch nicht fertig gesichert - Antwort fuer spaeter merken
            answered[clientEventId] = .some(eventId)
            return
        }
        held.remove(replayId)
        if let eventId {
            eventFor[replayId.uuidString] = eventId
        }
        Task { await drain() }
    }

    private func prioritize(_ replay: ReplaySettings) {
        guard isEnabled, !isUploaded(replay) else { return }
        queue.removeAll { $0.id == replay.id }
        queue.insert(replay, at: 0)
        states[replay.id] = .waiting
        Task { await drain() }
    }

    // MARK: - Warteschlange

    private func enqueue(_ replays: [ReplaySettings]) {
        guard isEnabled else { return }
        for replay in replays where !queue.contains(where: { $0.id == replay.id }) && !isUploaded(replay) {
            queue.append(replay)
            states[replay.id] = .waiting
        }
        Task { await drain() }
    }

    private func drain() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        defer {
            if queue.isEmpty {
                forced = false
            }
        }
        while isEnabled, mayUploadNow, let index = queue.firstIndex(where: { !held.contains($0.id) }) {
            let replay = queue.remove(at: index)
            if isUploaded(replay) { continue }
            do {
                try await upload(replay)
                var done = uploadedIds
                done.insert(replay.id.uuidString)
                uploadedIds = done
                eventFor[replay.id.uuidString] = nil
                states[replay.id] = .done
                lastError = nil
            } catch {
                let text = Self.short(error)
                states[replay.id] = .failed(text)
                lastError = text
                // Hinten wieder anstellen, damit ein dauerhaft scheiternder Upload nicht alle anderen blockiert
                if case UploadError.fileMissing = error {} else {
                    queue.append(replay)
                }
                // Nicht sofort weiter probieren. Am Tisch-Handy von selbst in 30 s erneut,
                // sonst beim naechsten Start oder Replay.
                if ReLiveDevice.storedToken() != nil {
                    scheduleRetry()
                }
                break
            }
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil else { return }
        retryTask = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            retryTask = nil
            await drain()
        }
    }

    private func upload(_ replay: ReplaySettings) async throws {
        let url = replay.url()
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw UploadError.fileMissing
        }
        let id = replay.id.uuidString.lowercased()
        let endpoint: URL?
        let token: String
        var eventId: String?
        if let deviceToken = ReLiveDevice.storedToken() {
            // Tisch-Handy: Replay gehoert dem Tisch
            token = deviceToken
            endpoint = URL(string: "\(ReLiveDevice.shared.server)/api/app/device/replays/\(id)")
            eventId = eventFor[replay.id.uuidString]
        } else {
            guard let userToken = ReLiveAuthManager.storedToken() else {
                throw UploadError.notLoggedIn
            }
            token = userToken
            endpoint = URL(string: "\(reLiveAPIURL)/api/app/replays/\(id)")
        }
        guard let endpoint else {
            throw UploadError.badUrl
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        request.setValue(String(format: "%.2f", replay.duration), forHTTPHeaderField: "X-Replay-Duration")
        request.setValue(ISO8601DateFormatter().string(from: fileDate(url)), forHTTPHeaderField: "X-Replay-Recorded-At")
        request.setValue(UIDevice.current.model, forHTTPHeaderField: "X-Replay-Device")
        request.setValue(ReLiveDevice.appVersion, forHTTPHeaderField: "X-App-Version")
        if let eventId {
            request.setValue(eventId, forHTTPHeaderField: "X-Buzzer-Event")
        }
        request.timeoutInterval = 600

        states[replay.id] = .uploading(0)
        let (data, response) = try await session().upload(for: request, fromFile: url)
        guard let http = response as? HTTPURLResponse else {
            throw UploadError.server("keine Antwort")
        }
        guard http.statusCode == 200 || http.statusCode == 201 else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw UploadError.server(body?["error"] as? String ?? "HTTP \(http.statusCode)")
        }
    }

    /// Eigene Sitzung je Upload, damit die Mobilfunk-Regel sofort greift, wenn sie umgestellt wird.
    /// WLAN und LAN-Kabel sind nie gesperrt.
    private func session() -> URLSession {
        let config = URLSessionConfiguration.default
        config.allowsCellularAccess = !wifiOnly
        config.allowsExpensiveNetworkAccess = !wifiOnly     // persoenlicher Hotspot zaehlt als teuer
        config.allowsConstrainedNetworkAccess = !wifiOnly   // Sparmodus des Nutzers achten
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config)
    }

    private func fileDate(_ url: URL) -> Date {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.creationDate] as? Date ?? Date()
    }

    enum UploadError: Error {
        case notLoggedIn, fileMissing, badUrl
        case server(String)
    }

    private static func short(_ error: Error) -> String {
        switch error {
        case UploadError.notLoggedIn: return "nicht angemeldet"
        case UploadError.fileMissing: return "Datei fehlt"
        case UploadError.badUrl: return "Adresse ungültig"
        case let UploadError.server(text): return text
        default: return (error as NSError).localizedDescription
        }
    }
}
