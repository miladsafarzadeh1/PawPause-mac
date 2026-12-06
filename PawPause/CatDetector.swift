import Foundation

/// One of the patterns the detector scores. Each has a weight; when the weights of the
/// signals firing at the same moment add up to the threshold, the keyboard is paused.
enum CatSignal: String, CaseIterable, Identifiable, Hashable {
    case pawPress      // 3+ keys went down within 40 ms and are still held
    case widePaw       // 4+ keys went down together: no human chord looks like this
    case steps         // two or more separate paw landings in the window
    case heavy         // 5+ keys held for a while: a cat sitting or lying on the keyboard
    case parked        // 3+ keys held for longer than a human holds letters
    case burst         // 8+ fresh key presses per second
    case roll          // 5+ different neighbouring keys in a row (a paw rolling across)
    case hammer        // the same character key pressed 5+ times in a row
    case noStructure   // 10+ presses without a single space, return, delete, tab or arrow

    var id: String { rawValue }

    var weight: Double {
        switch self {
        case .pawPress: return 0.7
        case .widePaw: return 0.4
        case .steps: return 0.4
        case .heavy: return 0.7
        case .parked: return 0.4
        case .burst: return 0.3
        case .roll: return 0.4
        case .hammer: return 0.3
        case .noStructure: return 0.3
        }
    }

    var title: String {
        switch self {
        case .pawPress: return "Paw press"
        case .widePaw: return "Wide paw"
        case .steps: return "Paw steps"
        case .heavy: return "Sitting on keys"
        case .parked: return "Parked paw"
        case .burst: return "Key burst"
        case .roll: return "Paw roll"
        case .hammer: return "Same key hammered"
        case .noStructure: return "No word structure"
        }
    }

    var detail: String {
        switch self {
        case .pawPress: return "3+ keys pressed within 40 ms"
        case .widePaw: return "4+ keys pressed within 40 ms"
        case .steps: return "2+ paw landings in 1.5 s"
        case .heavy: return "5+ keys held at once"
        case .parked: return "3+ keys held over 0.3 s"
        case .burst: return "8+ presses per second"
        case .roll: return "5 different neighbouring keys in a row"
        case .hammer: return "One key pressed 5+ times in a row"
        case .noStructure: return "10+ keys, no space or editing key"
        }
    }
}

/// What the detector is doing right now, for the live meter in Settings.
struct DetectorSnapshot: Equatable {
    var score: Double = 0
    var threshold: Double = 1
    var firing: Set<CatSignal> = []
    var blocking = false
    var heldKeys = 0

    static let idle = DetectorSnapshot()
}

/// Paw Pause detection engine. It only knows about key codes and time; it has no idea
/// about AppKit or event taps, so it can be unit tested anywhere.
///
/// Not thread-safe: the owner serialises access (EventTapManager holds a lock).
final class CatDetector {

    enum Tuning {
        static let windowSeconds: TimeInterval = 1.5    // how far back presses are scored
        static let releaseSilence: TimeInterval = 1.0   // quiet time before auto-release
        static let pawSpan: TimeInterval = 0.04         // presses this close together = one paw
        static let parkedAfter: TimeInterval = 0.3      // held longer than this = parked
        static let heavyAfter: TimeInterval = 0.15      // 5+ keys held at least this long = sitting
        static let burstRate: Double = 8                // fresh presses per second
        static let rollLength = 5                       // different neighbouring keys in a row
        static let hammerCount = 5                      // same key, consecutive presses
        static let noStructureCount = 10
        static let staleHeldAfter: TimeInterval = 2.0   // no key events this long = forget held keys
        static let epsilon = 1e-9
    }

    /// Score at which the keyboard is paused. Lower = more sensitive.
    var threshold: Double = 1.0
    /// When true the clamp only lifts by an explicit unlock (Esc or the menu).
    var stayLocked = false
    /// Asks the system whether a key is physically down right now, so keys whose key-up
    /// was never seen (e.g. while macOS had the event tap disabled) can be dropped.
    /// macOS only answers truthfully for apps with Input Monitoring, so this is nil
    /// without it: the detector then trusts key events, and forgets held keys after
    /// `staleHeldAfter` seconds without any key event.
    var isKeyDown: ((Int64) -> Bool)?

    private(set) var blocking = false
    private(set) var score: Double = 0
    private(set) var firing: Set<CatSignal> = []

