import Foundation
import AppKit
import CoreGraphics
import Darwin

public enum RecoveryError: Error, CustomStringConvertible, LocalizedError {
    case unsafe(String)
    case modeUnavailable(displayUUID: String, mode: String, name: String? = nil)
    public var description: String { "display recovery: \(reason)" }
    public var errorDescription: String? { description }

    /// The message without the "display recovery:" prefix, for wrapping.
    var reason: String {
        switch self {
        case .unsafe(let reason): return reason
        case .modeUnavailable(let uuid, let mode, let name):
            // Name the monitor: it is often not the one being shown.
            let monitor = name ?? uuid
            return "original mode unavailable for \(monitor) (\(uuid)): \(mode). Switch \(monitor) to its Mac input, then retry Show. The journal is retained."
        }
    }

    /// Wrap any error as .unsafe without repeating the prefix.
    static func reason(of error: Error) -> String {
        (error as? RecoveryError)?.reason ?? String(describing: error)
    }
}

public struct RecoveryMode: Codable, Equatable {
    public let id: Int32
    public let width: Int
    public let height: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let refreshRate: Double
    public let flags: UInt32

    init(_ mode: CGDisplayMode) {
        id = mode.ioDisplayModeID
        width = mode.width; height = mode.height
        pixelWidth = mode.pixelWidth; pixelHeight = mode.pixelHeight
        refreshRate = mode.refreshRate; flags = mode.ioFlags
    }

    public var description: String {
        "\(width)×\(height) at \(refreshRate) Hz (pixels \(pixelWidth)×\(pixelHeight), mode \(id), flags \(flags))"
    }

    // IDs are only meaningful in the captured boot. Still compare the mode's
    // attributes: a reused mode ID alone is not a restoration identity.

    /// The same mode in a rebuilt mode table. A relink can renumber a monitor's
    /// modes within a boot and move its default marker (recorded on AW3425DW:
    /// 3440×1440 at 60 Hz went from mode 61, default, to mode 103).
    func isRenumbering(of saved: RecoveryMode) -> Bool {
        renumberingInvariant == saved.renumberingInvariant
    }

    /// This mode as `modes` offers it: itself, or its single renumbering. A top
    /// refresh rate is listed twice, with and without the default marker
    /// (AW3425DW 240 Hz: modes 99 and 100), so the twin with equal flags wins.
    func offered(in modes: [RecoveryMode]) -> RecoveryMode? {
        if modes.contains(self) { return self }
        let renumberings = modes.filter { $0.isRenumbering(of: self) }
        if renumberings.count == 1 { return renumberings[0] }
        let sameFlags = renumberings.filter { $0.flags == flags }
        return sameFlags.count == 1 ? sameFlags[0] : nil
    }

    /// One offered mode per refresh rate at this mode's size, scale and flags:
    /// this mode itself, else the default-marked twin a top rate is listed with.
    func refreshRateChoices(in modes: [RecoveryMode]) -> [RecoveryMode] {
        let peers = modes.filter {
            $0.width == width && $0.height == height && $0.pixelWidth == pixelWidth &&
                $0.pixelHeight == pixelHeight && $0.flags & ~Self.defaultFlag == flags & ~Self.defaultFlag
        }
        return Set(peers.map(\.refreshRate)).sorted().compactMap { rate in
            let twins = peers.filter { $0.refreshRate == rate }
            return twins.first { $0 == self } ?? twins.first { $0.flags & Self.defaultFlag != 0 } ?? twins.first
        }
    }

    private static let defaultFlag: UInt32 = 0x4 // kDisplayModeDefaultFlag

    /// This mode without its table position or default marker.
    var renumberingInvariant: RecoveryMode {
        RecoveryMode(id: 0, width: width, height: height, pixelWidth: pixelWidth,
                     pixelHeight: pixelHeight, refreshRate: refreshRate, flags: flags & ~Self.defaultFlag)
    }

