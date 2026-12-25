#if canImport(CloudKit)
import CloudKit
import CryptoKit
import Foundation
import os

// icloud sync, cloudkit side. sends sync_outbox to the private database and applies what other devices
// sent. CKSyncEngine handles scheduling, retries, push notifications and change tokens; its state is
// kept in meta so a relaunch picks up where it left off.

public final class CloudSync: CKSyncEngineDelegate, @unchecked Sendable {
    public static let containerID = "iCloud.io.github.jonathangarro.screenbook"
    static let zoneID = CKRecordZone.ID(zoneName: "Screenbook", ownerName: CKCurrentUserDefaultName)
    /// the tmdb key, kept in an encrypted field so only the user's devices can read it
    static let keyRecordName = "setting-tmdb-key"
    /// your streaming services and country, so every device checks the same services
    static let streamingRecordName = "setting-streaming"

    public struct Status: Sendable, Equatable {
        public var lastSynced: Date?
        public var pending: Int = 0
        public var problem: String?
        public init() {}
    }

    private let log = Logger(subsystem: "io.github.jonathangarro.screenbook", category: "sync")
    private let db: Database
    private let paths: AppPaths?
    private let today: @Sendable () -> String
    private var engine: CKSyncEngine!
    private let lock = NSLock()
    private var _status = Status()

    /// called after changes from another device were written, with titles that arrived new
    public var onRemoteChange: (@Sendable ([Title]) -> Void)?
    public var onStatus: (@Sendable (Status) -> Void)?
    /// called after a tmdb key arrived from another device and was saved to this one
    public var onTMDBKey: (@Sendable (String) -> Void)?
    /// called after streaming settings arrived from another device and were saved to this one's config
    public var onStreamingSettings: (@Sendable (AppConfig) -> Void)?

    public var status: Status {
        lock.lock(); defer { lock.unlock() }
        return _status
    }

