import Combine
import Foundation

@MainActor
public protocol PastedSpanObserving: AnyObject {
    var invalidated: (() -> Void)? { get set }
    func prepare(processID: Int32, utf16Length: Int) -> Bool
    func preparedTargetIsCurrent() -> Bool
    func confirmPaste(_ text: String) -> Bool
    func poll() -> PastedSpanSample
    func stop()
}

public enum PastedSpanSample: Equatable {
    case unchanged
    case text(String)
    case unavailable
}

public struct LearnedCorrection: Equatable, Identifiable {
    public let id: UUID
    public let original: String
    public let replacement: String

    public init?(original: String, replacement: String) {
        let original = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isTerm(original), Self.isTerm(replacement),
              DictionaryTerm.matchKey(original) != DictionaryTerm.matchKey(replacement) else { return nil }
        self.id = UUID()
        self.original = original
        self.replacement = replacement
    }

    private static func isTerm(_ text: String) -> Bool {
        guard !text.isEmpty, !DictionaryTerm.exceedsLengthLimit(text),
              let first = text.unicodeScalars.first,
              CharacterSet.alphanumerics.contains(first) else { return false }
        let allowed = CharacterSet.alphanumerics.union(.nonBaseCharacters)
            .union(CharacterSet(charactersIn: "'’_-"))
        return text.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func detect(original: String, edited: String) -> LearnedCorrection? {
        let before = words.matches(in: original, range: NSRange(original.startIndex..., in: original))
        let after = words.matches(in: edited, range: NSRange(edited.startIndex..., in: edited))
        guard before.count == after.count else { return nil }
        let old = original as NSString
        let new = edited as NSString
        let changed = before.indices.filter { old.substring(with: before[$0].range) != new.substring(with: after[$0].range) }
        guard changed.count == 1, let index = changed.first else { return nil }
        let oldRange = before[index].range
        let newRange = after[index].range
        guard old.substring(to: oldRange.location) == new.substring(to: newRange.location),
              old.substring(from: NSMaxRange(oldRange)) == new.substring(from: NSMaxRange(newRange)),
              let correction = LearnedCorrection(original: old.substring(with: oldRange), replacement: new.substring(with: newRange)),
              before.filter({ DictionaryTerm.matchKey(old.substring(with: $0.range)) == DictionaryTerm.matchKey(correction.original) }).count == 1
        else { return nil }
        return correction
    }

    private static let words = try! NSRegularExpression(pattern: "[\\p{L}\\p{N}][\\p{L}\\p{M}\\p{N}'’_-]*")
}

/// Keeps unapproved observations in memory. Only confirm writes a dictionary entry.
@MainActor
public final class CorrectionLearning: ObservableObject {
    public static let enabledKey = "correctionLearningEnabled"
    public static let approvedAppsKey = "correctionLearningApprovedApps"
    public static let observationSeconds: TimeInterval = 10
    public static let maximumSpanUTF16Length = 4096

    private struct Observation {
        let text: String
        let bundleID: String
        let deadline: TimeInterval
        let displayDeadline: Date
        var candidate: LearnedCorrection?
        var candidateSince: TimeInterval?
    }

    private enum State {
        case idle
        case prepared(text: String, bundleID: String)
        case verifying(Observation)
        case observing(Observation)
        case review(LearnedCorrection)
        case saving(LearnedCorrection)
    }

