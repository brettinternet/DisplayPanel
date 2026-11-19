import Foundation
import Darwin

enum RecoveryState: String, Codable {
    case captured, armed, disabling, disabled, mirrored, restoring, verified, restored, needsAttention
    var resolved: Bool { self == .verified || self == .restored }
}

enum PublicMirrorRemovalState: String, Codable {
    case captured, mirrored, restoring, restored, cancelled, needsAttention
    // An exact pre-operation match retires an unchanged Hide, not a claim
    // that this display has returned to the session's original coordinates.
    var resolved: Bool { self == .restored || self == .cancelled }
}

struct PublicMirrorRemoval: Codable, Equatable, Identifiable {
    let id: UUID
    let targetUUID: String
    var targetID: UInt32
    // Changes only when a later Hide removes this display's source and moves
    // the mirror onto that Hide's source (movedBy).
    var sourceUUID: String
    var sourceID: UInt32
    var movedBy: UUID?
    var beforeOperation: RecoverySnapshot
    var state: PublicMirrorRemovalState
    var failure: String?
    // Durable pre-Show snapshot. Partial-Show postconditions must survive a
    // crash after completion and must not disappear on read-only inspection.
    var restoreFrom: RecoverySnapshot?

    init(target: RecoveryDisplay, source: RecoveryDisplay, beforeOperation: RecoverySnapshot,
         state: PublicMirrorRemovalState = .captured) {
        id = UUID()
        targetUUID = target.uuid
        targetID = target.id
        sourceUUID = source.uuid
        sourceID = source.id
        self.beforeOperation = beforeOperation
        self.state = state
    }
}

enum SessionDisconnectState: String, Codable {
    // Intent saved before the private write; grants nothing.
    case turningOff
    // Completion may have run. Show may reconnect the saved ID once while it's absent.
    case off
    // The one reconnect may have run; never repeated.
    case reconnecting
    case restored, cancelled, needsAttention
    var resolved: Bool { self == .restored || self == .cancelled }
}

/// A display turned off for this login session with the private setter.
/// `target` is a private-metadata capture (connector, identity evidence) of
/// the saved display; its ID is never renumbered while the display is offline.
struct SessionDisconnect: Codable, Equatable, Identifiable {
    let id: UUID
    var target: RecoveryDisplay
    var state: SessionDisconnectState
    var failure: String?

    init(target: RecoveryDisplay, state: SessionDisconnectState = .turningOff) {
        id = UUID()
        self.target = target
        self.state = state
    }

    var targetUUID: String { target.uuid }
    var targetID: UInt32 { target.id }
}

struct PublicMirrorSession: Codable, Equatable {
    let version: Int
    var baseline: RecoverySnapshot
    var removals: [PublicMirrorRemoval]
    // Absent until a display is turned off, keeping older journals unchanged.
    var disconnects: [SessionDisconnect]?

    init(baseline: RecoverySnapshot, removals: [PublicMirrorRemoval], disconnects: [SessionDisconnect]? = nil) {
        version = 1
        self.baseline = baseline
        self.removals = removals
        self.disconnects = disconnects
    }

    var unresolvedDisconnects: [SessionDisconnect] { (disconnects ?? []).filter { !$0.state.resolved } }
    var turnedOff: Set<String> { Set(unresolvedDisconnects.map(\.targetUUID)) }

    /// Turned-off displays absent from `current`. They keep their saved ID.
    func offline(in current: RecoverySnapshot) -> Set<String> {
        turnedOff.subtracting(current.displays.map(\.uuid))
    }

    /// Saved displays absent from `current` that no unresolved removal or Turn
    /// off involves, e.g. a monitor still dark after wake for a panel refresh.
    func absentBystanders(in current: RecoverySnapshot) -> Set<String> {
        let involved = removals.filter { !$0.state.resolved }.flatMap { [$0.targetUUID, $0.sourceUUID] }
        return Set(baseline.displays.map(\.uuid)).subtracting(current.displays.map(\.uuid))
            .subtracting(involved).subtracting(turnedOff)
    }