    /// true when this build is allowed to use icloud. dev builds without the entitlement skip sync
    /// instead of crashing in CloudKit.
    public static var isAvailable: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        return value != nil
        #else
        return true
        #endif
    }

    /// Development or Production. dev builds and release builds talk to separate icloud databases.
    public static var environment: String {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-container-environment" as CFString, nil)
        else { return "Development" }
        return (value as? String) ?? (value as? [String])?.first ?? "Development"
        #elseif DEBUG
        return "Development"
        #else
        return "Production"
        #endif
    }

    public init(db: Database, paths: AppPaths? = nil, today: @escaping @Sendable () -> String) {
        self.db = db
        self.paths = paths
        self.today = today
        // what we know about one environment means nothing in the other: start over when it changes
        if (try? db.meta("sync_env")) != Self.environment {
            try? db.resetSyncState()
            try? db.setMeta("sync_env", Self.environment)
        }
        var saved: CKSyncEngine.State.Serialization?
        if let text = try? db.meta("sync_state"), let data = Data(base64Encoded: text) {
            saved = try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
        }
        let container = CKContainer(identifier: Self.containerID)
        let config = CKSyncEngine.Configuration(database: container.privateCloudDatabase,
                                                stateSerialization: saved, delegate: self)
        engine = CKSyncEngine(config)
    }

    /// queues everything the first time, then hands local changes to the engine
    public func start() {
        if (try? db.meta("sync_seeded")) == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            try? db.seedOutbox()
            try? db.setMeta("sync_seeded", "1")
        }
        pushTMDBKey()
        pushStreamingSettings()
        pushLocalChanges()
    }

    // streaming settings

    /// sends this device's streaming services and country when they changed since the last send. without
    /// `force`, a device that has picked no services sends nothing, so a new iphone does not wipe out the
    /// mac's choices; pass `force` when the person changed them, even to none.
    public func pushStreamingSettings(force: Bool = false) {
        guard let paths else { return }
        let config = ConfigStore.load(paths)
        if !force && config.myServices.isEmpty { return }
        if !force, (try? db.meta("sync_streaming")) == Self.streamingFingerprint(config) { return }
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(Self.recordID(Self.streamingRecordName))])
    }

    static func streamingFingerprint(_ c: AppConfig) -> String {
        "\(c.region)|\(c.myServices.sorted().map(String.init).joined(separator: ","))|\(c.streamingEnabled)|\(c.includeRentBuy)"
    }

    private func streamingRecord(_ id: CKRecord.ID) -> CKRecord? {
        guard let paths else { return nil }
        let c = ConfigStore.load(paths)
        let r = blankRecord(id, type: "Setting")
        r["region"] = c.region
        r["services"] = c.myServices.sorted().map(String.init).joined(separator: ",")
        r["streamingEnabled"] = c.streamingEnabled ? 1 : 0
        r["includeRentBuy"] = c.includeRentBuy ? 1 : 0
        return r
    }

    private func receiveStreaming(_ record: CKRecord) {
        guard let paths else { return }
        var c = ConfigStore.load(paths)
        if let region = record["region"] as? String, !region.isEmpty { c.region = region }
        if let services = record["services"] as? String {
            c.myServices = services.split(separator: ",").compactMap { Int($0) }.sorted()
        }
        if let on = record["streamingEnabled"] as? Int { c.streamingEnabled = on != 0 }
        if let on = record["includeRentBuy"] as? Int { c.includeRentBuy = on != 0 }
        let print = Self.streamingFingerprint(c)
        try? db.setMeta("sync_streaming", print)
        if Self.streamingFingerprint(ConfigStore.load(paths)) == print { return }
        do {
            try ConfigStore.save(c, paths)
            log.info("streaming settings arrived from icloud")
            onStreamingSettings?(c)
        } catch {
            updateStatus { $0.problem = Self.describe(error) }
        }
    }

    /// a setting record from icloud: the tmdb key or the streaming settings
    private func receiveSetting(_ record: CKRecord) {
        if record.recordID.recordName == Self.streamingRecordName { receiveStreaming(record) } else { receiveKey(record) }
    }

    /// sends this device's tmdb key when it is one icloud has not seen from here
    public func pushTMDBKey(force: Bool = false) {
        guard let key = localKey() else { return }
        if !force, (try? db.meta("sync_key")) == Self.fingerprint(key) { return }
        let id = Self.recordID(Self.keyRecordName)
        engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
    }

    private func localKey() -> String? {
        paths.flatMap { APIKeyStore.resolve($0) }
    }

    /// a hash, so the database notes which key was synced without holding a second copy of it
    static func fingerprint(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func receiveKey(_ record: CKRecord) {
        guard let paths, let key = (record.encryptedValues["value"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return }
        try? db.setMeta("sync_key", Self.fingerprint(key))
        if APIKeyStore.resolve(paths) == key { return }
        do {
            try APIKeyStore.save(key, paths)
            log.info("tmdb key arrived from icloud")
            onTMDBKey?(key)
        } catch {
            updateStatus { $0.problem = Self.describe(error) }
        }
    }

    /// moves new outbox entries into the engine, which sends them shortly after
    public func pushLocalChanges() {
        guard let entries = try? db.outbox() else { return }
        var adds: [CKSyncEngine.PendingRecordZoneChange] = []
        var removes: [CKSyncEngine.PendingRecordZoneChange] = []
        for e in entries {
            let id = Self.recordID(e.recordName)
            adds.append(e.isDelete ? .deleteRecord(id) : .saveRecord(id))
            removes.append(e.isDelete ? .saveRecord(id) : .deleteRecord(id))
        }
        engine.state.remove(pendingRecordZoneChanges: removes)
        engine.state.add(pendingRecordZoneChanges: adds)
        updateStatus { $0.pending = entries.count }
    }

    /// asks icloud for other devices' changes
    public func fetchNow() async {
        log.info("fetch requested")
        do {
            // ask for the zone itself: the database level summary can skip changes made from this mac,
            // and it costs the same single request
            try await engine.fetchChanges(.init(scope: .zoneIDs([Self.zoneID])))
            updateStatus { $0.lastSynced = Date(); if $0.problem != nil { $0.problem = nil } }
        } catch {
            log.error("fetch failed: \(error.localizedDescription, privacy: .public)")
            updateStatus { $0.problem = Self.describe(error) }
        }
    }

    /// fetches and sends right away instead of waiting for the engine's schedule
    public func syncNow() async {
        pushLocalChanges()
        do {
            try await engine.fetchChanges()
            try await engine.fetchChanges(.init(scope: .zoneIDs([Self.zoneID])))
            try await engine.sendChanges()
            updateStatus { $0.lastSynced = Date(); $0.problem = nil }
        } catch {
            updateStatus { $0.problem = Self.describe(error) }
        }
    }

    // records

    static func recordID(_ name: String) -> CKRecord.ID {
        CKRecord.ID(recordName: name, zoneID: zoneID)
    }

    private func blankRecord(_ id: CKRecord.ID, type: String) -> CKRecord {
        if let data = try? db.systemFields(id.recordName), let coder = try? NSKeyedUnarchiver(forReadingFrom: data) {
            coder.requiresSecureCoding = true
            defer { coder.finishDecoding() }
            if let record = CKRecord(coder: coder), record.recordType == type { return record }
        }
        return CKRecord(recordType: type, recordID: id)
    }

    private func saveSystemFields(_ record: CKRecord) {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        try? db.setSystemFields(record.recordID.recordName, coder.encodedData)
    }

    /// the record to upload for a pending save, or nil when the row is gone (the engine then drops it)
    func record(for id: CKRecord.ID) -> CKRecord? {
        if id.recordName == Self.streamingRecordName { return streamingRecord(id) }
        if id.recordName == Self.keyRecordName {
            guard let key = localKey() else { return nil }
            let r = blankRecord(id, type: "Setting")
            r.encryptedValues["value"] = key
            return r
        }
        switch SyncName.parse(id.recordName) {
        case .title(let tmdbId, let type):
            guard let t = try? db.syncTitle(tmdbId, type) else { return nil }
            let r = blankRecord(id, type: "Title")
            r["tmdbId"] = t.tmdbId
            r["mediaType"] = t.mediaType.rawValue
            r["title"] = t.title
            r["year"] = t.year
            r["posterPath"] = t.posterPath
            r["regionReleaseDate"] = t.regionReleaseDate
            r["addedOn"] = t.addedOn
            r["watchedOn"] = t.watchedOn
            r["stoppedOn"] = t.stoppedOn
            r["allAvailable"] = t.allAvailable ? 1 : 0
            r["modifiedAt"] = t.modifiedAt
            return r
        case .episode(let tmdbId, let s, let e):
            guard let ep = try? db.syncEpisode(tmdbId, s, e) else { return nil }
            let r = blankRecord(id, type: "WatchedEpisode")
            r["tmdbId"] = ep.tmdbId
            r["season"] = ep.season
            r["episode"] = ep.episode
            r["watchedOn"] = ep.watchedOn
            return r
        case .review(let tmdbId, let type, let season):
            guard let v = try? db.phoneReview(tmdbId, type, season), v.state != .draft else { return nil }
            let r = blankRecord(id, type: "Review")
            r["tmdbId"] = v.tmdbId
            r["mediaType"] = v.mediaType.rawValue
            r["season"] = v.season
            r["titleName"] = v.titleName
            r["noteTitle"] = v.noteTitle
            r["rating"] = v.rating
            r["finishedOn"] = v.finishedOn
            r["body"] = v.body
            r["rewatch"] = v.rewatch ? 1 : 0
            r["base"] = v.base.joined(separator: ",")
            r["replace"] = v.replace ? 1 : 0
            r["version"] = v.version
            r["state"] = v.state.rawValue
            r["message"] = v.message
            r["modifiedAt"] = (try? db.outboxEntry(id.recordName))?.changedAt ?? SyncName.seedTime
            return r
        case nil:
            return nil
        }
    }

    static func change(from r: CKRecord) -> RemoteChange? {
        switch r.recordType {
        case "Title":
            guard let id = r["tmdbId"] as? Int, let type = (r["mediaType"] as? String).flatMap(MediaType.init(rawValue:)) else { return nil }
            return .title(SyncTitle(
                tmdbId: id, mediaType: type, title: r["title"] as? String ?? "", year: r["year"] as? Int,
                posterPath: r["posterPath"] as? String, regionReleaseDate: r["regionReleaseDate"] as? String,
                addedOn: r["addedOn"] as? String ?? "", watchedOn: r["watchedOn"] as? String,
                stoppedOn: r["stoppedOn"] as? String, allAvailable: (r["allAvailable"] as? Int ?? 0) != 0,
                modifiedAt: r["modifiedAt"] as? String ?? SyncName.seedTime))
        case "WatchedEpisode":
            guard let id = r["tmdbId"] as? Int, let s = r["season"] as? Int, let e = r["episode"] as? Int else { return nil }
            return .episode(SyncEpisode(tmdbId: id, season: s, episode: e, watchedOn: r["watchedOn"] as? String))
        case "Review":
            guard let id = r["tmdbId"] as? Int, let type = (r["mediaType"] as? String).flatMap(MediaType.init(rawValue:)),
                  let season = r["season"] as? Int, let state = (r["state"] as? String).flatMap(PhoneReview.State.init(rawValue:))
            else { return nil }
            return .review(PhoneReview(
                tmdbId: id, mediaType: type, season: season, titleName: r["titleName"] as? String ?? "",
                noteTitle: r["noteTitle"] as? String ?? "", rating: r["rating"] as? Double,
                finishedOn: r["finishedOn"] as? String, body: r["body"] as? String ?? "",
                rewatch: (r["rewatch"] as? Int ?? 0) != 0,
                base: (r["base"] as? String ?? "").split(separator: ",").map(String.init),
                replace: (r["replace"] as? Int ?? 0) != 0, version: r["version"] as? String ?? "",
                state: state, message: r["message"] as? String))
        default:
            return nil
        }
    }

    // engine delegate

    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        log.debug("event: \(String(describing: event).prefix(300), privacy: .public)")
        switch event {
        case .stateUpdate(let e):
            if let data = try? JSONEncoder().encode(e.stateSerialization) {
                try? db.setMeta("sync_state", data.base64EncodedString())
            }

        case .accountChange(let e):
            switch e.changeType {
            case .signIn:
                reseed()
            case .switchAccounts:
                try? db.resetSyncState()
                reseed()
            case .signOut:
                try? db.resetSyncState()
                updateStatus { $0.problem = "Not signed in to iCloud" }
            @unknown default:
                break
            }

        case .fetchedDatabaseChanges(let e):
            // the zone was deleted elsewhere (for example icloud data was reset): upload everything again
            if e.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                try? db.resetSyncState()
                reseed()
            }

        case .fetchedRecordZoneChanges(let e):
            var changes: [RemoteChange] = []
            for m in e.modifications {
                saveSystemFields(m.record)
                if m.record.recordType == "Setting" { receiveSetting(m.record); continue }
                if let c = Self.change(from: m.record) { changes.append(c) }
            }
            changes += e.deletions.map { .deleted($0.recordID.recordName) }
            guard !changes.isEmpty else { break }
            do {
                let added = try db.applyRemote(changes, today: today())
                onRemoteChange?(added)
            } catch {
                updateStatus { $0.problem = Self.describe(error) }
            }

        case .sentRecordZoneChanges(let e):
            for record in e.savedRecords {
                saveSystemFields(record)
                if record.recordType == "Setting" {
                    if record.recordID.recordName == Self.streamingRecordName, let paths {
                        try? db.setMeta("sync_streaming", Self.streamingFingerprint(ConfigStore.load(paths)))
                    } else if let key = record.encryptedValues["value"] as? String {
                        try? db.setMeta("sync_key", Self.fingerprint(key))
                    }
                    continue
                }
                try? db.clearOutbox(record.recordID.recordName, sentAt: record["modifiedAt"] as? String)
            }
            for id in e.deletedRecordIDs {
                try? db.setSystemFields(id.recordName, nil)
                try? db.clearOutbox(id.recordName)
            }
            var retry: [CKSyncEngine.PendingRecordZoneChange] = []
            var needsZone = false
            for failure in e.failedRecordSaves {
                let id = failure.record.recordID
                switch failure.error.code {
                case .serverRecordChanged:
                    // someone else saved first: keep their system fields, then the newer change wins
                    guard let server = failure.error.serverRecord else { break }
                    saveSystemFields(server)
                    if server.recordType == "Setting" {
                        // another device saved this setting first: use theirs
                        receiveSetting(server)
                    } else if case .title(let remote)? = Self.change(from: server),
                       let local = try? db.outboxEntry(id.recordName), local.changedAt > remote.modifiedAt {
                        retry.append(.saveRecord(id))
                    } else if case .review(let remote)? = Self.change(from: server) {
                        // applying it decides which side wins, and leaves ours in the outbox when it does
                        _ = try? db.applyRemote([.review(remote)], today: today())
                        if (try? db.outboxEntry(id.recordName)) != nil {
                            retry.append(.saveRecord(id))
                        } else {
                            onRemoteChange?([])
                        }
                    } else if let c = Self.change(from: server) {
                        _ = try? db.applyRemote([c], today: today())
                        try? db.clearOutbox(id.recordName)
                        onRemoteChange?([])
                    }
                case .zoneNotFound:
                    needsZone = true
                    retry.append(.saveRecord(id))
                case .unknownItem:
                    // deleted on the server since we last saw it: save it fresh
                    try? db.setSystemFields(id.recordName, nil)
                    retry.append(.saveRecord(id))
                default:
                    updateStatus { $0.problem = Self.describe(failure.error) }
                }
            }
            for (id, error) in e.failedRecordDeletes {
                // already gone from icloud is as good as deleted
                if error.code == .unknownItem {
                    try? db.setSystemFields(id.recordName, nil)
                    try? db.clearOutbox(id.recordName)
                } else {
                    updateStatus { $0.problem = Self.describe(error) }
                }
            }
            if needsZone {
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
            }
            if !retry.isEmpty { syncEngine.state.add(pendingRecordZoneChanges: retry) }
            let pending = (try? db.outbox().count) ?? 0
            updateStatus {
                $0.pending = pending
                $0.lastSynced = Date()
                if e.failedRecordSaves.isEmpty { $0.problem = nil }
            }

        case .didFetchChanges:
            updateStatus { $0.lastSynced = Date() }

        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                          syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            self.record(for: id)
        }
    }

    // helpers

    private func reseed() {
        engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        try? db.seedOutbox()
        try? db.setMeta("sync_seeded", "1")
        pushTMDBKey(force: true)
        pushStreamingSettings()
        pushLocalChanges()
    }

    private func updateStatus(_ change: (inout Status) -> Void) {
        lock.lock()
        change(&_status)
        let s = _status
        lock.unlock()
        onStatus?(s)
    }

    static func describe(_ error: Error) -> String {
        guard let ck = error as? CKError else { return error.localizedDescription }
        switch ck.code {
        case .notAuthenticated: return "Not signed in to iCloud"
        case .networkUnavailable, .networkFailure: return "Offline, will retry"
        case .quotaExceeded: return "iCloud storage is full"
        default: return ck.localizedDescription
        }
    }
}
#endif