    private init(id: Int32, width: Int, height: Int, pixelWidth: Int, pixelHeight: Int,
                 refreshRate: Double, flags: UInt32) {
        self.id = id
        self.width = width; self.height = height
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.refreshRate = refreshRate; self.flags = flags
    }
}

struct RecoveryDisplay: Codable, Equatable {
    let uuid: String
    var id: UInt32
    let name: String?
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    let builtin: Bool
    let main: Bool
    let active: Bool
    var x: Int32
    var y: Int32
    var rotation: Double
    let mirrorUUID: String?
    var mode: RecoveryMode
    let colorSpace: String?
    let colorProfileDigest: String?
    // Optional for legacy journals and profiles ineligible for normalization.
    let colorProfileDateIndependentDigest: String?
    let connector: String?
    var identityEvidence: RecoveryIdentityEvidence? = nil

    func hasSameColorProfile(as other: Self) -> Bool {
        if colorProfileDigest == other.colorProfileDigest { return true }
        guard colorProfileDigest != nil, other.colorProfileDigest != nil,
              let digest = colorProfileDateIndependentDigest,
              let otherDigest = other.colorProfileDateIndependentDigest else { return false }
        return digest == otherDigest
    }
}

private struct StableRecoveryDisplayIdentity: Codable {
    let uuid: String
    let id: UInt32
    let vendor: UInt32
    let model: UInt32
    let serial: UInt32
    let builtin: Bool
    let main: Bool
    let active: Bool
    let x: Int32
    let y: Int32
    var rotation: Double
    let mirrorUUID: String?
    let mode: RecoveryMode
    let colorSpace: String?
    let colorProfileIdentity: String?
    let connector: String?
}

private struct StableRecoveryTopologyIdentity: Codable {
    let bootSession: String
    let osBuild: String
    let userID: UInt32
    let displays: [StableRecoveryDisplayIdentity]
}

func stableRecoveryDigest<T: Encodable>(_ value: T) -> String? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value) else { return nil }
    return RecoveryColorProfile.digest(data)
}

struct RecoverySnapshot: Codable, Equatable {
    let bootSession: String
    let osBuild: String
    let userID: UInt32
    let displays: [RecoveryDisplay]
    var hostModel: String? = nil

    /// Stable projection of the same topology fields checked by `verify`.
    /// Capture timestamps and diagnostic names/provenance are intentionally omitted.
    /// `ignoringRenumbering` also omits display and mode IDs, which a same-boot
    /// relink can renumber without changing any display (see `renumbered(to:)`).
    func stableTopologyIdentity(ignoringRenumbering: Bool = false) -> String? {
        let identity = StableRecoveryTopologyIdentity(
            bootSession: bootSession,
            osBuild: osBuild,
            userID: userID,
            displays: displays.map { display in
                StableRecoveryDisplayIdentity(
                    uuid: display.uuid, id: ignoringRenumbering ? 0 : display.id, vendor: display.vendor,
                    model: display.model,
                    serial: display.serial, builtin: display.builtin, main: display.main, active: display.active,
                    x: display.x, y: display.y, rotation: display.rotation, mirrorUUID: display.mirrorUUID,
                    mode: ignoringRenumbering ? display.mode.renumberingInvariant : display.mode,
                    colorSpace: display.colorSpace,
                    colorProfileIdentity: display.colorProfileDateIndependentDigest.map { "normalized:\($0)" }
                        ?? display.colorProfileDigest.map { "raw:\($0)" },
                    connector: display.connector
                )
            }.sorted { $0.uuid < $1.uuid }
        )
        return stableRecoveryDigest(identity)
    }

