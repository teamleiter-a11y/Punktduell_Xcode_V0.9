import Foundation

enum Ink: String, Codable { case red, blue, black, star, sack, monster
    var enemy: Ink { self == .red ? .blue : .red }
    var hazard: Bool { self == .sack || self == .monster }
    var title: String {
        switch self {
        case .red: "Rot"
        case .blue: "Dunkelblau"
        case .black: "Schwarz"
        case .star: "Bonusstern, 20 Punkte"
        case .sack: "Diebessack, tippen zum Vertreiben"
        case .monster: "Sternenmonster, tippen zum Vertreiben"
        }
    }
    var symbol: String { self == .red ? "▲" : self == .blue ? "◆" : self == .star ? "★" : "×" }
}
struct Target: Codable, Identifiable, Equatable {
    let id: UUID
    let cell: Int
    let ink: Ink
    let expires: Double
}
struct Hit: Codable, Equatable {
    let target: Target
    let player: Ink
    let point: Int
}
struct Theft: Codable, Equatable {
    let hazard: Target
    let victims: [Target]
}
enum VisitorKind: String, Codable { case shootingStar, ladybug }
struct VisitorEvent: Codable, Equatable {
    let ordinal: Int
    let kind: VisitorKind
}
struct Board: Codable, Equatable {
    var level = 1
    var seconds = Int(Match.duration)
    var red = 0
    var blue = 0
    var levelRed = 0
    var levelBlue = 0
    var possibleRed = 0
    var possibleBlue = 0
    var targets: [Target] = []
    var phase = "ready"
    var hit: Hit?
    var theft: Theft?
    var fishPass = 0
    var visitor: VisitorEvent?
    var paused = false
    var matchID = UUID()

    func possible(for player: Ink) -> Int { player == .red ? possibleRed : possibleBlue }
    func earned(by player: Ink) -> Int { player == .red ? levelRed : levelBlue }
    func required(for player: Ink) -> Int { (possible(for: player) + 1) / 2 }
    func reached(by player: Ink) -> Bool { possible(for: player) > 0 && earned(by: player) >= required(for: player) }
    func percent(for player: Ink) -> Int { max(0, earned(by: player)) * 100 / max(1, possible(for: player)) }
}
struct Match {
    static let duration = 60.0
    static let interlude = 1.25
    static let levels = 30
    static let rows = 7, columns = 5
    static let starDuration = 2.4
    static let starPoints = 20
    var board = Board()
    static let warningTime = 2.6
    static let firstSack = 16.0, monsterTime = 34.0, firstFish = 8.0, firstVisitor = 10.0
    private var start = 0.0, next = 0.0, nextStar = 0.0, transitionAt = 0.0
    private var nextSack = Double.infinity, nextMonster = Double.infinity, nextFish = Double.infinity
    private var nextVisitor = Double.infinity, visitorOrdinal = 0, visitorIndex = 0
    private var entryRed = 0, entryBlue = 0
    private var dual = false
    private var pausedAt: Double?
    private static func difficulty(_ level: Int) -> Double { Double(min(max(level, 1), levels) - 1) / Double(levels - 1) }
    static func interval(_ level: Int) -> Double { 1.13 - difficulty(level) * 0.63 }
    static func lifespan(_ level: Int) -> Double { 2.20 - difficulty(level) * 1.10 }
    static func quota(_ level: Int) -> Int { 3 + Int(difficulty(level) * 5 + 0.0001) }

