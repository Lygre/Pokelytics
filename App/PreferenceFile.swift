import Foundation
import PokelyticsCore

/// The objective semantics and scales, temperature and hypothesis grid form
/// one versioned contract. Only complete Gen 9 OU comparisons enter this file.
struct PreferenceProfile: Hashable, Codable {
    let axes: [PlanAxis]
    let format: String
    let algorithm: Int
    let evidence: String

    init(axes: [PlanAxis]) {
        self.axes = axes
        format = "gen9ou"
        evidence = "complete"
        algorithm = 1
    }
}

/// Order is the event's position within its profile's array. Candidate keys,
/// target identities, actual rosters and prompts never reach the encoder.
struct PreferenceEvent: Codable, Equatable {
    let id: UUID
    let delta: [Double]
    let pinCount: Int

    func validate(for profile: PreferenceProfile) throws {
        guard profile.axes.count == delta.count,
              profile.axes.contains(.threats) ? (1...6).contains(pinCount) : pinCount == 0,
              delta.contains(where: { $0 != 0 }) else { throw PreferenceError.invalidObservation }
        for (axis, value) in zip(profile.axes, delta) {
            let raw = value * axis.scale(pinCount: pinCount)
            // Only the normalized deltas of actual integer metrics are valid.
            let maximum: Double = switch axis {
            case .defense: 18 * 18
            case .coverage: 108
            case .roles: 10
            case .speed: 10_000
            case .threats: Double(2 * pinCount)
            }
            guard raw.isFinite, abs(raw) <= maximum, abs(raw.rounded() - raw) < 1e-9 else {
                throw PreferenceError.invalidObservation
            }
        }
    }
}

struct PreferenceArchive: Codable, Equatable {
    var schema = 1
    var remember = false
    var profiles = [PreferenceProfile: [PreferenceEvent]]()

    func validate() throws {
        guard schema == 1 else { throw PreferenceError.unsupportedProfile }
        var ids = Set<UUID>()
        for (key, events) in profiles {
            guard key == PreferenceProfile(axes: key.axes), events.count <= 64 else {
                throw PreferenceError.unsupportedProfile
            }
            _ = try PreferencePosterior(axes: key.axes, pinCount: key.axes.contains(.threats) ? 1 : 0)
            for event in events {
                guard ids.insert(event.id).inserted else { throw PreferenceError.invalidObservation }
                try event.validate(for: key)
            }
        }
    }
}

/// A tiny, opt-in file, separate from team persistence. Mutations are serialized
/// on the main actor, without a suspension between checking the old state and
/// replacing it. A stale window cannot reinstate a profile after another reset.
@MainActor
struct PreferenceFile {
    let directory: URL
    private var file: URL { directory.appending(path: "choices.json") }

    func read() throws -> PreferenceArchive {
        do {
            let data = try Data(contentsOf: file)
            guard data.count <= 1_048_576 else { throw PreferenceError.invalidObservation }
            let contents = try JSONDecoder().decode(PreferenceArchive.self, from: data)
            try contents.validate()
            return contents
        } catch CocoaError.fileReadNoSuchFile {
            return PreferenceArchive()
        }
    }

    func replace(_ prior: PreferenceArchive, with proposed: PreferenceArchive) throws {
        guard try read() == prior else { throw PreferenceError.invalidObservation }
        try proposed.validate()
        var folder = directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try folder.setResourceValues(attributes)
        try JSONEncoder().encode(proposed).write(to: file, options: [.atomic])
    }

    func purge() throws {
        do { try FileManager.default.removeItem(at: file) }
        catch CocoaError.fileNoSuchFile { return }
    }
}