    static func capture(includePrivateMetadata: Bool = true) throws -> Self {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool == true,
              (session[kCGSessionUserIDKey as String] as? NSNumber)?.uint32Value == getuid() else {
            throw RecoveryError.unsafe("run from the logged-in console user's GUI session")
        }
        var count: UInt32 = 0
        try checked(CGGetOnlineDisplayList(0, nil, &count), "count displays")
        guard count > 0, count <= 128 else { throw RecoveryError.unsafe("no usable display inventory") }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        try checked(CGGetOnlineDisplayList(count, &ids, &count), "list displays")
        ids = Array(ids.prefix(Int(count)))
        var identities: [UInt32: String] = [:]
        for id in ids {
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else {
                throw RecoveryError.unsafe("display \(id) has no UUID")
            }
            identities[id] = (CFUUIDCreateString(nil, uuid) as String).lowercased()
        }
        guard Set(identities.values).count == ids.count else {
            throw RecoveryError.unsafe("display UUIDs are ambiguous")
        }
        let metadata = includePrivateMetadata ? try? CoreDisplayMetadata() : nil
        let transports = (try? RecoveryProductionProviders.transports()) ?? []
        let displays = try ids.map { id -> RecoveryDisplay in
            guard let mode = CGDisplayCopyDisplayMode(id) else {
                throw RecoveryError.unsafe("display \(id) has no readable mode")
            }
            let bounds = CGDisplayBounds(id)
            guard let x = Int32(exactly: bounds.origin.x), let y = Int32(exactly: bounds.origin.y) else {
                throw RecoveryError.unsafe("display \(id) has an unrepresentable origin")
            }
            let mirrored = CGDisplayMirrorsDisplay(id)
            guard mirrored == kCGNullDirectDisplay || identities[mirrored] != nil else {
                throw RecoveryError.unsafe("display \(id) has an unknown mirror source")
            }
            let info = metadata?.info(id)?.takeRetainedValue() as? [String: Any]
            let transportMatches = transports.filter {
                $0.vendor == CGDisplayVendorNumber(id) && $0.product == CGDisplayModelNumber(id) &&
                $0.serial == CGDisplaySerialNumber(id)
            }
            let transport = transportMatches.count == 1 ? transportMatches.first : nil
            let framebufferLocation = info?["IODisplayLocation"] as? String
            // Preserve the journaled connector's original CoreDisplay meaning;
            // IOKit transport location is separate supplementary evidence.
            let connector = framebufferLocation
            let transportName = CGDisplayIsBuiltin(id) != 0 ? "InternalDisplay" : transport?.kind
            let colorSpace = CGDisplayCopyColorSpace(id)
            let profile = colorSpace.copyICCData() as Data?
            let displayName = NSScreen.screens.first {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
            }?.localizedName
            return RecoveryDisplay(
                uuid: identities[id]!, id: id, name: displayName, vendor: CGDisplayVendorNumber(id),
                model: CGDisplayModelNumber(id), serial: CGDisplaySerialNumber(id),
                builtin: CGDisplayIsBuiltin(id) != 0, main: CGDisplayIsMain(id) != 0,
                active: CGDisplayIsActive(id) != 0, x: x, y: y,
                rotation: CGDisplayRotation(id), mirrorUUID: identities[mirrored],
                mode: RecoveryMode(mode), colorSpace: colorSpace.name as String?,
                colorProfileDigest: profile.map(RecoveryColorProfile.digest),
                colorProfileDateIndependentDigest: profile.flatMap(RecoveryColorProfile.dateIndependentDigest),
                connector: connector,
                identityEvidence: RecoveryIdentityEvidence(
                    source: includePrivateMetadata && framebufferLocation != nil ? .cgAndCoreDisplay : .cgAndIOKit,
                    capturedAt: Date(), transport: transportName, transportLocation: transport?.location,
                    hpd: transport?.hpd, framebufferLocation: framebufferLocation)
            )
        }
        return Self(bootSession: try systemString("kern.bootsessionuuid"),
                    osBuild: try systemString("kern.osversion"), userID: getuid(),
                    displays: displays.sorted { $0.uuid < $1.uuid }, hostModel: try? systemString("hw.model"))
    }