    mutating func begin(_ now: Double, dual: Bool = false, firstStarDelay: Double = Double.random(in: 12...18), startLevel: Int = 1) {
        board = Board()
        board.level = min(Self.levels, max(1, startLevel))
        entryRed = 0; entryBlue = 0; visitorOrdinal = 0
        self.dual = dual
        enterLevel(now, firstStarDelay: firstStarDelay)
    }
    private mutating func enterLevel(_ now: Double, firstStarDelay: Double = Double.random(in: 12...18)) {
        board.phase = "play"
        board.seconds = Int(Self.duration)
        board.targets = []; board.hit = nil; board.theft = nil; board.visitor = nil
        board.levelRed = 0; board.levelBlue = 0
        board.possibleRed = 0; board.possibleBlue = 0
        board.paused = false; pausedAt = nil
        start = now; next = now; nextStar = now + firstStarDelay
        let level = board.level
        nextSack = level >= 3 ? now + Self.firstSack : .infinity
        nextMonster = [4, 8].contains(level) ? now + Self.monsterTime : .infinity
        nextFish = [5, 7].contains(level) ? now + Self.firstFish : .infinity
        nextVisitor = now + Self.firstVisitor + Double((level - 1) % 5)
        visitorIndex = 0
        tick(now)
    }
    mutating func retry(_ now: Double) {
        guard board.phase == "retry" else { return }
        board.red = entryRed; board.blue = entryBlue
        enterLevel(now)
    }
    mutating func tick(_ now: Double) {
        guard !board.paused else { return }
        if board.phase == "fade" {
            guard now >= transitionAt else { return }
            enterLevel(now)
            return
        }
        guard board.phase == "play" else { return }
        let level = board.level
        let elapsed = max(0, now - start)
        let remaining = Self.duration - elapsed
        if remaining <= 0 {
            board.seconds = 0
            board.targets = []; board.hit = nil; board.theft = nil; board.visitor = nil
            guard board.reached(by: .red) || (dual && board.reached(by: .blue)) else {
                board.phase = "retry"
                return
            }
            if level == Self.levels {
                board.phase = "done"
                return
            }
            entryRed = board.red; entryBlue = board.blue
            board.level += 1
            board.seconds = Int(Self.duration)
            board.phase = "fade"
            transitionAt = now + Self.interlude
            return
        }
        board.seconds = Int(ceil(remaining))
        if now >= nextVisitor && remaining > 6 {
            let kind: VisitorKind = (level + visitorIndex).isMultiple(of: 2) ? .ladybug : .shootingStar
            visitorIndex += 1; visitorOrdinal += 1
            board.visitor = VisitorEvent(ordinal: visitorOrdinal, kind: kind)
            nextVisitor = now + Double(24 + (level % 4) * 2)
        }
        applyTheft(now)
        board.targets.removeAll { $0.expires <= now }
        if now >= nextFish, remaining > 4.5 {
            board.fishPass += 1
            nextFish = now + Double.random(in: 13...20)
        }
        if remaining > Self.warningTime + 1, !board.targets.contains(where: { $0.ink.hazard }) {
            if now >= nextMonster {
                if spawn(.monster, until: now + Self.warningTime) {
                    nextMonster = .infinity
                    let rescueWindow = now + Self.warningTime + 1.35
                    let stars = board.targets.filter { $0.ink == .star }
                    if stars.isEmpty {
                        _ = spawn(.star, until: rescueWindow)
                    } else {
                        board.targets = board.targets.map {
                            $0.ink == .star ? Target(id: $0.id, cell: $0.cell, ink: .star, expires: max($0.expires, rescueWindow)) : $0
                        }
                    }
                    nextStar = max(nextStar, now + Self.warningTime + 7)
                }
            } else if now >= nextSack, spawn(.sack, until: now + Self.warningTime) {
                nextSack = now + Double.random(in: 16...25)
            }
        }
        if now >= nextStar, remaining > Self.starDuration {
            nextStar = now + (spawn(.star, until: now + Self.starDuration) ? Double.random(in: 19...24) : 0.2)
        }
        guard now >= next, remaining > Self.lifespan(level) else { return }
        next = now + Self.interval(level)
        let filled = Set(board.targets.map(\.cell))
        let cells = (0..<(Self.rows * Self.columns)).filter { !filled.contains($0) }.shuffled()
        var inks: [Ink] = [.red, .blue, .black]
        for index in 3..<Self.quota(level) {
            inks.append(index == 4 ? .black : (Int(elapsed / Self.interval(level)) % 2 == (index % 2) ? .red : .blue))
        }
        for (cell, ink) in zip(cells, inks) {
            addTarget(ink, cell: cell, until: now + Self.lifespan(level))
        }
    }
    mutating func setPaused(_ paused: Bool, now: Double) {
        guard (board.phase == "play" || board.phase == "fade"), paused != board.paused else { return }
        if paused {
            tick(now)
            guard board.phase == "play" || board.phase == "fade" else { return }
            pausedAt = now
            board.paused = true
        } else if let pausedAt {
            let delay = max(0, now - pausedAt)
            start += delay; next += delay; nextStar += delay; transitionAt += delay
            nextVisitor += delay
            nextSack += delay; nextMonster += delay; nextFish += delay
            board.targets = board.targets.map { Target(id: $0.id, cell: $0.cell, ink: $0.ink, expires: $0.expires + delay) }
            board.paused = false
            self.pausedAt = nil
        }
    }