    @Published private var state = State.idle
    @Published public var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if !isEnabled { dismiss() }
        }
    }
    @Published public private(set) var approvedApps: [String]
    @Published public private(set) var message: String?

    public var suggestion: LearnedCorrection? {
        switch state {
        case .review(let correction), .saving(let correction): return correction
        default: return nil
        }
    }

    public var observationDeadline: Date? {
        switch state {
        case .verifying(let observation), .observing(let observation): return observation.displayDeadline
        default: return nil
        }
    }

    public var isSaving: Bool {
        if case .saving = state { return true }
        return false
    }

    private let dictionary: UserDictionary
    private let observer: any PastedSpanObserving
    private let defaults: UserDefaults
    private let uptime: () -> TimeInterval
    private let automaticallyPoll: Bool
    private var polling: Task<Void, Never>?
    private var exclusions: AnyCancellable?
    private var excludedApps: Set<String> = []

    public init(dictionary: UserDictionary, observer: any PastedSpanObserving,
                defaults: UserDefaults = .standard, cloudCorrection: CloudCorrectionService? = nil,
                uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
                automaticallyPoll: Bool = true) {
        self.dictionary = dictionary
        self.observer = observer
        self.defaults = defaults
        self.uptime = uptime
        self.automaticallyPoll = automaticallyPoll
        isEnabled = defaults.bool(forKey: Self.enabledKey)
        approvedApps = Self.normalized(defaults.stringArray(forKey: Self.approvedAppsKey) ?? [])
        observer.invalidated = { [weak self] in self?.stopObservation() }
        exclusions = cloudCorrection?.$excludedBundleIDs.sink { [weak self] apps in
            self?.excludedApps = Set(Self.normalized(apps))
            self?.stopObservation()
        }
    }

    public func approveApp(_ bundleID: String) {
        approvedApps = Self.normalized(approvedApps + [bundleID])
        defaults.set(approvedApps, forKey: Self.approvedAppsKey)
    }

    public func removeApp(_ bundleID: String) {
        approvedApps.removeAll { $0 == bundleID.lowercased() }
        defaults.set(approvedApps, forKey: Self.approvedAppsKey)
        dismiss()
    }

    public func prepareForPaste(_ text: String, processID: Int32, bundleID: String?) {
        guard !isSaving else { return }
        dismiss()
        guard let bundleID = bundleID?.lowercased(), allowed(bundleID),
              !text.isEmpty, text.utf16.count <= Self.maximumSpanUTF16Length else { return }
        guard observer.prepare(processID: processID, utf16Length: text.utf16.count) else {
            message = "Automatic observation is unavailable here. Use Correct a dictionary term… for manual review."
            return
        }
        state = .prepared(text: text, bundleID: bundleID)
    }

    public var preparedTargetIsCurrent: Bool {
        guard case .prepared = state else { return true }
        return observer.preparedTargetIsCurrent()
    }

    public func pasteCompleted(_ delivered: Bool) {
        guard case .prepared(let text, let bundleID) = state else { return }
        guard delivered, allowed(bundleID) else {
            stopObservation()
            return
        }
        state = .verifying(Observation(text: text, bundleID: bundleID,
            deadline: uptime() + Self.observationSeconds,
            displayDeadline: Date().addingTimeInterval(Self.observationSeconds)))
        guard automaticallyPoll else { return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                self.checkObservation()
                guard self.observationDeadline != nil else { return }
            }
        }
    }

    public func checkObservation() {
        if case .verifying(let observation) = state {
            guard allowed(observation.bundleID), uptime() < observation.deadline,
                  observer.confirmPaste(observation.text), uptime() < observation.deadline else {
                stopObservation()
                message = "The pasted range could not be verified. Use Correct a dictionary term… for manual review."
                return
            }
            state = .observing(observation)
            return
        }
        guard case .observing(var observation) = state else { return }
        let now = uptime()
        guard allowed(observation.bundleID), now < observation.deadline else {
            stopObservation()
            return
        }
        let sample = observer.poll()
        guard uptime() < observation.deadline else { stopObservation(); return }
        switch sample {
        case .unavailable:
            stopObservation()
            return
        case .text(let edited):
            let candidate = LearnedCorrection.detect(original: observation.text, edited: edited)
            if candidate?.original != observation.candidate?.original || candidate?.replacement != observation.candidate?.replacement {
                observation.candidate = candidate
                observation.candidateSince = candidate == nil ? nil : now
            }
        case .unchanged:
            guard observation.candidate != nil else { return }
        }
        if let candidate = observation.candidate, let since = observation.candidateSince, now - since >= 0.8 {
            stopObservation()
            state = .review(candidate)
        } else {
            state = .observing(observation)
        }
    }

    public func proposeManual(original: String, replacement: String) {
        guard !isSaving else { return }
        dismiss()
        guard let correction = LearnedCorrection(original: original, replacement: replacement) else {
            message = "Enter two different terms, each up to 100 characters."
            return
        }
        state = .review(correction)
    }

    public func confirm(id: UUID) async {
        guard case .review(let correction) = state, correction.id == id else { return }
        state = .saving(correction)
        message = nil
        do {
            _ = try await dictionary.addTerm(text: correction.replacement, aliases: [correction.original])
            state = .idle
            message = "Saved to your dictionary."
        } catch {
            state = .review(correction)
            message = dictionary.errorMessage(for: error)
        }
    }

    public func dismiss() {
        guard !isSaving else { return }
        stopObservation()
        state = .idle
        message = nil
    }

    public func stopObservation() {
        polling?.cancel()
        polling = nil
        observer.stop()
        switch state {
        case .prepared, .verifying, .observing: state = .idle
        default: break
        }
    }

    private func allowed(_ bundleID: String) -> Bool {
        isEnabled && approvedApps.contains(bundleID) && !excludedApps.contains(bundleID)
    }

    private static func normalized(_ apps: [String]) -> [String] {
        Array(Set(apps.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })).sorted()
    }
}