    /// No ordinal or stale numeric-ID fallback. The current topology must have
    /// exactly the captured identities before any configuration write.
    func validateRestoration(to current: Self) throws {
        guard bootSession == current.bootSession, osBuild == current.osBuild, userID == current.userID else {
            throw RecoveryError.unsafe("OS, boot session, or user changed; manual recovery required")
        }
        guard !displays.isEmpty, Set(displays.map(\.uuid)).count == displays.count,
              Set(current.displays.map(\.uuid)).count == current.displays.count,
              Set(displays.map(\.uuid)) == Set(current.displays.map(\.uuid)) else {
            throw RecoveryError.unsafe("display set changed; reconnect missing displays first; private re-enable requires qualified retained identity")
        }
        for original in displays {
            let now = current.displays.first { $0.uuid == original.uuid }!
            guard original.id == now.id, original.vendor == now.vendor,
                  original.model == now.model, original.serial == now.serial,
                  original.builtin == now.builtin, original.connector == now.connector else {
                throw RecoveryError.unsafe("identity or connector changed for \(original.uuid); refusing to guess")
            }
            guard original.rotation == now.rotation else {
                throw RecoveryError.unsafe("rotation changed for \(original.uuid); restore it manually first")
            }
            guard original.colorSpace == now.colorSpace else {
                throw RecoveryError.unsafe("color space changed for \(original.uuid); restore it manually first")
            }
            guard original.hasSameColorProfile(as: now) else {
                throw RecoveryError.unsafe("ICC profile changed for \(original.uuid); no proven creation-time-only match; manual recovery required")
            }
        }
    }

    /// macOS can renumber displays within a boot when a monitor relinks. Only
    /// macOS's own UUID-to-ID mapping translates them, and only when the same
    /// session, OS, user and a one-to-one display set keep their hardware and
    /// connection identity. Modes are adopted separately (see remoded); layout
    /// and profiles never are.
    func renumbered(to current: Self) throws -> Self {
        guard bootSession == current.bootSession, osBuild == current.osBuild, userID == current.userID else {
            throw RecoveryError.unsafe("OS, boot session, or user changed; manual recovery required")
        }
        guard !displays.isEmpty, Set(displays.map(\.uuid)).count == displays.count,
              Set(current.displays.map(\.uuid)).count == current.displays.count,
              Set(current.displays.map(\.id)).count == current.displays.count,
              Set(displays.map(\.uuid)) == Set(current.displays.map(\.uuid)) else {
            throw RecoveryError.unsafe("display set changed; reconnect missing displays first; private re-enable requires qualified retained identity")
        }
        let renumbered = try displays.map { saved in
            let now = current.displays.first { $0.uuid == saved.uuid }!
            guard saved.id == now.id || (
                saved.vendor == now.vendor && saved.model == now.model && saved.serial == now.serial &&
                    saved.builtin == now.builtin && saved.connector == now.connector &&
                    saved.identityEvidence?.transport == now.identityEvidence?.transport &&
                    saved.identityEvidence?.transportLocation == now.identityEvidence?.transportLocation
            ) else {
                throw RecoveryError.unsafe("identity or connector changed for \(saved.name ?? saved.uuid); refusing to guess")
            }
            var display = saved
            display.id = now.id
            return display
        }
        return Self(bootSession: bootSession, osBuild: osBuild, userID: userID,
                    displays: renumbered, hostModel: hostModel)
    }

    /// Saved modes translated to each display's current mode table, looked up
    /// by its current ID. A missing mode is replaced only by the one available
    /// renumbering of it; anything else stays for the exact mode check to refuse.
    func remoded(available: (UInt32) -> [RecoveryMode]) -> Self {
        Self(bootSession: bootSession, osBuild: osBuild, userID: userID, displays: displays.map { saved in
            var display = saved
            display.mode = saved.mode.offered(in: available(saved.id)) ?? saved.mode
            return display
        }, hostModel: hostModel)
    }

