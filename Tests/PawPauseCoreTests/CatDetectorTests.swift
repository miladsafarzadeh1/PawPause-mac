import XCTest
@testable import PawPauseCore

/// Drives a CatDetector with scripted key events and tracks what's physically down.
private final class Keyboard {
    let detector = CatDetector()
    var physicallyDown = Set<Int64>()
    private(set) var blockedAt: TimeInterval?

    private var lastTime: TimeInterval = 0

    /// `canAskSystem: false` models a Mac without Input Monitoring, where the app can't
    /// ask which keys are physically down.
    init(threshold: Double = 1.0, canAskSystem: Bool = true) {
        detector.threshold = threshold
        if canAskSystem {
            detector.isKeyDown = { [unowned self] in self.physicallyDown.contains($0) }
        }
    }

    @discardableResult
    func down(_ code: Int64, at t: TimeInterval, repeating: Bool = false) -> Bool {
        lastTime = t
        physicallyDown.insert(code)
        let blocked = detector.feedDown(code, repeating: repeating, at: t)
        if blocked && blockedAt == nil { blockedAt = t }
        return blocked
    }

    func up(_ code: Int64) {
        physicallyDown.remove(code)
        detector.feedUp(code, at: lastTime)
    }

    /// Types `text` with a press every `interval` seconds, each key held for `hold`.
    func type(_ text: String, from start: TimeInterval = 0, interval: TimeInterval, hold: TimeInterval) {
        var events: [(time: TimeInterval, isDown: Bool, code: Int64)] = []
        for (i, ch) in text.enumerated() {
            guard let code = Keys.code[ch] else { continue }
            let t = start + Double(i) * interval
            events.append((t, true, code))
            events.append((t + hold, false, code))
        }
        // By time; at the same instant, releases before presses.
        events.sort { $0.time != $1.time ? $0.time < $1.time : (!$0.isDown && $1.isDown) }
        for e in events {
            if e.isDown { down(e.code, at: e.time) } else { lastTime = e.time; up(e.code) }
        }
    }

    /// Holds one key: a press, then the system's auto-repeat until `until`.
    func hold(_ code: Int64, from start: TimeInterval = 0, until end: TimeInterval) {
        down(code, at: start)
        var t = start + 0.4
        while t < end { down(code, at: t, repeating: true); t += 1.0 / 30 }
        up(code)
    }
}

private enum Keys {
    static let code: [Character: Int64] = {
        var map: [Character: Int64] = [" ": 49, "\n": 36, ",": 43, ".": 47]
        let rows: [(String, [Int64])] = [
            ("qwertyuiop", [12, 13, 14, 15, 17, 16, 32, 34, 31, 35]),
            ("asdfghjkl", [0, 1, 2, 3, 5, 4, 38, 40, 37]),
            ("zxcvbnm", [6, 7, 8, 9, 11, 45, 46]),
        ]
        for (letters, codes) in rows {
            for (ch, code) in zip(letters, codes) { map[ch] = code }
        }
        return map
    }()

    static func codes(_ s: String) -> [Int64] { s.compactMap { code[$0] } }

    static let a: Int64 = 0, s: Int64 = 1, d: Int64 = 2, f: Int64 = 3, g: Int64 = 5, h: Int64 = 4
    static let j: Int64 = 38, k: Int64 = 40, l: Int64 = 37
    static let q: Int64 = 12, one: Int64 = 18, two: Int64 = 19, three: Int64 = 20
    static let downArrow: Int64 = 125, delete: Int64 = 51, o: Int64 = 31
}

final class CatDetectorTests: XCTestCase {

    private let sentence = "the quick brown fox jumps over the lazy dog, then she preserves considered rendered words. "

    // MARK: Humans must pass

    func testFastTypingWithRolloverIsNotBlocked() {
        // ~170 wpm, each key still down when the next one lands.
        let kb = Keyboard()
        kb.type(String(repeating: sentence, count: 4), interval: 0.07, hold: 0.12)
        XCTAssertNil(kb.blockedAt)
    }

    func testFastTypingIsNotBlockedOnHighSensitivity() {
        let kb = Keyboard(threshold: 0.7)
        kb.type(String(repeating: sentence, count: 4), interval: 0.08, hold: 0.1)
        XCTAssertNil(kb.blockedAt)
    }

    func testHoldingAnArrowKeyIsNotBlocked() {
        let kb = Keyboard(threshold: 0.7)
        kb.hold(Keys.downArrow, until: 4)
        XCTAssertNil(kb.blockedAt)
    }

    func testHoldingALetterIsNotBlocked() {
        let kb = Keyboard(threshold: 0.7)
        kb.hold(Keys.o, until: 4)
        XCTAssertNil(kb.blockedAt)
    }

    func testHoldingDeleteIsNotBlocked() {
        let kb = Keyboard(threshold: 0.7)
        kb.hold(Keys.delete, until: 4)
        XCTAssertNil(kb.blockedAt)
    }