    /// The session as mirror checks see it: displays turned off and absent
    /// from `current` are left out of every saved snapshot. Absent bystanders
    /// are left out only for wake resume and its verification; Show still
    /// needs the full set.
    func visible(in current: RecoverySnapshot, leavingOutAbsentBystanders: Bool = false) -> PublicMirrorSession {
        var offline = offline(in: current)
        if leavingOutAbsentBystanders { offline.formUnion(absentBystanders(in: current)) }
        guard !offline.isEmpty else { return self }
        var view = self
        view.baseline = baseline.excluding(offline)
        for index in view.removals.indices {
            view.removals[index].beforeOperation = removals[index].beforeOperation.excluding(offline)
            view.removals[index].restoreFrom = removals[index].restoreFrom?.excluding(offline)
        }
        return view
    }

    /// Writes back removal progress made on a `visible(in:)` view. Saved
    /// snapshots keep the displays the view left out.
    mutating func adoptRemovals(from view: PublicMirrorSession) {
        removals = view.removals.enumerated().map { index, seen in
            guard removals.indices.contains(index), removals[index].id == seen.id else { return seen }
            var merged = seen
            merged.beforeOperation = removals[index].beforeOperation
            if seen.restoreFrom != nil { merged.restoreFrom = removals[index].restoreFrom ?? seen.restoreFrom }
            return merged
        }
    }
}

struct RecoveryJournal: Codable {
    var version: Int
    let id: UUID
    let createdAt: Date
    var snapshot: RecoverySnapshot
    let verifyOnly: Bool
    let deadline: Date?
    var state: RecoveryState
    var trigger: String?
    var failure: String?
    // A new baseline may supersede an archived previous-session or renumbered
    // public journal.
    // The archived transaction remains unresolved evidence, not a verified restore.
    var supersedesJournalID: UUID?
    // Diagnostics only; never used to signal or identify a process for recovery.
    var watchdogPID: Int32?
    var reenableAttempted: Bool?
    // Absent in legacy/public-only captures; never inferred from disappearance.
    var disabledByUsID: UInt32?
    // Write-ahead attempt, not proof of a successful commit. Recovery must
    // consider a missing target even if the post-commit save never happened.
    var disableAttempted: Bool?
    // Successful staging is durable before completion can consume the
    // transaction. Pre-staging intent alone never authorizes private recovery.
    var disableStaged: Bool?
    // Final validation passed and completion may have been invoked. Staging
    // alone (including older journals) cannot authorize private recovery.
    var disableCommitStarted: Bool?
    var disableCompleted: Bool?
    var privateRecoveryClosed: Bool?
    var privateLease: Bool?
    // Public mirror intent only; original topology remains in snapshot.
    var mirrorTargetID: UInt32?
    var mirrorSourceID: UInt32?
    // Versioned atomic multi-display public-mirror session. Absent in legacy
    // journals and private-disable transactions.
    var publicMirrorSession: PublicMirrorSession?

    init(snapshot: RecoverySnapshot, verifyOnly: Bool = false, timeout: TimeInterval? = nil,
         disabledByUsID: UInt32? = nil, disableStaged: Bool? = nil, disableCommitStarted: Bool? = nil,
         publicMirrorSession: PublicMirrorSession? = nil) {
        let now = Date()
        version = publicMirrorSession == nil ? 2 : 3
        id = UUID(); createdAt = now; self.snapshot = snapshot
        self.publicMirrorSession = publicMirrorSession
        self.disabledByUsID = disabledByUsID
        self.disableStaged = disableStaged
        self.disableCommitStarted = disableCommitStarted
        self.verifyOnly = verifyOnly
        deadline = timeout.map { now.addingTimeInterval($0) }
        state = .captured
    }