    @discardableResult private mutating func spawn(_ ink: Ink, until: Double) -> Bool {
        let filled = Set(board.targets.map(\.cell))
        guard let cell = (0..<(Self.rows * Self.columns)).filter({ !filled.contains($0) }).randomElement() else { return false }
        addTarget(ink, cell: cell, until: until)
        return true
    }

    private mutating func addTarget(_ ink: Ink, cell: Int, until: Double) {
        board.targets.append(Target(id: UUID(), cell: cell, ink: ink, expires: until))
        if ink == .blue { board.possibleRed += 1 }
        if ink == .red { board.possibleBlue += 1 }
        if ink == .star { board.possibleRed += Self.starPoints; board.possibleBlue += Self.starPoints }
    }

    private mutating func applyTheft(_ now: Double) {
        guard let hazard = board.targets.first(where: { $0.ink.hazard && $0.expires <= now }) else { return }
        let live = board.targets.filter { $0.expires > now }
        let victims: [Target]
        if hazard.ink == .monster {
            victims = live.filter { $0.ink == .star }
        } else {
            victims = [Ink.red, .blue].compactMap { c in
                live.filter { $0.ink == c }.max(by: { $0.expires < $1.expires })
            }
        }
        let ids = Set(victims.map(\.id))
        board.targets.removeAll { $0.id == hazard.id || ids.contains($0.id) }
        board.theft = Theft(hazard: hazard, victims: victims)
    }

    @discardableResult mutating func tap(_ id: UUID, by player: Ink, now: Double) -> Int {
        guard !board.paused, board.phase == "play", now < start + Self.duration,
              (player == .red || player == .blue),
              let index = board.targets.firstIndex(where: { $0.id == id && $0.expires > now }),
              board.targets[index].ink != player else { return 0 }
        let target = board.targets.remove(at: index)
        let point = target.ink.hazard ? 0 : target.ink == .star ? Self.starPoints : target.ink == .black ? -1 : 1
        board.hit = Hit(target: target, player: player, point: point)
        if player == .red { board.red += point; board.levelRed += point }
        else { board.blue += point; board.levelBlue += point }
        return point
    }
}
struct Packet: Codable { var board: Board? = nil; var tap: UUID? = nil; var pause: Bool? = nil }
struct RankEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let solo: Bool
    let score: Int
    let opponent: Int
    let date: Date
}
struct Ranking: Codable, Equatable {
    private(set) var entries: [RankEntry] = []
    func top(solo: Bool) -> [RankEntry] { entries.filter { $0.solo == solo } }
    mutating func record(_ entry: RankEntry) {
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.append(entry)
        entries.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.date != $1.date { return $0.date > $1.date }
            return $0.id.uuidString < $1.id.uuidString
        }
        entries = Array(top(solo: true).prefix(10)) + Array(top(solo: false).prefix(10))
    }
}
