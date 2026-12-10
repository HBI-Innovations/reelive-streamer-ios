import Foundation

/**
 REELIVE: Sendeeinstellungen aus der Ferne (über den Gerätekanal des Servers).

 Der Server hält je Tisch einen Sollzustand mit fortlaufender `revision`:
 { revision, bitrateKbps?, codec? ("h264"|"h265"), resolution? ("1920x1080"|…), fps? }
 Er kommt per Long-Poll-Auftrag `streamConfig` und zusätzlich in jeder Heartbeat-Antwort
 (`streamConfig`), damit verpasste Änderungen nachgeholt werden. Beide Wege laufen hier durch.

 - Bitrate gilt sofort, auch während der Sendung.
 - Codec, Auflösung und Bildrate werden nur im Stillstand übernommen. Während der Sendung bleiben
   sie „ausstehend“, bis die Sendung endet oder der Server ausdrücklich `restart` schickt
   (Auftrag `restartStream`, einmal je Revision).
 */
@MainActor
final class ReLiveRemoteSettings {
    static let shared = ReLiveRemoteSettings()

    private static let appliedKey = "relive.streamConfig.appliedRevision"
    private static let restartKey = "relive.streamConfig.restartRevision"

    /// Zuletzt vom Server erhaltener Sollzustand.
    private(set) var desired: [String: Any]?
    private(set) var desiredRevision = 0
    private var desiredTableId: String?
    private static let bitrateKey = "relive.streamConfig.bitrateRevision"

    /// Gespeichert je Tisch, damit ein Tischwechsel neue Vorgaben nicht blockiert
    /// und ein App-Neustart lokale Werte nicht erneut überschreibt.
    private static func key(_ base: String) -> String {
        "\(base).\(ReLiveAuthManager.shared.selectedTable?.id ?? "-")"
    }

    /// Revision, deren Bitrate angewandt ist.
    private(set) var bitrateRevision: Int {
        get { UserDefaults.standard.integer(forKey: Self.key(Self.bitrateKey)) }
        set { UserDefaults.standard.set(newValue, forKey: Self.key(Self.bitrateKey)) }
    }

    /// Revision, deren Codec/Auflösung/Bildrate angewandt sind.
    private(set) var encoderRevision: Int {
        get { UserDefaults.standard.integer(forKey: Self.key(Self.appliedKey)) }
        set { UserDefaults.standard.set(newValue, forKey: Self.key(Self.appliedKey)) }
    }

    private(set) var lastError: String?
    private var restarting = false

    /// Neuer Sollzustand vom Server. Gleiche oder ältere Revision: nichts zu tun.
    func receive(_ config: [String: Any], model: Model) {
        guard let revision = config["revision"] as? Int else {
            return
        }
        // Tischwechsel: Sollzustand des alten Tisches verwerfen.
        let tableId = ReLiveAuthManager.shared.selectedTable?.id
        if tableId != desiredTableId {
            desired = nil
            desiredRevision = 0
            desiredTableId = tableId
        }
        if revision > desiredRevision {
            desired = config
            desiredRevision = revision
        }
        apply(model: model)
    }

    /// Wendet an, was gerade geht. Wird auch nach Sendeende aufgerufen.
    func apply(model: Model) {
        guard let desired else {
            return
        }
        let stream = model.stream
        if bitrateRevision < desiredRevision {
            if let kbps = desired["bitrateKbps"] as? Int, kbps >= 300, kbps <= 50000 {
                model.setBitrate(bitrate: UInt32(kbps * 1000))
            }
            bitrateRevision = desiredRevision
        }
        guard encoderRevision < desiredRevision, !restarting else {
            return
        }
        guard !model.isLive, !model.isRecording else {
            return
        }
        var changed = false
        if let codec = desired["codec"] as? String {
            let value: SettingsStreamCodec? = switch codec.lowercased() {
            case "h264": .h264avc
            case "h265", "hevc": .h265hevc
            default: nil
            }
            if let value, stream.codec != value {
                stream.codec = value
                changed = true
            }
        }
        if let resolution = desired["resolution"] as? String,
           let value = SettingsStreamResolution(rawValue: resolution),
           stream.resolution != value
        {
            stream.resolution = value
            changed = true
        }
        if let fps = desired["fps"] as? Int, fpss.contains(fps), stream.fps != fps {
            stream.fps = fps
            changed = true
        }
        if changed {
            model.reloadStreamIfEnabled(stream: stream)
            model.storeSettings()
        }
        encoderRevision = desiredRevision
        lastError = nil
    }

    /// Ausdrücklicher Neustart vom Server, damit ausstehende Werte während der Sendung greifen.
    /// Einmal je Revision; ein Stopp durch den Nutzer in der Zwischenzeit bricht ab.
    func restart(revision: Int, model: Model) async -> (Bool, String?) {
        if UserDefaults.standard.integer(forKey: Self.key(Self.restartKey)) >= revision {
            return (true, "bereits neu gestartet")
        }
        guard model.isLive else {
            apply(model: model)
            return (true, "nicht auf Sendung, direkt übernommen")
        }
        guard !restarting else {
            return (false, "Neustart läuft schon")
        }
        UserDefaults.standard.set(revision, forKey: Self.key(Self.restartKey))
        restarting = true
        _ = model.stopStream()
        restarting = false
        apply(model: model)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        // Hat in der Zwischenzeit jemand am Handy etwas gestartet oder den Tisch gewechselt?
        guard !model.isLive, ReLiveAuthManager.shared.selectedTable != nil else {
            return (false, "abgebrochen")
        }
        model.startStream()
        return (model.isLive, model.isLive ? nil : "Start fehlgeschlagen")
    }

    /// Ist-Werte für den Heartbeat.
    func report(model: Model) -> [String: Any] {
        let stream = model.stream
        var result: [String: Any] = [
            "desiredRevision": desiredRevision,
            "bitrateRevision": bitrateRevision,
            "encoderRevision": encoderRevision,
            "encoderPending": encoderRevision < desiredRevision,
            "targetBitrate": Int(stream.bitrate),
            "codec": stream.codec == .h264avc ? "h264" : "h265",
            "resolution": stream.resolution.rawValue,
            "fps": stream.fps,
        ]
        if model.isLive {
            result["measuredBitrate"] = Int(model.media.getVideoStreamBitrate(bitrate: stream.bitrate))
        }
        if let lastError {
            result["error"] = lastError
        }
        return result
    }
}