    func validate() throws {
        guard version == 1 || version == 2 || version == 3 else { throw RecoveryError.unsafe("unsupported journal version \(version)") }
        let displays = snapshot.displays
        guard !snapshot.bootSession.isEmpty, !snapshot.osBuild.isEmpty,
              snapshot.userID == getuid(), !displays.isEmpty, displays.count <= 128,
              Set(displays.map(\.uuid)).count == displays.count,
              Set(displays.map(\.id)).count == displays.count,
              displays.filter(\.main).count == 1,
              createdAt.timeIntervalSince1970.isFinite else {
            throw RecoveryError.unsafe("invalid snapshot identity or display set")
        }
        if version == 3 || publicMirrorSession != nil {
            let disconnects = publicMirrorSession?.disconnects ?? []
            guard version == 3, let publicMirrorSession,
                  publicMirrorSession.version == 1,
                  publicMirrorSession.baseline == snapshot,
                  !publicMirrorSession.removals.isEmpty || !disconnects.isEmpty,
                  publicMirrorSession.removals.count <= 128, disconnects.count <= 128,
                  disabledByUsID == nil, disableAttempted == nil, disableStaged == nil,
                  disableCommitStarted == nil, disableCompleted == nil, privateLease != true,
                  !verifyOnly, deadline == nil, reenableAttempted == nil,
                  Set(publicMirrorSession.removals.map(\.id)).count == publicMirrorSession.removals.count,
                  Set(disconnects.map(\.id)).count == disconnects.count,
                  publicMirrorSession.unresolvedDisconnects.count <= 1 else {
                throw RecoveryError.unsafe("invalid public mirror session")
            }
            for disconnect in disconnects {
                guard let saved = displays.first(where: { $0.uuid == disconnect.targetUUID }),
                      saved.id == disconnect.targetID, saved.vendor == disconnect.target.vendor,
                      saved.model == disconnect.target.model, saved.serial == disconnect.target.serial,
                      !saved.builtin, !disconnect.target.builtin, saved.active, saved.mirrorUUID == nil,
                      disconnect.target.connector?.isEmpty == false,
                      disconnect.target.identityEvidence?.transport?.isEmpty == false else {
                    throw RecoveryError.unsafe("invalid turned-off display identity")
                }
            }
            // Snapshots taken while a display was turned off lack only that display.
            let disconnectTargets = Set(disconnects.map(\.targetUUID))
            func validateSaved(_ saved: RecoverySnapshot) throws {
                let missing = Set(displays.map(\.uuid)).subtracting(saved.displays.map(\.uuid))
                guard missing.isSubset(of: disconnectTargets),
                      saved.displays.count + missing.count == displays.count else {
                    throw RecoveryError.unsafe("invalid public mirror removal identity")
                }
                try snapshot.excluding(missing).validateRestoration(to: saved)
            }
            let turnedOff = publicMirrorSession.turnedOff
            var activeTargets = Set<String>()
            for removal in publicMirrorSession.removals {
                guard UUID(uuidString: removal.targetUUID) != nil,
                      UUID(uuidString: removal.sourceUUID) != nil,
                      removal.targetUUID == removal.targetUUID.lowercased(),
                      removal.sourceUUID == removal.sourceUUID.lowercased(),
                      removal.targetUUID != removal.sourceUUID,
                      let target = displays.first(where: { $0.uuid == removal.targetUUID && $0.id == removal.targetID }),
                      let source = displays.first(where: { $0.uuid == removal.sourceUUID && $0.id == removal.sourceID }),
                      !target.builtin, target.active, source.active, target.mirrorUUID == nil,
                      source.mirrorUUID == nil,
                      removal.state.resolved ||
                        (!turnedOff.contains(removal.targetUUID) && !turnedOff.contains(removal.sourceUUID)) else {
                    throw RecoveryError.unsafe("invalid public mirror removal identity")
                }
                try validateSaved(removal.beforeOperation)
                if let restoreFrom = removal.restoreFrom {
                    try validateSaved(restoreFrom)
                    try RecoveryJournal(snapshot: restoreFrom).validate()
                }
                // A moved mirror's source was checked by the Hide that moved it.
                let sourceOperation = try removal.movedBy.map { id -> RecoverySnapshot in
                    guard let mover = publicMirrorSession.removals.first(where: { $0.id == id }),
                          mover.id != removal.id else {
                        throw RecoveryError.unsafe("invalid moved public mirror source")
                    }
                    return mover.beforeOperation
                } ?? removal.beforeOperation
                guard let operationTarget = removal.beforeOperation.displays.first(where: { $0.uuid == removal.targetUUID }),
                      operationTarget.mirrorUUID == nil, operationTarget.active,
                      let operationSource = sourceOperation.displays.first(where: { $0.uuid == removal.sourceUUID }),
                      operationSource.active, operationSource.mirrorUUID == nil else {
                    throw RecoveryError.unsafe("invalid public mirror pre-operation topology")
                }
                if !removal.state.resolved {
                    guard activeTargets.insert(removal.targetUUID).inserted else {
                        throw RecoveryError.unsafe("multiple unresolved removals for one target")
                    }
                }
            }
            if publicMirrorSession.removals.count == 1,
               mirrorTargetID != nil || mirrorSourceID != nil {
                guard mirrorTargetID == publicMirrorSession.removals[0].targetID,
                      mirrorSourceID == publicMirrorSession.removals[0].sourceID else {
                    throw RecoveryError.unsafe("public mirror compatibility fields mismatch")
                }
            } else if mirrorTargetID != nil || mirrorSourceID != nil {
                throw RecoveryError.unsafe("multi-display session cannot have singleton mirror fields")
            }
        } else if mirrorTargetID != nil || mirrorSourceID != nil || state == .mirrored {
            guard let target = displays.first(where: { $0.id == mirrorTargetID }),
                  let source = displays.first(where: { $0.id == mirrorSourceID }),
                  target.id != source.id, !target.builtin, target.active, source.active,
                  displays.allSatisfy({ $0.mirrorUUID == nil }),
                  disabledByUsID == nil, privateLease != true, !verifyOnly, deadline == nil else {
                throw RecoveryError.unsafe("invalid public mirror journal")
            }
        }
        if let deadline {
            guard (1...60).contains(deadline.timeIntervalSince(createdAt)) else {
                throw RecoveryError.unsafe("watchdog deadline must be 1–60 seconds after capture")
            }
        }
        for display in displays {
            if let digest = display.colorProfileDateIndependentDigest {
                func isSHA256(_ value: String) -> Bool {
                    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                }
                guard let raw = display.colorProfileDigest, isSHA256(raw), isSHA256(digest) else {
                    throw RecoveryError.unsafe("invalid ICC fingerprint evidence")
                }
            }
            guard UUID(uuidString: display.uuid) != nil, display.id != 0,
                  display.mode.width > 0, display.mode.height > 0,
                  display.mode.pixelWidth > 0, display.mode.pixelHeight > 0,
                  display.mode.refreshRate.isFinite, display.mode.refreshRate >= 0,
                  display.rotation.isFinite else { throw RecoveryError.unsafe("invalid display snapshot") }
            if let mirror = display.mirrorUUID {
                guard mirror != display.uuid,
                      displays.contains(where: { $0.uuid == mirror && $0.mirrorUUID == nil }) else {
                    throw RecoveryError.unsafe("invalid mirror relationship")
                }
            }
        }
    }
}