    /// This topology with each display's rotation taken from `baseline`.
    func rotated(as baseline: Self) -> Self {
        Self(bootSession: bootSession, osBuild: osBuild, userID: userID, displays: displays.map { display in
            var rotated = display
            rotated.rotation = baseline.displays.first { $0.uuid == display.uuid }?.rotation ?? display.rotation
            return rotated
        }, hostModel: hostModel)
    }

    func excluding(_ uuids: Set<String>) -> Self {
        Self(bootSession: bootSession, osBuild: osBuild, userID: userID,
             displays: displays.filter { !uuids.contains($0.uuid) }, hostModel: hostModel)
    }

    func verify(_ current: Self) throws {
        try validateRestoration(to: current)
        // Identity, rotation, color space and profile content are checked above.
        // Raw ICC hashes may differ only when both snapshots prove a date-only
        // regeneration. They remain stored, unchanged, as diagnostic evidence.
        for original in displays {
            let now = current.displays.first { $0.uuid == original.uuid }!
            guard original.main == now.main, original.active == now.active,
                  original.x == now.x, original.y == now.y,
                  original.mirrorUUID == now.mirrorUUID, original.mode == now.mode else {
                throw RecoveryError.unsafe("display configuration differs from snapshot")
            }
        }
    }
}

func systemString(_ name: String) throws -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1, size < 4096 else {
        throw RecoveryError.unsafe("cannot read \(name)")
    }
    var bytes = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else {
        throw RecoveryError.unsafe("cannot read \(name)")
    }
    return String(cString: bytes)
}

private func checked(_ error: CGError, _ operation: String) throws {
    guard error == .success else { throw RecoveryError.unsafe("\(operation) failed (CGError \(error.rawValue))") }
}

/// Only public, session-scoped topology restoration. No power, private enable,
/// rotation, gamma, HDR, color-profile, or firmware writes.
enum RecoveryConfiguration {
    static func restore(_ snapshot: RecoverySnapshot, revalidate: () throws -> Void = {},
                        capture: () throws -> RecoverySnapshot = { try .capture() }) throws {
        try revalidate()
        let before = try capture()
        try snapshot.validateRestoration(to: before)
        // Resolve every mode before starting the transaction. No approximate
        // resolution/refresh-rate fallback, even if macOS offers one.
        let modes = try resolveModes(snapshot)
        var config: CGDisplayConfigRef?
        try revalidate()
        try checked(CGBeginDisplayConfiguration(&config), "begin configuration")
        guard let config else { throw RecoveryError.unsafe("missing configuration transaction") }
        var completed = false
        defer { if !completed { CGCancelDisplayConfiguration(config) } }
        let current = Dictionary(uniqueKeysWithValues: before.displays.map { ($0.uuid, $0) })
        for display in snapshot.displays where current[display.uuid]!.mirrorUUID != display.mirrorUUID {
            try checked(CGConfigureDisplayMirrorOfDisplay(config, display.id, kCGNullDirectDisplay), "clear mirror")
        }
        for (display, mode) in zip(snapshot.displays, modes) where current[display.uuid]!.mode != display.mode {
            try checked(CGConfigureDisplayWithDisplayMode(config, display.id, mode, nil), "restore mode")
        }
        try stageRestoreOrigins(snapshot, before: before) { display in
            try checked(CGConfigureDisplayOrigin(config, display.id, display.x, display.y), "restore origin")
        }
        for display in snapshot.displays where current[display.uuid]!.mirrorUUID != display.mirrorUUID {
            if let mirror = display.mirrorUUID {
                guard let source = snapshot.displays.first(where: { $0.uuid == mirror }) else {
                    throw RecoveryError.unsafe("invalid mirror identity")
                }
                try checked(CGConfigureDisplayMirrorOfDisplay(config, display.id, source.id), "restore mirror")
            }
        }
        // Never write permanent WindowServer preferences. Success still needs
        // post-commit verification; asynchronous changes may require a retry.
        try before.verify(capture())
        try revalidate()
        let result = CGCompleteDisplayConfiguration(config, .forSession)
        completed = true
        try checked(result, "commit configuration")
    }