    private struct Stroke { let code: Int64; let time: TimeInterval }
    /// Fresh presses (auto-repeat excluded) inside the scoring window.
    private var window: [Stroke] = []
    /// Keys currently held, with the time each went down.
    private var held: [Int64: TimeInterval] = [:]
    private var lastActivity: TimeInterval = -.infinity   // last key-down (incl. auto-repeat)
    private var lastKeyEvent: TimeInterval = -.infinity   // last key-down or key-up

    /// CGKeyCode of Escape: the human override while paused.
    static let escapeKey: Int64 = 53

    /// Keys that show a human at work: spacing, editing and navigation.
    static let structural: Set<Int64> = [
        49,             // space
        36, 76,         // return, keypad enter
        51, 117,        // delete, forward delete
        48,             // tab
        53,             // escape
        123, 124, 125, 126, // arrows
        115, 119, 116, 121, // home, end, page up, page down
    ]

    var heldCount: Int { held.count }

    func heldKeys(excluding code: Int64) -> [Int64] {
        held.keys.filter { $0 != code }
    }

    // MARK: Feeding events

    /// Feed a key-down. Returns true if the event should be swallowed.
    @discardableResult
    func feedDown(_ code: Int64, repeating: Bool, at t: TimeInterval) -> Bool {
        resyncHeldKeys(keeping: code, at: t)
        lastActivity = t
        lastKeyEvent = t
        if repeating {
            // Auto-repeat is the system repeating a held key. It says nothing about
            // typing speed, so it never counts as a press, but the key is clearly held.
            if held[code] == nil { held[code] = t }
        } else {
            held[code] = t
            window.append(Stroke(code: code, time: t))
        }
        prune(t)
        recompute(at: t)
        if score + Tuning.epsilon >= threshold { blocking = true }
        return blocking
    }

    func feedUp(_ code: Int64, at t: TimeInterval? = nil) {
        held.removeValue(forKey: code)
        if let t { lastKeyEvent = t }
    }

    /// Call on key-up and on a timer. Returns true on the call that releases the clamp.
    @discardableResult
    func tickAutoRelease(at t: TimeInterval) -> Bool {
        guard blocking, !stayLocked else { return false }
        resyncHeldKeys(at: t)
        guard held.isEmpty, t - lastActivity >= Tuning.releaseSilence else { return false }
        reset(at: t)
        return true
    }

    func unlock(at t: TimeInterval) { reset(at: t) }

    /// Clears the score. Keys that are still physically down stay tracked (restarted at
    /// `t`), so a cat that is still sitting there is caught again straight away.
    func reset(at t: TimeInterval) {
        window.removeAll()
        blocking = false
        score = 0
        firing = []
        resyncHeldKeys(at: t)
        held = held.mapValues { _ in t }
    }

    /// Drop held keys that are not really down any more: by asking the system when it
    /// can, otherwise by forgetting everything after a long silence.
    func resyncHeldKeys(keeping keep: Int64? = nil, at t: TimeInterval) {
        if let isKeyDown {
            for code in Array(held.keys) where code != keep && !isKeyDown(code) {
                held.removeValue(forKey: code)
            }
        } else if t - lastKeyEvent > Tuning.staleHeldAfter {
            held = held.filter { $0.key == keep }
        }
    }

    /// Forget all held keys (key-ups may have been lost and they can't be checked).
    func forgetHeldKeys() { held.removeAll() }

    func snapshot() -> DetectorSnapshot {
        DetectorSnapshot(score: score, threshold: threshold, firing: firing,
                         blocking: blocking, heldKeys: held.count)
    }

    // MARK: Scoring

    private func prune(_ t: TimeInterval) {
        window.removeAll { t - $0.time > Tuning.windowSeconds }
    }