    func testAutoRepeatIsNotCountedAsPresses() {
        let kb = Keyboard()
        kb.hold(Keys.o, until: 3)
        XCTAssertFalse(kb.detector.firing.contains(.burst))
        XCTAssertFalse(kb.detector.firing.contains(.hammer))
    }

    func testTappingJInVimIsNotBlocked() {
        let kb = Keyboard(threshold: 0.7)
        for i in 0..<20 {
            let t = Double(i) * 0.09
            kb.down(Keys.j, at: t)
            kb.up(Keys.j)
        }
        XCTAssertNil(kb.blockedAt)
    }

    func testThreeKeyChordAloneDoesNotBlockAtDefault() {
        let kb = Keyboard()
        kb.down(Keys.a, at: 0)
        kb.down(Keys.s, at: 0.01)
        kb.down(Keys.d, at: 0.02)
        XCTAssertTrue(kb.detector.firing.contains(.pawPress))
        XCTAssertNil(kb.blockedAt)
    }

    // MARK: Cats must be caught

    func testFourKeysAtOnceBlocksImmediately() {
        let kb = Keyboard()
        kb.down(Keys.a, at: 0)
        kb.down(Keys.s, at: 0.01)
        kb.down(Keys.d, at: 0.02)
        XCTAssertFalse(kb.detector.blocking)
        XCTAssertTrue(kb.down(Keys.f, at: 0.03))
        XCTAssertEqual(kb.detector.firing, [.pawPress, .widePaw])
    }

    func testTwoPawStepsBlock() {
        let kb = Keyboard()
        for (i, c) in [Keys.a, Keys.s, Keys.d].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        for c in [Keys.a, Keys.s, Keys.d] { kb.up(c) }
        kb.down(Keys.h, at: 0.4)
        kb.down(Keys.j, at: 0.41)
        XCTAssertTrue(kb.down(Keys.k, at: 0.42))
        XCTAssertTrue(kb.detector.firing.contains(.steps))
    }

    func testCatSittingDownBlocks() {
        // Keys go down one by one (too spread out to look like a single paw), then stay down.
        let kb = Keyboard()
        let keys: [Int64] = [Keys.a, Keys.s, Keys.d, Keys.f, Keys.g, Keys.h]
        for (i, c) in keys.enumerated() { kb.down(c, at: Double(i) * 0.05) }
        var t = 0.4
        while t < 1.0 {
            for c in keys { kb.down(c, at: t, repeating: true) }
            t += 1.0 / 30
        }
        XCTAssertNotNil(kb.blockedAt)
        XCTAssertLessThan(kb.blockedAt ?? .infinity, 0.5)
        XCTAssertTrue(kb.detector.firing.contains(.heavy))
    }

    func testPawRollAcrossTheKeyboardIsDetected() {
        XCTAssertEqual(CatDetector.longestRoll(Keys.codes("sdfgh")), 5)
        XCTAssertEqual(CatDetector.longestRoll(Keys.codes("qwert")), 5)
    }

    func testWordsThatBounceBetweenNeighboursAreNotRolls() {
        for word in ["preserve", "considered", "rendered", "were", "trees", "redress"] {
            XCTAssertLessThan(CatDetector.longestRoll(Keys.codes(word)), 5, word)
        }
    }

    // MARK: Release

    func testAutoReleaseAfterTheCatLeaves() {
        let kb = Keyboard()
        for (i, c) in [Keys.a, Keys.s, Keys.d, Keys.f].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        XCTAssertTrue(kb.detector.blocking)
        for c in [Keys.a, Keys.s, Keys.d, Keys.f] { kb.up(c) }
        XCTAssertFalse(kb.detector.tickAutoRelease(at: 0.5))
        XCTAssertTrue(kb.detector.tickAutoRelease(at: 1.1))
        XCTAssertFalse(kb.detector.blocking)
        XCTAssertEqual(kb.detector.score, 0)
    }

    func testNoAutoReleaseWhileKeysAreStillDown() {
        let kb = Keyboard()
        for (i, c) in [Keys.a, Keys.s, Keys.d, Keys.f].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        XCTAssertFalse(kb.detector.tickAutoRelease(at: 5))
        XCTAssertTrue(kb.detector.blocking)
    }

    func testStayLockedWaitsForUnlock() {
        let kb = Keyboard()
        kb.detector.stayLocked = true
        for (i, c) in [Keys.a, Keys.s, Keys.d, Keys.f].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        for c in [Keys.a, Keys.s, Keys.d, Keys.f] { kb.up(c) }
        XCTAssertFalse(kb.detector.tickAutoRelease(at: 10))
        kb.detector.unlock(at: 10)
        XCTAssertFalse(kb.detector.blocking)
    }

    func testMissedKeyUpDoesNotKeepTheClampOn() {
        let kb = Keyboard()
        for (i, c) in [Keys.a, Keys.s, Keys.d, Keys.f].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        // The key-ups never reach the detector (macOS had the tap switched off)...
        kb.physicallyDown.removeAll()
        // ...but the keys are physically up, so it still releases.
        XCTAssertTrue(kb.detector.tickAutoRelease(at: 1.1))
    }