    /// Unmirroring can move desktops that matched before the transaction.
    /// Anchor the complete layout on mirror changes, with the saved main last
    /// (CoreGraphics uses origin 0,0 to select it). Otherwise keep minimal writes.
    static func stageRestoreOrigins(_ snapshot: RecoverySnapshot, before: RecoverySnapshot,
                                    origin: (RecoveryDisplay) throws -> Void) rethrows {
        let current = Dictionary(uniqueKeysWithValues: before.displays.map { ($0.uuid, $0) })
        let mirrorsChanged = snapshot.displays.contains { current[$0.uuid]!.mirrorUUID != $0.mirrorUUID }
        for display in snapshot.displays.sorted(by: { !$0.main && $1.main }) {
            let now = current[display.uuid]!
            if mirrorsChanged || display.x != now.x || display.y != now.y || display.main != now.main {
                try origin(display)
            }
        }
    }

    /// Restore one target, requesting its saved origin. Remaining mirror
    /// followers are never staged, other desktops only to return the original
    /// main to (0,0). macOS may place the target elsewhere; callers verify
    /// with MirrorSessionTopology.verifyPartialShow.
    static func restoreTarget(_ baseline: RecoverySnapshot, targetUUID: String,
                              revalidate: () throws -> Void = {},
                              capture: () throws -> RecoverySnapshot = { try .capture(includePrivateMetadata: false) },
                              transaction: TargetRestoreTransaction = TargetRestoreTransaction()) throws {
        try transaction.apply(baseline, targetUUID: targetUUID, revalidate: revalidate, capture: capture)
    }

    /// Read-only recoverability preflight, also exercised by rehearsal before
    /// READY. This establishes mode availability, not successful restoration.
    static func resolveModes(_ snapshot: RecoverySnapshot) throws -> [CGDisplayMode] {
        try snapshot.displays.map { display in
            let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
            let available = CGDisplayCopyAllDisplayModes(display.id, options) as? [CGDisplayMode] ?? []
            guard let mode = available.first(where: { RecoveryMode($0) == display.mode }) else {
                throw RecoveryError.modeUnavailable(displayUUID: display.uuid, mode: display.mode.description, name: display.name)
            }
            return mode
        }
    }
}

/// The same closure-injected transaction boundary as MirrorTransaction. Mode
/// resolution finishes before begin; tests inject a prepared fake mode writer.
struct TargetRestoreTransaction {
    var begin: () throws -> CGDisplayConfigRef = {
        var config: CGDisplayConfigRef?
        try checked(CGBeginDisplayConfiguration(&config), "begin target restore")
        guard let config else { throw RecoveryError.unsafe("missing configuration transaction") }
        return config
    }
    var prepareMode: (RecoveryDisplay) throws -> (CGDisplayConfigRef) throws -> Void = { target in
        let options = [kCGDisplayShowDuplicateLowResolutionModes as String: true] as CFDictionary
        let available = CGDisplayCopyAllDisplayModes(target.id, options) as? [CGDisplayMode] ?? []
        guard let mode = available.first(where: { RecoveryMode($0) == target.mode }) else {
            throw RecoveryError.modeUnavailable(displayUUID: target.uuid, mode: target.mode.description, name: target.name)
        }
        return { try checked(CGConfigureDisplayWithDisplayMode($0, target.id, mode, nil), "restore target mode") }
    }
    var clearMirror: (CGDisplayConfigRef, UInt32) throws -> Void = {
        try checked(CGConfigureDisplayMirrorOfDisplay($0, $1, kCGNullDirectDisplay), "restore target mirror")
    }
    var origin: (CGDisplayConfigRef, UInt32, Int32, Int32) throws -> Void = {
        try checked(CGConfigureDisplayOrigin($0, $1, $2, $3), "restore target origin")
    }
    var complete: (CGDisplayConfigRef, CGConfigureOption) throws -> Void = {
        try checked(CGCompleteDisplayConfiguration($0, $1), "commit target restore")
    }
    var cancel: (CGDisplayConfigRef) -> Void = { _ = CGCancelDisplayConfiguration($0) }