    private func recompute(at t: TimeInterval) {
        var fired = Set<CatSignal>()

        // Held-key signals.
        let heldTimes = held.values.sorted()
        let together = Self.maxWithin(heldTimes, span: Tuning.pawSpan)
        if together >= 3 { fired.insert(.pawPress) }
        if together >= 4 { fired.insert(.widePaw) }
        // Fast typists briefly overlap several keys; a cat keeps them down.
        if held.count >= 5, let first = heldTimes.first, t - first >= Tuning.heavyAfter {
            fired.insert(.heavy)
        }
        if heldTimes.filter({ t - $0 >= Tuning.parkedAfter }).count >= 3 { fired.insert(.parked) }

        // Window signals (fresh presses only).
        if Self.pawLandings(in: window.map(\.time), span: Tuning.pawSpan) >= 2 { fired.insert(.steps) }

        if Double(window.count) / Tuning.windowSeconds >= Tuning.burstRate { fired.insert(.burst) }

        if Self.longestRoll(window.map(\.code)) >= Tuning.rollLength { fired.insert(.roll) }

        if Self.longestSameKeyRun(window.map(\.code)) >= Tuning.hammerCount { fired.insert(.hammer) }

        let usedStructure = window.contains { Self.structural.contains($0.code) }
        let distinct = Set(window.map(\.code)).count
        if window.count >= Tuning.noStructureCount && distinct >= 3 && !usedStructure {
            fired.insert(.noStructure)
        }

        firing = fired
        score = fired.reduce(0) { $0 + $1.weight }
    }

    /// Longest run of neighbouring keys with no key repeated. Words such as "preserve"
    /// bounce between the same few neighbours (r-e-s-e-r); a paw rolls across new keys.
    static func longestRoll(_ codes: [Int64]) -> Int {
        guard !codes.isEmpty else { return 0 }
        var start = 0, longest = 1
        for i in codes.indices.dropFirst() {
            if areAdjacent(codes[i - 1], codes[i]) {
                if let prev = codes[start..<i].lastIndex(of: codes[i]) { start = prev + 1 }
            } else {
                start = i
            }
            longest = max(longest, i - start + 1)
        }
        return longest
    }

    /// Longest streak of the same non-structural key pressed back to back.
    static func longestSameKeyRun(_ codes: [Int64]) -> Int {
        var best = 0, run = 0
        var prev: Int64?
        for code in codes {
            if structural.contains(code) { run = 0; prev = nil; continue }
            run = (code == prev) ? run + 1 : 1
            prev = code
            best = max(best, run)
        }
        return best
    }

    /// Largest number of sorted timestamps that fit inside `span`.
    static func maxWithin(_ times: [TimeInterval], span: TimeInterval) -> Int {
        guard !times.isEmpty else { return 0 }
        var best = 1, lo = 0
        for hi in times.indices {
            while times[hi] - times[lo] > span { lo += 1 }
            best = max(best, hi - lo + 1)
        }
        return best
    }

    /// Number of separate groups of 3+ presses landing within `span` of each other.
    static func pawLandings(in times: [TimeInterval], span: TimeInterval) -> Int {
        var landings = 0, i = 0
        while i < times.count {
            var j = i
            while j + 1 < times.count && times[j + 1] - times[i] <= span { j += 1 }
            if j - i + 1 >= 3 { landings += 1; i = j + 1 } else { i += 1 }
        }
        return landings
    }

    // MARK: Physical key adjacency (ANSI positions, by CGKeyCode)

    static func areAdjacent(_ a: Int64, _ b: Int64) -> Bool {
        guard a != b else { return false }
        return adjacency[a]?.contains(b) ?? false
    }

    /// Key codes are physical positions, so this works for any layout (AZERTY, Dvorak…).
    private static let adjacency: [Int64: Set<Int64>] = {
        // Each row with the x position of its first key, in key widths (row stagger).
        let rows: [(offset: Double, keys: [Int64])] = [
            (0.0,  [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]), // ` 1 2 3 4 5 6 7 8 9 0 - =
            (1.5,  [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42]), // q w e r t y u i o p [ ] \
            (1.75, [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39]),               // a s d f g h j k l ; '
            (2.25, [6, 7, 8, 9, 11, 45, 46, 43, 47, 44]),                 // z x c v b n m , . /
        ]
        var map: [Int64: Set<Int64>] = [:]
        for (r, row) in rows.enumerated() {
            for (c, key) in row.keys.enumerated() {
                let x = row.offset + Double(c)
                var near = Set<Int64>()
                if c > 0 { near.insert(row.keys[c - 1]) }
                if c < row.keys.count - 1 { near.insert(row.keys[c + 1]) }
                for nr in [r - 1, r + 1] where nr >= 0 && nr < rows.count {
                    for (oc, other) in rows[nr].keys.enumerated()
                    where abs(rows[nr].offset + Double(oc) - x) < 1.0 {
                        near.insert(other)
                    }
                }
                map[key, default: []].formUnion(near)
            }
        }
        return map
    }()
}