    func testPhantomHeldKeysDoNotCauseFalsePositives() {
        let kb = Keyboard()
        // Three key-ups were missed earlier.
        kb.down(Keys.q, at: 0); kb.down(Keys.one, at: 0.01); kb.down(Keys.two, at: 0.02)
        kb.physicallyDown.removeAll()
        // A single fresh press must not count those three as held.
        kb.down(Keys.l, at: 5)
        XCTAssertEqual(kb.detector.heldCount, 1)
        XCTAssertFalse(kb.detector.blocking)
    }

    func testUnlockKeepsTrackOfACatThatIsStillSitting() {
        let kb = Keyboard()
        let keys: [Int64] = [Keys.a, Keys.s, Keys.d, Keys.f, Keys.g]
        for (i, c) in keys.enumerated() { kb.down(c, at: Double(i) * 0.01) }
        XCTAssertTrue(kb.detector.blocking)
        kb.detector.unlock(at: 1)
        XCTAssertFalse(kb.detector.blocking)
        XCTAssertEqual(kb.detector.heldCount, 5)
        // The cat hasn't moved: auto-repeat alone re-clamps.
        XCTAssertTrue(kb.down(Keys.a, at: 1.05, repeating: true))
    }

    // MARK: Without Input Monitoring (the system can't be asked which keys are down)

    func testFourKeysAtOnceBlocksWithoutAskingTheSystem() {
        let kb = Keyboard(canAskSystem: false)
        kb.down(Keys.a, at: 0)
        kb.down(Keys.s, at: 0.01)
        kb.down(Keys.d, at: 0.02)
        XCTAssertTrue(kb.down(Keys.f, at: 0.03))
    }

    func testCatSittingBlocksWithoutAskingTheSystem() {
        let kb = Keyboard(canAskSystem: false)
        let keys: [Int64] = [Keys.a, Keys.s, Keys.d, Keys.f, Keys.g, Keys.h]
        for (i, c) in keys.enumerated() { kb.down(c, at: Double(i) * 0.05) }
        XCTAssertNotNil(kb.blockedAt)
    }

    func testFastTypingPassesWithoutAskingTheSystem() {
        let kb = Keyboard(canAskSystem: false)
        kb.type(String(repeating: sentence, count: 4), interval: 0.07, hold: 0.12)
        XCTAssertNil(kb.blockedAt)
    }

    func testLostKeyUpsAreForgottenAfterSilence() {
        let kb = Keyboard(canAskSystem: false)
        for (i, c) in [Keys.a, Keys.s, Keys.d, Keys.f].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        XCTAssertTrue(kb.detector.blocking)
        // Key-ups were lost: still paused shortly after...
        XCTAssertFalse(kb.detector.tickAutoRelease(at: 1.5))
        // ...but released once nothing has happened for a while.
        XCTAssertTrue(kb.detector.tickAutoRelease(at: 2.5))
    }

    func testAutoReleaseWithoutAskingTheSystem() {
        let kb = Keyboard(canAskSystem: false)
        for (i, c) in [Keys.a, Keys.s, Keys.d, Keys.f].enumerated() { kb.down(c, at: Double(i) * 0.01) }
        for c in [Keys.a, Keys.s, Keys.d, Keys.f] { kb.up(c) }
        XCTAssertFalse(kb.detector.tickAutoRelease(at: 0.5))
        XCTAssertTrue(kb.detector.tickAutoRelease(at: 1.1))
    }

    // MARK: Geometry

    func testAdjacencyFollowsThePhysicalKeyboard() {
        XCTAssertTrue(CatDetector.areAdjacent(Keys.q, Keys.one))
        XCTAssertTrue(CatDetector.areAdjacent(Keys.q, Keys.two))
        XCTAssertFalse(CatDetector.areAdjacent(Keys.q, Keys.three))
        XCTAssertTrue(CatDetector.areAdjacent(Keys.a, Keys.q))
        XCTAssertTrue(CatDetector.areAdjacent(Keys.s, Keys.d))
        XCTAssertFalse(CatDetector.areAdjacent(Keys.a, Keys.a))
        XCTAssertFalse(CatDetector.areAdjacent(Keys.a, Keys.l))
        // Symmetric.
        for a in Keys.code.values {
            for b in Keys.code.values {
                XCTAssertEqual(CatDetector.areAdjacent(a, b), CatDetector.areAdjacent(b, a))
            }
        }
    }

    func testMaxWithinAndPawLandings() {
        XCTAssertEqual(CatDetector.maxWithin([0, 0.01, 0.02, 0.5], span: 0.04), 3)
        XCTAssertEqual(CatDetector.maxWithin([], span: 0.04), 0)
        XCTAssertEqual(CatDetector.pawLandings(in: [0, 0.01, 0.02, 0.5, 0.51, 0.52], span: 0.04), 2)
        XCTAssertEqual(CatDetector.pawLandings(in: [0, 0.1, 0.2, 0.3], span: 0.04), 0)
    }
}