    func apply(_ baseline: RecoverySnapshot, targetUUID: String,
               revalidate: () throws -> Void, capture: () throws -> RecoverySnapshot) throws {
        try revalidate()
        let before = try capture()
        try baseline.validateRestoration(to: before)
        guard let target = baseline.displays.first(where: { $0.uuid == targetUUID }),
              let currentTarget = before.displays.first(where: { $0.uuid == targetUUID }),
              !target.builtin, currentTarget.mirrorUUID != nil || currentTarget.active else {
            throw RecoveryError.unsafe("target is unavailable for public-mirror restoration")
        }
        let stageMode = try prepareMode(target)
        try before.verify(capture())
        try revalidate()
        let config = try begin()
        var consumed = false
        defer { if !consumed { cancel(config) } }
        if currentTarget.mirrorUUID != nil { try clearMirror(config, target.id) }
        if currentTarget.mode != target.mode { try stageMode(config) }
        // CoreGraphics makes the display at (0,0) main. A returning original
        // main can take it only if the visible displays macOS moved there
        // return to their saved origins; mirror followers move with them.
        if target.main, !currentTarget.main {
            for survivor in before.displays where survivor.uuid != targetUUID && survivor.active && survivor.mirrorUUID == nil {
                guard let saved = baseline.displays.first(where: { $0.uuid == survivor.uuid }) else { continue }
                try origin(config, saved.id, saved.x, saved.y)
            }
        }
        if currentTarget.x != target.x || currentTarget.y != target.y || currentTarget.main != target.main {
            try origin(config, target.id, target.x, target.y)
        }
        try before.verify(capture())
        try revalidate()
        consumed = true
        try complete(config, .forSession)
    }
}

/// Closure injection follows BlackoutDimming's test seam; tests never touch
/// real display configuration.
struct RecoveryEngine {
    // Public mirror journals deliberately omit CoreDisplay metadata; use the
    // same public-only identity observations for both capture and restoration.
    static var publicMirror: Self {
        Self(capture: { try .capture(includePrivateMetadata: false) }, apply: { snapshot in
            let publicCapture = { try RecoverySnapshot.capture(includePrivateMetadata: false) }
            let session = RecoveryPrivateSession(snapshot: snapshot, capture: publicCapture,
                apply: { baseline, validate in
                    try RecoveryConfiguration.restore(baseline, revalidate: validate, capture: publicCapture)
                })
            session.observeNotifications()
            try session.makeEngine(requiresPrivateIdentity: false).apply(snapshot)
        })
    }

    var capture: () throws -> RecoverySnapshot = { try .capture() }
    var apply: (RecoverySnapshot) throws -> Void = { try RecoveryConfiguration.restore($0) }
    // Only tests inject this until offline identity is independently qualified.
    var reenable: RecoveryReenable?
    var writeGate: () throws -> Void = {}

    // At most six observations over one second per convergence phase. Never
    // retry a writer. Inject the delay for deterministic offline tests.
    var convergencePause: () -> Void = { Thread.sleep(forTimeInterval: 0.2) }

    func converge(_ check: () throws -> Void) throws {
        for attempt in 0..<6 {
            do { try check(); return }
            catch {
                if attempt == 5 { throw error }
                convergencePause()
            }
        }
    }