private struct StablePublicMirrorRemovalIdentity: Codable {
    let id: UUID
    let targetUUID: String
    let targetID: UInt32
    let sourceUUID: String
    let sourceID: UInt32
    let beforeOperationIdentity: String?
    let state: String
    let failure: String?
    let restoreFromIdentity: String?
}

private struct StableSessionDisconnectIdentity: Codable {
    let id: UUID
    let targetUUID: String
    let state: String
    let failure: String?
}

private struct StablePublicMirrorSessionIdentity: Codable {
    let version: Int
    let baselineIdentity: String?
    let removals: [StablePublicMirrorRemovalIdentity]
    let disconnects: [StableSessionDisconnectIdentity]?
}

private struct StableMirrorJournalIdentity: Codable {
    let id: UUID
    let state: String
    let trigger: String?
    let failure: String?
    let baselineIdentity: String?
    let sessionIdentity: String?
    let mirrorTargetID: UInt32?
    let mirrorSourceID: UInt32?
}

extension RecoveryJournal {
    /// Changes only when this journal's intent does: same-boot display and mode
    /// renumbering adopted by inspection keeps it (wake checks exact IDs live).
    func wakeResumeIdentity() -> String? {
        let sessionIdentity = publicMirrorSession.flatMap { session -> String? in
            let stable = StablePublicMirrorSessionIdentity(
                version: session.version,
                baselineIdentity: session.baseline.stableTopologyIdentity(ignoringRenumbering: true),
                removals: session.removals.map { removal in
                    StablePublicMirrorRemovalIdentity(
                        id: removal.id, targetUUID: removal.targetUUID, targetID: 0,
                        sourceUUID: removal.sourceUUID, sourceID: 0,
                        beforeOperationIdentity: removal.beforeOperation.stableTopologyIdentity(ignoringRenumbering: true),
                        state: removal.state.rawValue, failure: removal.failure,
                        restoreFromIdentity: removal.restoreFrom?.stableTopologyIdentity(ignoringRenumbering: true)
                    )
                },
                disconnects: session.disconnects?.map {
                    StableSessionDisconnectIdentity(id: $0.id, targetUUID: $0.targetUUID,
                                                    state: $0.state.rawValue, failure: $0.failure)
                }
            )
            return stableRecoveryDigest(stable)
        }
        return stableRecoveryDigest(StableMirrorJournalIdentity(
            id: id, state: state.rawValue, trigger: trigger, failure: failure,
            baselineIdentity: wakeBaselineIdentity(),
            sessionIdentity: sessionIdentity, mirrorTargetID: mirrorTargetID.map { _ in 0 },
            mirrorSourceID: mirrorSourceID.map { _ in 0 }
        ))
    }