    /// Manual, startup and shutdown entry point. Helpers already own both
    /// locks and call finish directly. Custom paths never bypass the user lock.
    @discardableResult
    func recover(store: RecoveryStore, verifyOnly: Bool = false, trigger: String,
                 ownedOnly: Bool = false, expectedID: UUID? = nil) throws -> RecoveryJournal {
        let operation = RecoveryStore.operationLock()
        try operation.lock()
        defer { operation.unlock() }
        try store.lock()
        defer { store.unlock() }
        var journal = try store.load()
        if let expectedID, journal.id != expectedID {
            throw RecoveryError.unsafe("journal changed before recovery lock; inspect status and retry")
        }
        if ownedOnly {
            guard journal.disabledByUsID != nil, journal.disableStaged == true else {
                throw RecoveryError.unsafe("no staged disabled-by-us target in this journal")
            }
        }
        try finish(&journal, store: store, verifyOnly: verifyOnly, trigger: trigger)
        return journal
    }

    func finish(_ journal: inout RecoveryJournal, store: RecoveryStore, verifyOnly: Bool, trigger: String) throws {
        // A command cannot upgrade rehearsal authority, or reactivate a
        // resolved private intent after a later unrelated disappearance.
        if journal.state.resolved { journal.privateRecoveryClosed = true }
        var verifyOnly = verifyOnly || journal.verifyOnly || journal.state.resolved || journal.privateRecoveryClosed == true
        do {
            let initial = try capture()
            if journal.disableStaged == true, let targetID = journal.disabledByUsID,
               initial.displays.contains(where: { $0.id == targetID }) {
                // Observing the retained ID online retires authority even if
                // identity/layout verification fails. This only removes write
                // permission; it never treats a reused ID as qualified identity.
                journal.privateRecoveryClosed = true
                try store.save(journal)
                verifyOnly = true
            }
            let missing = journal.snapshot.displays.contains { original in
                !initial.displays.contains { $0.uuid == original.uuid }
            }
            if missing, !verifyOnly, let reenable {
                try writeGate()
                guard journal.reenableAttempted != true, journal.privateRecoveryClosed != true else {
                    throw RecoveryError.unsafe("private re-enable was already attempted; retain evidence and recover manually")
                }
                let target = try reenable.target(snapshot: journal.snapshot, current: initial)
                guard journal.version == 2, journal.disabledByUsID == target.id,
                      journal.disableStaged == true, journal.disableCommitStarted == true else {
                    throw RecoveryError.unsafe("missing disable completion-attempt evidence for retained target; manual recovery required")
                }
                journal.state = .restoring; journal.trigger = trigger
                journal.reenableAttempted = true
                // Durable one-shot intent: a crash must never replay enable.
                try store.save(journal)
                try reenable.restoreMissing(snapshot: journal.snapshot, capture: capture)
                try converge { try journal.snapshot.validateRestoration(to: capture()) }
            }
            try journal.snapshot.validateRestoration(to: capture())
            journal.trigger = trigger
            if !verifyOnly {
                // Persist intent BEFORE the first possible display write.
                journal.state = .restoring
                try store.save(journal)
                let current = try capture()
                try journal.snapshot.validateRestoration(to: current)
                if (try? journal.snapshot.verify(current)) == nil {
                    try writeGate()
                    try apply(journal.snapshot)
                }
            }
            try converge { try journal.snapshot.verify(capture()) }
            if !journal.state.resolved { journal.state = verifyOnly ? .verified : .restored }
            journal.failure = nil
            journal.privateRecoveryClosed = true
            try store.save(journal)
        } catch {
            let message = journal.mirrorTargetID == nil
                ? String(describing: error)
                : "\(error). \(MirrorRecoveryGuidance.manualSteps)"
            journal.state = .needsAttention
            journal.trigger = trigger
            journal.failure = message
            // Never discard the original snapshot if either recovery or its
            // final journal write fails.
            try? store.save(journal)
            if journal.mirrorTargetID != nil {
                throw RecoveryError.unsafe(message)
            }
            throw error
        }
    }
}