    func wakeBaselineIdentity() -> String? {
        (publicMirrorSession?.baseline ?? snapshot).stableTopologyIdentity(ignoringRenumbering: true)
    }
}

/// A private directory, atomic replacement, explicit fsync, and an advisory
/// process-held lock. Unresolved journals cannot be overwritten by a new trial.
final class RecoveryStore {
    static let defaultURL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("Library/Application Support/DisplayPanel/Recovery/current.json")
    // All CLI recovery writers/helpers also hold this lock, including those
    // using custom journals. Other display applications cannot honor it.
    static func operationLock() -> RecoveryStore {
        RecoveryStore(url: defaultURL.deletingLastPathComponent().appendingPathComponent("operation"))
    }

    let url: URL
    private var lockFD: Int32?

    init(url: URL = defaultURL) { self.url = url.standardizedFileURL }
    deinit { unlock() }

    func lock() throws {
        guard lockFD == nil else { throw RecoveryError.unsafe("journal lock already held") }
        try prepareDirectory()
        let fd = open(url.appendingPathExtension("lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw RecoveryError.unsafe("cannot open recovery lock") }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw RecoveryError.unsafe("recovery is busy or lock permissions are unsafe")
        }
        lockFD = fd
    }

    func unlock() {
        if let fd = lockFD { _ = flock(fd, LOCK_UN); close(fd); lockFD = nil }
    }

    func exists() throws -> Bool {
        try prepareDirectory()
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        guard errno == ENOENT else { throw RecoveryError.unsafe("cannot inspect existing journal") }
        return false
    }

    func load() throws -> RecoveryJournal {
        try prepareDirectory()
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryError.unsafe("cannot read journal at \(url.path)") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(),
              info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
              info.st_size > 0, info.st_size <= 1_048_576 else {
            throw RecoveryError.unsafe("unsafe journal permissions, type, or size")
        }
        let data = try file.readToEnd() ?? Data()
        let journal = try JSONDecoder().decode(RecoveryJournal.self, from: data)
        try journal.validate()
        return journal
    }

    func create(_ journal: RecoveryJournal) throws {
        guard lockFD != nil else { throw RecoveryError.unsafe("journal write requires lock") }
        var info = stat()
        if lstat(url.path, &info) == 0 {
            let previous = try load()
            guard previous.state.resolved else {
                throw RecoveryError.unsafe("unresolved journal \(previous.id); verify or restore it before capturing again")
            }
            try archive(previous)
        } else if errno != ENOENT {
            throw RecoveryError.unsafe("cannot inspect existing journal")
        }
        try save(journal)
    }

    /// Only the guarded public recovery path may replace unresolved evidence.
    /// Archive durability precedes replacement; failure leaves current intact.
    func supersedePublicMirror(_ previous: RecoveryJournal, with journal: RecoveryJournal,
                               revalidate: () throws -> Void) throws {
        guard lockFD != nil, previous.isPublicMirrorOnly, !previous.state.resolved,
              previous.hasStaleDisplayIDs(journal.snapshot),
              journal.supersedesJournalID == previous.id,
              stableRecoveryDigest(try load()) == stableRecoveryDigest(previous) else {
            throw RecoveryError.unsafe("journal cannot be superseded; keep recovery evidence")
        }
        try journal.validate()
        try archive(previous)
        try revalidate()
        try save(journal)
    }

    private func archive(_ previous: RecoveryJournal) throws {
        let archive = url.deletingLastPathComponent().appendingPathComponent("recovery-\(previous.id.uuidString).json")
        let data = try Data(contentsOf: url)
        let created = open(archive.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if created >= 0 {
            let file = FileHandle(fileDescriptor: created, closeOnDealloc: true)
            try file.write(contentsOf: data)
            guard fsync(created) == 0 else { throw RecoveryError.unsafe("cannot synchronize recovery archive") }
        } else {
            guard errno == EEXIST else { throw RecoveryError.unsafe("cannot create recovery archive") }
            let fd = open(archive.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw RecoveryError.unsafe("unsafe recovery archive") }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_uid == getuid(),
                  info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o077 == 0,
                  info.st_size == data.count, try file.readToEnd() == data else {
                throw RecoveryError.unsafe("conflicting recovery archive; preserve both files for inspection")
            }
            guard fsync(fd) == 0 else { throw RecoveryError.unsafe("cannot synchronize recovery archive") }
        }
        let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard directory >= 0 else { throw RecoveryError.unsafe("cannot open archive directory") }
        defer { close(directory) }
        guard fsync(directory) == 0 else { throw RecoveryError.unsafe("cannot synchronize archive directory") }
    }

    func save(_ journal: RecoveryJournal) throws {
        guard lockFD != nil else { throw RecoveryError.unsafe("journal write requires lock") }
        try journal.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(journal)
        // .atomic is the existing project's journal convention; restrictive
        // permissions and synchronization are added before acknowledging READY.
        try data.write(to: url, options: [.atomic])
        guard chmod(url.path, 0o600) == 0 else { throw RecoveryError.unsafe("cannot secure journal") }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw RecoveryError.unsafe("cannot synchronize journal") }
        defer { close(fd) }
        guard fsync(fd) == 0 else { throw RecoveryError.unsafe("cannot synchronize journal") }
        let directoryFD = open(url.deletingLastPathComponent().path, O_RDONLY | O_CLOEXEC)
        guard directoryFD >= 0 else { throw RecoveryError.unsafe("cannot synchronize journal directory") }
        defer { close(directoryFD) }
        guard fsync(directoryFD) == 0 else { throw RecoveryError.unsafe("cannot synchronize journal directory") }
    }

    private func prepareDirectory() throws {
        let directory = url.deletingLastPathComponent()
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            guard errno == ENOENT else { throw RecoveryError.unsafe("cannot inspect journal directory") }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                   attributes: [.posixPermissions: 0o700])
        }
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else {
            throw RecoveryError.unsafe("journal directory must be owned by you, mode 0700, and not a symlink: \(directory.path)")
        }
    }
}
