import SwiftUI
import UIKit
import AVFoundation

private enum Cue: CaseIterable {
    case tap, hit, trap, star
    static func dot(_ ink: Ink) -> Self { ink == .star ? .star : ink == .black || ink.hazard ? .trap : .hit }
    var duration: Double {
        switch self {
        case .tap: 0.055
        case .hit: 0.155
        case .trap: 0.195
        case .star: 0.33
        }
    }
    func wave() -> Data {
        let rate = 24_000
        let count = Int(duration * Double(rate))
        var data = Data()
        func put<T: FixedWidthInteger>(_ n: T) {
            var le = n.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        func tag(_ s: String) { data.append(contentsOf: s.utf8) }
        tag("RIFF"); put(UInt32(36 + 2 * count)); tag("WAVE")
        tag("fmt "); put(UInt32(16)); put(UInt16(1)); put(UInt16(1))
        put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
        tag("data"); put(UInt32(2 * count))
        var state: UInt32 = 4309
        for i in 0..<count {
            let t = Double(i) / Double(rate)
            let u = t / duration
            let edge = min(1, t / 0.003) * min(1, (duration - t) / 0.016)
            state = state &* 1_664_525 &+ 1_013_904_223
            let noise = Double(state & 65_535) / 32_768 - 1
            let p = 2 * Double.pi
            let value: Double
            switch self {
            case .tap:
                value = sin(p * (340 * t - 980 * t * t)) * exp(-5 * u) * 0.36
            case .hit:
                value = sin(p * (780 * t - 1350 * t * t)) * exp(-5 * u) * 0.45 + noise * exp(-70 * t) * 0.25
            case .trap:
                value = (sin(p * (188 * t - 210 * t * t)) * 0.60 + sin(p * 94 * t) * 0.16) * exp(-4.0 * u) + noise * exp(-26 * t) * 0.19
            case .star:
                let notes = [523.25, 659.25, 783.99, 1046.5]
                value = notes.enumerated().reduce(0.0) { sum, note in
                    let age = t - Double(note.offset) * 0.049
                    guard age >= 0 else { return sum }
                    let f = note.element
                    let tone = (sin(p * f * age) + 0.23 * sin(p * f * 2 * age))
                    return sum + tone * min(1, age / 0.008) * exp(-19 * age) * 0.30
                }
            }
            put(Int16(max(-1, min(1, value * edge)) * 32767))
        }
        return data
    }
}

@MainActor private final class Effects {
    private var players: [Cue: [AVAudioPlayer]] = [:]
    private var positions: [Cue: Int] = [:]
    init() {
        try? AVAudioSession.sharedInstance().setCategory(.ambient)
        for kind in Cue.allCases {
            let audio = kind.wave()
            players[kind] = (0..<4).compactMap { _ in
                let player = try? AVAudioPlayer(data: audio, fileTypeHint: AVFileType.wav.rawValue)
                player?.volume = 0.65
                player?.prepareToPlay()
                return player
            }
        }
    }
    func play(_ kind: Cue) {
        guard let bank = players[kind], !bank.isEmpty else { return }
        let index = positions[kind, default: 0] % bank.count
        positions[kind] = index + 1
        let player = bank[index]
        if player.isPlaying { player.stop() }
        player.currentTime = 0
        let played = player.play()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--smoke-sfx") {
            print("PD_SFX \(kind) \(played) \(player.duration)")
            fflush(stdout)
        }
        #endif
    }
}

struct Burst: Identifiable {
    let target: Target
    let since: Double
    let delta: Int?
    var id: UUID { target.id }
}

@MainActor final class Game: ObservableObject {
    @Published var board = Board()
    @Published var page = "home"
    @Published var code = ""
    @Published var message = ""
    @Published var linked = false
    @Published var side = Ink.red
    @Published var feedback = ""
    @Published var soundOn = UserDefaults.standard.object(forKey: "punktduell.sound") as? Bool ?? true
    private let effects = Effects()
    private func sound(_ kind: Cue) { if soundOn { effects.play(kind) } }
    func menuSound() { sound(.tap) }
    func toggleSound() {
        soundOn.toggle()
        UserDefaults.standard.set(soundOn, forKey: "punktduell.sound")
        menuSound()
    }
    #if DEBUG
    func verifySounds() async {
        for cue in Cue.allCases {
            effects.play(cue)
            try? await Task.sleep(for: .milliseconds(360))
        }
    }
    #endif
    @Published var bursts: [Burst] = []
    @Published fileprivate var school: School?
    @Published fileprivate var crossing: Crossing?
    @Published private(set) var ranking = UserDefaults.standard.data(forKey: "punktduell.ranking.v8")
        .flatMap { try? JSONDecoder().decode(Ranking.self, from: $0) } ?? Ranking()
    private var recentHits: Set<UUID> = []
    private var mode = ""
    private var match = Match()
    private var link: Link?
    private var aiNext = 0.0
    private var lastFeedback = 0.0
    private var timer: Timer?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    init() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.035, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.step() }
        }
    }
    func home() {
        link?.stop(); link = nil
        page = "home"; mode = ""; linked = false; message = ""; code = ""; side = .red
        board = Board(); feedback = ""; bursts = []; recentHits = []; school = nil; crossing = nil
    }
    func solo() { home(); mode = "solo"; begin() }
    func pairing(_ host: Bool) {
        home(); page = host ? "host" : "join"; mode = page
        side = host ? .red : .blue
        if host {
            code = String(Int.random(in: 1000...9999)); openLink(true)
        }
    }
    func openLink(_ host: Bool) {
        guard code.count == 4, code.allSatisfy({ $0.isASCII && $0.isNumber }) else { return }
        link?.stop()
        let l = Link(); link = l
        message = host ? "Warte auf das zweite iPhone …" : "Suche den Raum …"
        l.status = { [weak self, weak l] msg in if let self, self.link === l { self.message = msg } }
        l.connected = { [weak self, weak l] on in
            guard let self, self.link === l else { return }
            self.linked = on
            if on {
                self.message = host ? "Beide bereit. Du kannst starten." : "Verbunden. Rot startet das Duell."
            } else {
                self.board = Board(); self.page = "lost"; self.match = Match(); self.feedback = ""
            }
        }
        l.incoming = { [weak self, weak l] packet in
            guard let self, self.link === l, self.linked else { return }
            if host, let pause = packet.pause { self.applyPause(pause) }
            if host, let id = packet.tap { self.use(id, by: .blue) }
            if !host, let new = packet.board {
                if self.page != "arena" { self.page = "arena" }
                if ["done","retry"].contains(self.board.phase), new.phase == "play" { self.bursts = []; self.recentHits = []; self.feedback = "" }
                if let hit = new.hit, self.board.hit != hit, new.phase == "play" {
                    self.burst(hit.target, delta: hit.player == self.side ? hit.point : nil)
                    if hit.player == self.side { self.signal(hit.point) }
                }
                if let theft = new.theft, self.board.theft != theft, new.phase == "play" { self.showTheft(theft) }
                if new.level != self.board.level { self.bursts = [] }
                self.updateSceneEvents(new)
                self.recordFinish(new)
                self.board = new
            }
        }
        if host { l.host(code) } else { l.join(code) }
    }
    func begin() {
        guard mode == "solo" || (mode == "host" && linked) else { return }
        feedback = ""; bursts = []; recentHits = []; aiNext = now + 0.8
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        let preview: (Int, Double)? = args.contains("--smoke-sack") ? (3, Match.firstSack + 0.06) :
            args.contains("--smoke-monster") ? (4, Match.monsterTime + 0.06) :
            args.contains("--smoke-fish") ? (5, Match.firstFish + 0.06) :
            args.contains("--smoke-meteor") ? (1, Match.firstVisitor + 0.1) :
            args.contains("--smoke-ladybug") ? (2, Match.firstVisitor + 1.1) :
            args.contains("--smoke-retry") ? (1, Match.duration) : nil
        let level = preview?.0 ?? (args.contains("--smoke-final") ? 30 : 1)
        let jump = preview?.1 ?? 0
        let quickStar = args.contains("--smoke-star") || args.contains("--smoke-star-hit")
        if args.contains("--smoke-transition") {
            let base = now - 58
            match.begin(base, firstStarDelay: 10)
            for step in 0..<232 {
                let time = base + Double(step) * 0.25
                match.tick(time)
                for dot in match.board.targets where dot.ink == .blue || dot.ink == .star {
                    match.tap(dot.id, by: .red, now: time)
                }
            }
        } else {
            match.begin(now - jump, dual: !isSolo, firstStarDelay: quickStar ? 0 : 15, startLevel: level)
        }
        #else
        match.begin(now, dual: !isSolo)
        #endif
        match.tick(now); page = "arena"
        publish()
    }
    func replay() {
        guard board.phase == "done", mode != "join" else { return }
        begin()
    }
    func retryLevel() {
        guard board.phase == "retry", !isGuest else { return }
        feedback = ""; bursts = []; recentHits = []; school = nil; crossing = nil
        aiNext = now + 0.8
        match.retry(now); publish()
    }
    var isGuest: Bool { mode == "join" }
    var isSolo: Bool { mode == "solo" }
    func togglePause() {
        guard page == "arena", board.phase == "play" || board.phase == "fade" else { return }
        menuSound()
        if isGuest { link?.send(Packet(pause: !board.paused)) }
        else { applyPause(!board.paused) }
    }
    private func applyPause(_ paused: Bool) {
        guard page == "arena", paused != board.paused else { return }
        match.setPaused(paused, now: now)
        if paused { feedback = ""; bursts = []; school = nil; crossing = nil }
        else { aiNext = now + 0.65 }
        publish()
    }
    private func recordFinish(_ new: Board) {
        guard new.phase == "done", board.phase != "done" else { return }
        let names = side == .red ? (new.red, new.blue) : (new.blue, new.red)
        ranking.record(RankEntry(id: new.matchID, solo: isSolo, score: names.0, opponent: names.1, date: Date()))
        if let data = try? JSONEncoder().encode(ranking) { UserDefaults.standard.set(data, forKey: "punktduell.ranking.v8") }
    }
    func tap(_ id: UUID) {
        guard page == "arena", board.phase == "play", !board.paused else { return }
        guard let target = board.targets.first(where: { $0.id == id }),
              !bursts.contains(where: { $0.id == id }) else { return }
        guard target.ink != side else { menuSound(); return }
        if mode == "join" {
            sound(.dot(target.ink))
            burst(target, delta: nil, confirmed: false)
            link?.send(Packet(tap: id))
        } else { use(id, by: side) }
    }
    private func use(_ id: UUID, by player: Ink) {
        guard page == "arena", board.phase == "play", !board.paused else { return }
        match.tick(now)
        let change = match.tap(id, by: player, now: now)
        if let hit = match.board.hit, hit.target.id == id, hit != board.hit {
            burst(hit.target, delta: player == side ? change : nil)
            if player == side { sound(.dot(hit.target.ink)); signal(change) }
        }
        publish()
    }
    private func burst(_ target: Target, delta: Int?, confirmed: Bool = true) {
        if confirmed && !recentHits.insert(target.id).inserted { return }
        if let i = bursts.firstIndex(where: { $0.id == target.id }) {
            if let delta { bursts[i] = Burst(target: target, since: bursts[i].since, delta: delta) }
        } else { bursts.append(Burst(target: target, since: now, delta: delta)) }
    }
    private func showTheft(_ theft: Theft) {
        burst(theft.hazard, delta: nil)
        for victim in theft.victims { burst(victim, delta: nil) }
        if !theft.victims.isEmpty {
            feedback = theft.hazard.ink == .monster ? "Sterne geklaut" : "Kugeln geklaut"
            lastFeedback = now
            sound(.trap)
        }
    }
    private func signal(_ delta: Int) {
        feedback = delta == 0 ? "Vertrieben!" : delta > 0 ? "+\(delta)" : "−1"
        lastFeedback = now
        UIImpactFeedbackGenerator(style: delta == Match.starPoints ? .heavy : delta > 0 ? .soft : .rigid).impactOccurred()
    }
    private func publish() {
        if board != match.board {
            if board.level != match.board.level { bursts = []; recentHits = [] }
            if let theft = match.board.theft, board.theft != theft, match.board.phase == "play" { showTheft(theft) }
            updateSceneEvents(match.board)
            recordFinish(match.board)
            board = match.board
            if mode == "host" { link?.send(Packet(board: board)) }
        }
    }
    private func updateSceneEvents(_ new: Board) {
        if new.paused || new.phase != "play" {
            school = nil; crossing = nil
            return
        }
        if let evt = new.visitor, evt != board.visitor {
            crossing = Crossing(event: evt, began: now)
        } else if new.level != board.level { crossing = nil }
        if new.fishPass > board.fishPass {
            school = School(id: new.fishPass, began: now)
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("--smoke-fish") { print("PD_FISH school=\(new.fishPass), level=\(new.level)"); fflush(stdout) }
            #endif
        } else if new.level != board.level || new.phase != "play" { school = nil }
    }
    private func step() {
        if let school, now - school.began > School.duration { self.school = nil }
        if let crossing, now - crossing.began > crossing.duration { self.crossing = nil }
        if !feedback.isEmpty, now - lastFeedback > (feedback.hasSuffix("geklaut") ? 1.7 : 0.57) { feedback = "" }
        if bursts.contains(where: { now - $0.since > 0.57 }) { bursts.removeAll { now - $0.since > 0.57 } }
        guard page == "arena", mode != "join", !board.paused, board.phase == "play" || board.phase == "fade" else { return }
        let t = now
        match.tick(t)
        if mode == "solo", match.board.phase == "play", t >= aiNext {
            let speed = max(0.43, 0.91 - Double(match.board.level - 1) * 0.016)
            aiNext = t + speed + Double.random(in: 0...0.33)
            let color: Ink = Int.random(in: 0..<12) == 0 ? .black : .red
            let seenStar = match.board.targets.first {
                $0.ink == .star && $0.expires - t > 0.12 && t - ($0.expires - Match.starDuration) >= 0.64
            }
            #if DEBUG
            let isStarPreview = ProcessInfo.processInfo.arguments.contains(where: { $0 == "--smoke-star" || $0 == "--smoke-star-hit" })
            #else
            let isStarPreview = false
            #endif
            let choice = (!isStarPreview && Int.random(in: 0..<100) < 62 ? seenStar : nil)
                ?? match.board.targets.filter { $0.ink == color && $0.expires - t > 0.12 }.randomElement()
            if let target = choice {
                if match.tap(target.id, by: .blue, now: t) != 0 { burst(target, delta: nil) }
            }
        }
        publish()
    }
}
private let crimson = Color(red: 1, green: 0.27, blue: 0.38)
private let navy = Color(red: 0.03, green: 0.19, blue: 0.53)
private let ice = Color(red: 0.36, green: 0.75, blue: 1)
private let gold = Color(red: 1, green: 0.78, blue: 0.26)
private let mint = Color(red: 0.44, green: 1, blue: 0.80)
private let backdrop = Color(red: 0.035, green: 0.055, blue: 0.105)
private extension Ink {
    var fill: Color {
        switch self { case .red: crimson; case .blue: navy; case .black: .black; case .star: gold; case .sack: rgb(0x965b35); case .monster: rgb(0x7f42c5) }
    }
    var rim: Color {
        switch self {
        case .red: Color(red: 1, green: 0.67, blue: 0.70)
        case .blue: ice
        case .black: Color(white: 0.72)
        case .star: Color(red: 1, green: 0.91, blue: 0.62)
        case .sack: rgb(0xffc48d)
        case .monster: rgb(0xe6aaff)
        }
    }
    var glass: [Color] {
        switch self {
        case .red: [rgb(0xffa4b1), rgb(0xff4e71), rgb(0x9e0b39), rgb(0xf45e81)]
        case .blue: [rgb(0x94caff), rgb(0x3989de), rgb(0x062259), rgb(0x2970c9)]
        case .black: [rgb(0x767f92), rgb(0x242b39), rgb(0x05070c), rgb(0x3a4253)]
        case .star: [rgb(0xfff2a5), rgb(0xffcd40), rgb(0xa65a08), rgb(0xffc756)]
        case .sack: [rgb(0xf4b179), rgb(0x98582c), rgb(0x55301b), rgb(0xa46336)]
        case .monster: [rgb(0xd5a4ff), rgb(0x864ed4), rgb(0x36136a), rgb(0x833fe2)]
        }
    }
}
private struct SceneTheme {
    let name: String, base: UInt32, glow: UInt32, motif: Int
    var imageName: String { "world-\(motif + 1)" }
    static let all: [Self] = [
        .init(name: "Apfelblütenhain", base: 0xd4ecbc, glow: 0xd4ecbc, motif: 0),
        .init(name: "Honigwiese", base: 0xf1e3a9, glow: 0xf1e3a9, motif: 1),
        .init(name: "Wolkengarten", base: 0xd8ddfc, glow: 0xd8ddfc, motif: 2),
        .init(name: "Lavendelterrassen", base: 0xe5d7fa, glow: 0xe5d7fa, motif: 3),
        .init(name: "Kirschtal", base: 0xf5d6da, glow: 0xf5d6da, motif: 4),
        .init(name: "Seerosenbucht", base: 0xd4edce, glow: 0xd4edce, motif: 5),
        .init(name: "Wasserfallgarten", base: 0xc6ecee, glow: 0xc6ecee, motif: 6),
        .init(name: "Zitronenhügel", base: 0xf2efb0, glow: 0xf2efb0, motif: 7),
        .init(name: "Muschelstrand", base: 0xfae1ce, glow: 0xfae1ce, motif: 8),
        .init(name: "Korallenlagune", base: 0xc5ece7, glow: 0xc5ece7, motif: 9),
        .init(name: "Schmetterlingswiese", base: 0xf4e6be, glow: 0xf4e6be, motif: 10),
        .init(name: "Pfirsichhimmel", base: 0xfae1d4, glow: 0xfae1d4, motif: 11),
        .init(name: "Perleninseln", base: 0xd5eef3, glow: 0xd5eef3, motif: 12),
        .init(name: "Sonnenblumenpass", base: 0xf9ecbb, glow: 0xf9ecbb, motif: 13),
        .init(name: "Blaue Grotte", base: 0xd0e2fb, glow: 0xd0e2fb, motif: 14),
        .init(name: "Regenbogenklamm", base: 0xf2dadf, glow: 0xf2dadf, motif: 15),
        .init(name: "Gläserner Palmenhain", base: 0xd8efe0, glow: 0xd8efe0, motif: 16),
        .init(name: "Rosenzitadelle", base: 0xf6dfea, glow: 0xf6dfea, motif: 17),
        .init(name: "Himmelsbrücken", base: 0xdbe7fb, glow: 0xdbe7fb, motif: 18),
        .init(name: "Smaragdquellen", base: 0xcbeedb, glow: 0xcbeedb, motif: 19),
        .init(name: "Blütenfloss", base: 0xf8dbe7, glow: 0xf8dbe7, motif: 20),
        .init(name: "Pastelldünen", base: 0xf7e8cb, glow: 0xf7e8cb, motif: 21),
        .init(name: "Schneeglöckchenwald", base: 0xdae8ec, glow: 0xdae8ec, motif: 22),
        .init(name: "Kristallgarten", base: 0xe1dcf8, glow: 0xe1dcf8, motif: 23),
        .init(name: "Bernstein-Kaskaden", base: 0xf8e8c6, glow: 0xf8e8c6, motif: 24),
        .init(name: "Wolkenpagode", base: 0xf5dfdd, glow: 0xf5dfdd, motif: 25),
        .init(name: "Lilienobservatorium", base: 0xd9eedb, glow: 0xd9eedb, motif: 26),
        .init(name: "Mondblumen", base: 0xe9e3f9, glow: 0xe9e3f9, motif: 27),
        .init(name: "Sternenufer", base: 0xd7e6f4, glow: 0xd7e6f4, motif: 28),
        .init(name: "Sonnenschloss", base: 0xfae8c7, glow: 0xfae8c7, motif: 29)
    ]
    static func level(_ level: Int) -> Self { all[min(max(level - 1, 0), all.count - 1)] }
}
private func rgb(_ n: UInt32) -> Color {
    Color(red: Double(n >> 16) / 255, green: Double((n >> 8) & 255) / 255, blue: Double(n & 255) / 255)
}

private struct Scenery: View {
    let theme: SceneTheme
    var body: some View {
        GeometryReader { geo in
            ZStack {
                rgb(theme.base)
                Image(theme.imageName)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .clipped()
                LinearGradient(stops: [
                    .init(color: backdrop.opacity(0.17), location: 0),
                    .init(color: backdrop.opacity(0.02), location: 0.37),
                    .init(color: backdrop.opacity(0.02), location: 0.70),
                    .init(color: backdrop.opacity(0.21), location: 1)
                ], startPoint: .top, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct BurstView: View {
    let burst: Burst
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body: some View {
        TimelineView(.animation) { _ in
            let t = min(1, max(0, (ProcessInfo.processInfo.systemUptime - burst.since) / 0.55))
            let amount = CGFloat(1 - pow(1 - t, 3))
            let tint = burst.target.ink.rim
            let special = burst.target.ink == .star
            ZStack {
                Circle().fill(RadialGradient(colors: [.white.opacity(0.76), tint.opacity(0.49), .clear], center: .center, startRadius: 0, endRadius: size * 0.8))
                    .frame(width: size * (0.70 + amount * 0.65))
                    .opacity(max(0, 1 - 2.6 * t))
                if !reduce {
                    Circle().strokeBorder(tint.opacity(0.7), lineWidth: 1)
                        .frame(width: size * (0.37 + amount * (special ? 1.66 : 1.26)))
                        .opacity(pow(1-t, 1.6))
                }
                Circle().strokeBorder(tint, lineWidth: max(1, 4 * (1 - amount)))
                    .frame(width: size * (0.57 + (reduce ? 0 : amount) * 0.77))
                    .opacity(pow(1-t, 2))
                Circle().fill(.white.opacity(max(0, 0.45 - t * 2)))
                    .frame(width: size * 0.6)
                if !reduce {
                    let count = special ? 18 : 13
                    ForEach(0..<count, id: \.self) { i in
                        let a = Double(i) * 2 * Double.pi / Double(count) + Double(i % 3) * 0.09
                        let d = (0.14 + Double(amount) * (0.43 + Double(i % 4) * 0.13)) * Double(size)
                        let length = (7 + CGFloat(i % 4) * 3) * CGFloat(1 - t * 0.56)
                        Capsule()
                            .fill(LinearGradient(colors: [i.isMultiple(of: 3) ? .white : tint, tint.opacity(0.24)], startPoint: .trailing, endPoint: .leading))
                            .frame(width: length, height: i.isMultiple(of: 4) ? 3 : 2)
                            .rotationEffect(.radians(a))
                            .offset(x: cos(a) * d, y: sin(a) * d + t * t * 10)
                            .opacity(pow(1-t, 1.5))
                    }
                }
                if let delta = burst.delta {
                    Text(delta == 0 ? "WEG!" : delta > 0 ? "+\(delta)" : "−1")
                        .font(.system(delta == Match.starPoints ? .largeTitle : delta == 0 ? .callout : .title2, design: .rounded).weight(.black))
                        .foregroundStyle(delta == Match.starPoints ? gold : delta >= 0 ? mint : crimson)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(backdrop.opacity(0.76), in: Capsule())
                        .shadow(color: .black.opacity(0.7), radius: 4)
                        .offset(y: reduce ? -13 : -9 - 29 * amount)
                        .opacity(min(1, (1-t) * 2))
                }
            }.frame(width: size, height: size)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
fileprivate struct School: Identifiable {
    static let duration = 4.1
    let id: Int
    let began: Double
    let date = Date()
}
private struct FishSchool: View {
    let school: School
    static let palette: [UInt32] = [0xff577b,0xffa041,0xffdf67,0x48e3ab,0x46b8ff,0xab79ff,0xf489da,0x4bf7ef]
    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { frame in
                let progress = min(1, max(0, (frame.date.timeIntervalSince(school.date)) / School.duration))
                ForEach(Array(Self.palette.enumerated()), id: \.offset) { i, hue in
                    let forward = (i + school.id) % 3 != 0
                    let lane = 0.16 + Double((i * 37 + school.id * 13) % 70) / 100
                    let shifted = progress * 1.52 - Double(i % 4) * 0.065 - 0.22
                    let x = geo.size.width * (forward ? shifted : 1 - shifted)
                    let y = geo.size.height * lane + sin(progress * 14 + Double(i)) * 11
                    Image(systemName: "fish.fill")
                        .font(.system(size: 24 + CGFloat(i % 4) * 5, weight: .semibold))
                        .foregroundStyle(rgb(hue).opacity(0.84))
                        .shadow(color: rgb(hue).opacity(0.35), radius: 5)
                        .scaleEffect(x: forward ? -1 : 1, y: 1)
                        .position(x: x, y: y)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
fileprivate struct Crossing {
    let event: VisitorEvent
    let began: Double
    let date = Date()
    var duration: Double { event.kind == .shootingStar ? 2.75 : 5.8 }
}

private struct WanderingVisitor: View {
    let crossing: Crossing
    var body: some View {
        GeometryReader { geo in
            TimelineView(.animation) { frame in
                let progress = min(1, max(0, frame.date.timeIntervalSince(crossing.date) / crossing.duration))
                if crossing.event.kind == .shootingStar {
                    let x = geo.size.width * (-0.25 + progress * 1.51)
                    let y = geo.size.height * (0.12 + progress * 0.49)
                    ZStack(alignment: .trailing) {
                        Capsule()
                            .fill(LinearGradient(colors: [.clear, rgb(0xffffcf).opacity(0.78), .white], startPoint: .leading, endPoint: .trailing))
                            .frame(width: 108, height: 3)
                            .padding(.trailing, 12)
                        Image(systemName: "sparkle").font(.system(size: 24, weight: .bold))
                            .foregroundStyle(.white).shadow(color: gold, radius: 5)
                    }.rotationEffect(.degrees(26))
                    .shadow(color: rgb(0xa56fd2).opacity(0.7), radius: 3)
                    .position(x: x, y: y)
                } else {
                    let direction = crossing.event.ordinal.isMultiple(of: 2) ? 1.0 : -1.0
                    let route = -0.09 + progress * 1.18
                    let x = geo.size.width * (direction > 0 ? route : 1 - route)
                    let y = geo.size.height * 0.80 + sin(progress * 13) * 8
                    let step = sin(progress * 60)
                    LadybugArt()
                    .frame(width: 42, height: 36)
                    .shadow(color: .white.opacity(0.8), radius: 1)
                    .scaleEffect(x: direction > 0 ? -1 : 1, y: 1)
                    .rotationEffect(.degrees(step * 6))
                    .position(x: x, y: y + abs(step) * 2)
                }
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
private struct LadybugArt: View {
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { row in
                Capsule().fill(rgb(0x392e3a)).frame(width: 25, height: 2.2)
                    .rotationEffect(.degrees(row == 1 ? 0 : row == 0 ? 12 : -12))
                    .offset(x: -3, y: Double(row - 1) * 7)
            }
            Circle()
                .fill(LinearGradient(colors: [rgb(0x81536a), rgb(0x211a22)], startPoint: .top, endPoint: .bottom))
                .frame(width: 13, height: 13).offset(x: 11, y: -1)
            Ellipse()
                .fill(LinearGradient(colors: [rgb(0xff9ca0), rgb(0xe43f53), rgb(0x92152d)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 25, height: 19).offset(x: -3)
                .overlay {
                    Capsule().fill(rgb(0x592739)).frame(width: 19, height: 1.2).offset(x: -2)
                    ForEach(0..<6, id: \.self) { i in
                        Circle().fill(rgb(0x3a2335)).frame(width: i.isMultiple(of: 3) ? 3 : 4)
                            .offset(x: CGFloat((i % 3) * 6 - 8), y: i < 3 ? -4 : 4)
                    }
                    Ellipse().fill(.white.opacity(0.54)).frame(width: 10, height: 3)
                        .rotationEffect(.degrees(-8)).offset(x: -7, y: -5.5)
                }
        }.accessibilityHidden(true)
    }
}
private struct DotButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.80 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
@main struct PunktduellApp: App {
    var body: some Scene { WindowGroup { Content().preferredColorScheme(.dark) } }
}
struct Content: View {
    @StateObject private var game = Game()
    @State private var showingRanking = false
    @State private var rankingSolo = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var theme: SceneTheme { .level(game.board.level) }
    private var clock: String {
        let s = game.board.seconds
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    var body: some View {
        ZStack {
            backdrop.ignoresSafeArea()
            Scenery(theme: game.page == "arena" ? theme : .level(1))
                .id(game.page == "arena" ? game.board.level : 0)
                .transition(.opacity)
            if game.page == "arena" {
                arena.padding(.horizontal, 16).padding(.vertical, 5)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 19) {
                        HStack {
                            if game.page != "home" { Button("‹ Menü") { game.menuSound(); game.home() }.tint(mint) }
                            else {
                                Label("iApp Studios", systemImage: "circle.hexagongrid.fill").font(.footnote.bold())
                                    .foregroundStyle(.white)
                            }
                            Spacer()
                            soundControl
                        }.padding(5).padding(.leading, 8)
                            .background(backdrop.opacity(0.89), in: RoundedRectangle(cornerRadius: 9))
                        if game.page == "home" {
                            hero
                            Text("SPIELMODUS").font(.caption2.monospaced().weight(.heavy)).tracking(2).foregroundStyle(.white).padding(7).background(backdrop.opacity(0.89), in: RoundedRectangle(cornerRadius: 5))
                            VStack(spacing: 10) {
                                action("Gegen den Computer", icon: "cpu", prominent: true, game.solo)
                                action("Duell auf zwei iPhones", icon: "iphone.gen3.radiowaves.left.and.right", prominent: false) { game.pairing(true) }
                                action("Mit Raumcode beitreten", icon: "number", prominent: false) { game.pairing(false) }
                                action("Rangliste", icon: "trophy.fill", prominent: false) { showingRanking = true }
                            }
                            HStack(spacing: 7) {
                                chip("+1 Treffer", mint); chip("−1 Falle", .white.opacity(0.66)); chip("★ +20", gold)
                            }
                            Text("60 Sekunden pro Level. Hol mindestens 50 % der möglichen Punkte.").font(.caption.weight(.semibold))
                                .foregroundStyle(.white).padding(7).background(backdrop.opacity(0.89), in: RoundedRectangle(cornerRadius: 5))
                        } else if game.page == "lost" {
                            Text("Verbindung verloren").font(.title2.bold())
                            action("Zurück zum Menü", icon: "house", prominent: true, game.home)
                        } else {
                            Text(game.page == "host" ? "Du bist Rot ▲" : "Du bist Dunkelblau ◆").font(.title2.bold())
                            if game.page == "host" {
                                Text(game.code).font(.system(size: 54, weight: .heavy, design: .monospaced)).foregroundStyle(mint)
                                if game.linked { action("Duell starten", icon: "play.fill", prominent: true, game.begin) }
                                Text("Gib den Code dem zweiten Spieler.").foregroundStyle(.secondary)
                            } else {
                                TextField("Vierstelliger Raumcode", text: $game.code)
                                    .keyboardType(.numberPad).font(.title2.monospaced()).padding(13).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                                if !game.linked { action("Verbinden", icon: "arrow.right", prominent: true) {
                                    game.code = String(game.code.filter { $0.isASCII && $0.isNumber }.prefix(4))
                                    game.openLink(false)
                                }.disabled(game.code.count != 4) }
                            }
                            if !game.message.isEmpty { Text(game.message).font(.subheadline).foregroundStyle(mint) }
                            Text("Beide Geräte ins gleiche WLAN. Beim ersten Duell das lokale Netzwerk erlauben.").font(.footnote).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: 470).padding(24).frame(maxWidth: .infinity)
                }.scrollDismissesKeyboard(.interactively)
                    .background(game.page == "home" ? Color.clear : backdrop.opacity(0.76))
            }
        }.animation(.easeOut(duration: 0.18), value: game.page)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.9), value: game.board.level)
            .sheet(isPresented: $showingRanking) { rankingSheet }
#if DEBUG
        .task {
            let args = ProcessInfo.processInfo.arguments
            if args.contains("--smoke-sfx") { await game.verifySounds() }
            if args.contains("--smoke-rank") { showingRanking = true }
            if args.contains("--smoke-pause") {
                game.solo()
                try? await Task.sleep(for: .milliseconds(650))
                game.togglePause()
            }
            if args.contains(where: { ["--smoke-solo", "--smoke-transition", "--smoke-burst", "--smoke-star", "--smoke-star-hit", "--smoke-sack", "--smoke-monster", "--smoke-fish", "--smoke-ladybug", "--smoke-meteor", "--smoke-retry", "--smoke-final"].contains($0) }), game.page == "home" {
                game.solo()
                if args.contains("--smoke-star-hit") {
                    try? await Task.sleep(for: .milliseconds(850))
                    if let star = game.board.targets.first(where: { $0.ink == .star }) { game.tap(star.id) }
                }
                if args.contains("--smoke-burst") {
                    for _ in 0..<35 {
                        try? await Task.sleep(for: .milliseconds(180))
                        if let dot = game.board.targets.first(where: { $0.ink == .blue }) { game.tap(dot.id) }
                    }
                }
            }
        }
#endif
    }
    private var rankingSheet: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Spielmodus", selection: $rankingSolo) {
                    Text("Solo").tag(true)
                    Text("WLAN").tag(false)
                }.pickerStyle(.segmented)
                let entries = game.ranking.top(solo: rankingSolo)
                if entries.isEmpty {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: "trophy").font(.largeTitle).foregroundStyle(gold)
                        Text("Noch kein Ergebnis").font(.headline)
                        Text("Spiele alle 30 Level, damit dein Ergebnis hier erscheint.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }.frame(maxWidth: .infinity).padding()
                    Spacer()
                } else {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { i, item in
                                HStack(spacing: 12) {
                                    Text("#\(i + 1)").font(.headline.monospacedDigit())
                                        .foregroundStyle(i == 0 ? gold : mint).frame(width: 43, alignment: .leading)
                                    VStack(alignment: .leading) {
                                        Text(item.date.formatted(date: .abbreviated, time: .shortened)).font(.subheadline.bold())
                                        Text("Gegner: \(item.opponent)").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(item.score)").font(.title3.bold().monospacedDigit())
                                }.padding(11).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                }
                Text("Die besten zehn Ergebnisse pro Modus auf diesem Gerät.").font(.caption).foregroundStyle(.secondary)
            }.padding(18)
                .background(backdrop.ignoresSafeArea())
                .navigationTitle("Rangliste")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Fertig") { showingRanking = false }.tint(mint) } }
        }
    }
    private var pauseControl: some View {
        Button { game.togglePause() } label: {
            Image(systemName: game.board.paused ? "play.fill" : "pause.fill")
                .font(.system(size: 15, weight: .semibold)).frame(width: 41, height: 41)
                .foregroundStyle(mint).background(.white.opacity(0.08), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(game.board.paused ? "Fortsetzen" : "Pause")
    }
    private var soundControl: some View {
        Button { game.toggleSound() } label: {
            Image(systemName: game.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 42, height: 42)
                .foregroundStyle(game.soundOn ? mint : .white.opacity(0.62))
                .background(.white.opacity(0.07), in: Circle())
                .overlay { Circle().strokeBorder(.white.opacity(0.11), lineWidth: 1) }
        }.buttonStyle(.plain).accessibilityLabel(game.soundOn ? "Ton ausschalten" : "Ton einschalten")
    }
    private var hero: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("VERZAUBERTE WELT").font(.caption2.monospaced().bold()).tracking(3).foregroundStyle(rgb(0x285e52))
            Text("Punktduell").font(.system(size: 47, weight: .black, design: .monospaced))
                .tracking(-2.8).minimumScaleFactor(0.55).lineLimit(1).accessibilityAddTraits(.isHeader)
            Text("Sammle Sterne, bevor sie verschwinden.").font(.subheadline.weight(.medium)).foregroundStyle(rgb(0x344850))
            HStack(spacing: 3) {
                ForEach([Ink.red, .blue, .black, .star], id: \.self) { token($0).frame(width: 36, height: 36) }
                Spacer()
                Text("30 LEVEL").font(.caption2.monospaced().bold()).foregroundStyle(rgb(0x285e52))
            }.padding(.top, 8)
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
         .foregroundStyle(backdrop)
         .background {
            RoundedRectangle(cornerRadius: 14).fill(LinearGradient(colors: [rgb(0xfff3cd), rgb(0xd9f4e8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(rgb(0x34595a), lineWidth: 2) }
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(rgb(0x34595a).opacity(0.33), lineWidth: 1).padding(5) }
        }
    }
    private func chip(_ title: String, _ tint: Color) -> some View {
        Text(title).font(.caption2.monospaced().bold()).foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 7)
            .background(backdrop.opacity(0.90), in: Capsule())
    }
    private func action(_ label: String, icon: String, prominent: Bool, _ run: @escaping () -> Void) -> some View {
        Button { game.menuSound(); run() } label: {
            HStack(spacing: 11) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold))
                    .frame(width: 31, height: 31).background((prominent ? backdrop : .white).opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                Text(label); Spacer(); Image(systemName: "arrow.up.right").font(.caption.bold())
            }.font(.headline).padding(11).padding(.horizontal, 3).frame(maxWidth: .infinity)
                .foregroundStyle(prominent ? backdrop : .white)
                .background(prominent ? mint : backdrop.opacity(0.90), in: RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(mint.opacity(prominent ? 0.80 : 0.37), lineWidth: 1.5) }
        }.buttonStyle(.plain)
    }
    private func token(_ ink: Ink) -> some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(LinearGradient(
                    stops: zip([0.0, 0.31, 0.77, 1.0], ink.glass).map {
                        Gradient.Stop(color: $0.1, location: $0.0)
                    }, startPoint: .top, endPoint: .bottom
                ))
                Circle().fill(RadialGradient(colors: [ink.rim.opacity(0.54), .clear], center: .bottom, startRadius: 1, endRadius: d * 0.62))
                Circle().strokeBorder(.black.opacity(0.5), lineWidth: max(1, d * 0.051))
                Circle().strokeBorder(LinearGradient(colors: [.white.opacity(0.88), ink.rim.opacity(0.25), ink.rim.opacity(0.78)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: max(1, d * 0.027))
                Ellipse().fill(LinearGradient(colors: [.white.opacity(0.98), .white.opacity(0.1)], startPoint: .top, endPoint: .bottom))
                    .opacity(0.43).frame(width: d * 0.66, height: d * 0.22)
                    .offset(y: -d * 0.231)
                Circle().trim(from: 0.55, to: 0.76)
                    .stroke(.white.opacity(0.76), style: StrokeStyle(lineWidth: max(1, d * 0.032), lineCap: .round))
                    .padding(d * 0.075)
                Circle().trim(from: 0.08, to: 0.26)
                    .stroke(ink.rim.opacity(0.61), style: StrokeStyle(lineWidth: max(1, d * 0.025), lineCap: .round))
                    .padding(d * 0.13)
                if ink == .star {
                    Image(systemName: "star.fill").font(.system(size: d * 0.51, weight: .black))
                        .foregroundStyle(LinearGradient(colors: [.white, rgb(0xffeb9b), rgb(0xffaa12)], startPoint: .top, endPoint: .bottom))
                        .shadow(color: rgb(0x663503), radius: 2, y: 2)
                } else if ink == .sack {
                    Image(systemName: "bag.fill")
                        .font(.system(size: d * 0.48, weight: .bold))
                        .foregroundStyle(rgb(0xffe0ac))
                        .shadow(color: .black, radius: 2, y: 1)
                        .overlay(alignment: .bottomTrailing) {
                            Image(systemName: "arrow.down").font(.system(size: d * 0.14, weight: .black))
                                .foregroundStyle(backdrop).offset(x: -d * 0.09, y: -d * 0.07)
                        }
                } else if ink == .monster {
                    VStack(spacing: d * 0.07) {
                        HStack(spacing: d * 0.09) {
                            ForEach(0..<2, id: \.self) { _ in
                                Circle().fill(.white).frame(width: d * 0.15, height: d * 0.15)
                                    .overlay { Circle().fill(backdrop).frame(width: d * 0.073, height: d * 0.073).offset(x: d * 0.02, y: d * 0.018) }
                            }
                        }
                        Image(systemName: "star.fill").font(.system(size: d * 0.19, weight: .black)).foregroundStyle(gold)
                    }
                } else {
                    Text(ink.symbol).font(.system(size: d * 0.32, weight: .black, design: .rounded))
                        .foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.72), radius: 1.5, y: 1.2)
                }
            }
            .frame(width: d, height: d)
            .shadow(color: ink.rim.opacity(ink == .star || ink.hazard ? 0.64 : 0.22), radius: ink == .star || ink.hazard ? 10 : 5, y: 2)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }.padding(4)
    }
    private func score(_ label: String, _ value: Int, _ tint: Color) -> some View {
        HStack(spacing: 9) {
            Capsule().fill(tint).frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 1) {
                Text(label).foregroundStyle(tint).font(.caption2.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.75)
                Text("\(value)").font(.system(.title2, design: .rounded).weight(.black)).monospacedDigit()
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
        .padding(10).background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 15))
        .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(tint.opacity(0.18), lineWidth: 1) }
    }
    private var arena: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
            HStack {
                Button { game.menuSound(); game.home() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold))
                        .frame(width: 42, height: 42).background(.white.opacity(0.07), in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Menü")
                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.name).font(.subheadline.weight(.bold)).lineLimit(1)
                    Text("LEVEL \(game.board.level) / \(Match.levels)").font(.caption2.monospaced().bold()).foregroundStyle(mint)
                }
                Spacer()
                Text(clock).font(.system(.headline, design: .monospaced).bold()).monospacedDigit().frame(minWidth: 53)
                    .accessibilityLabel("Restzeit " + clock)
                if game.board.phase == "play" || game.board.phase == "fade" { pauseControl }
                soundControl
            }
            HStack {
                score(game.side == .red ? "▲ ROT · DU" : "▲ ROT", game.board.red, crimson)
                score(game.isSolo ? "◆ COMPUTER" : game.side == .blue ? "◆ BLAU · DU" : "◆ BLAU", game.board.blue, ice)
            }
            if game.board.phase != "fade" {
                HStack {
                    Text("LEVELZIEL: 50 %").foregroundStyle(.white)
                    Spacer()
                    Text("Du: \(game.board.earned(by: game.side)) / \(game.board.possible(for: game.side))  ·  \(game.board.percent(for: game.side)) %")
                        .foregroundStyle(game.board.reached(by: game.side) ? mint : gold)
                    if !game.isSolo {
                        Text("Gegner: \(game.board.percent(for: game.side.enemy)) %").foregroundStyle(ice)
                    }
                }.font(.caption2.monospaced().bold()).lineLimit(1).minimumScaleFactor(0.72)
                    .accessibilityIdentifier("level-progress")
            }
            ProgressView(value: Double(game.board.level - 1) * Match.duration + Match.duration - Double(game.board.seconds), total: Match.duration * Double(Match.levels)).tint(mint).accessibilityLabel("Kampagnenfortschritt")
            }.padding(8)
                .background(backdrop.opacity(0.91), in: RoundedRectangle(cornerRadius: 12))
            if game.board.phase == "retry" {
                VStack(alignment: .leading, spacing: 14) {
                    Spacer()
                    Text("LEVEL \(game.board.level) · ZIEL VERFEHLT")
                        .font(.caption.monospaced().bold()).foregroundStyle(gold)
                    Text("Noch eine Chance").font(.largeTitle.bold())
                    Text("Du hast \(game.board.earned(by: game.side)) von \(game.board.possible(for: game.side)) möglichen Punkten geholt. Für 50 % brauchst du hier \(game.board.required(for: game.side)).")
                        .font(.subheadline)
                    if game.isGuest { Text("Rot startet den nächsten Versuch.").foregroundStyle(.secondary) }
                    else { action("Level wiederholen", icon: "arrow.counterclockwise", prominent: true, game.retryLevel) }
                    Text("Frühere Level bleiben. Die Punkte dieses Versuchs werden zurückgesetzt.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Spacer()
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    .background(backdrop.opacity(0.92), in: RoundedRectangle(cornerRadius: 12))
            } else if game.board.phase == "done" {
                VStack(alignment: .leading, spacing: 18) {
                    Spacer()
                    Text("DUELL BEENDET").font(.caption.monospaced().bold()).foregroundStyle(mint)
                    Text(game.board.red == game.board.blue ? "Unentschieden!" : (game.board.red > game.board.blue ? "Rot gewinnt!" : game.isSolo ? "Computer gewinnt!" : "Dunkelblau gewinnt!"))
                        .font(.system(.largeTitle, design: .rounded).weight(.black))
                    if game.isGuest { Text("Warte auf die Revanche von Rot.").foregroundStyle(.secondary) }
                    else { action("Revanche", icon: "arrow.counterclockwise", prominent: true, game.replay) }
                    action("Rangliste", icon: "trophy.fill", prominent: false) {
                        rankingSolo = game.isSolo; showingRanking = true
                    }
                    Spacer()
                }.frame(maxWidth: .infinity, alignment: .leading).padding()
                    .background(backdrop.opacity(0.91), in: RoundedRectangle(cornerRadius: 12))
            } else {
                GeometryReader { geo in
                    let size = min(geo.size.width / 5, geo.size.height / 7)
                    let w = size * 5, h = size * 7
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 12).fill(rgb(0xfffbef).opacity(0.16))
                            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(backdrop.opacity(0.58), lineWidth: 1.5) }
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.67), lineWidth: 1).padding(5) }
                            .allowsHitTesting(false)
                        if let school = game.school, game.board.phase == "play", !reduceMotion {
                            FishSchool(school: school).frame(width: w, height: h)
                                .clipShape(RoundedRectangle(cornerRadius: 18))
                        }
                        if let crossing = game.crossing, game.board.phase == "play", !reduceMotion {
                            WanderingVisitor(crossing: crossing).frame(width: w, height: h)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        ForEach(0..<(Match.rows * Match.columns), id: \.self) { cell in
                            Rectangle().fill(backdrop.opacity(0.21)).frame(width: 3, height: 3)
                                .allowsHitTesting(false).accessibilityHidden(true)
                                .position(x: (CGFloat(cell % 5) + 0.5) * size, y: (CGFloat(cell / 5) + 0.5) * size)
                        }
                        ForEach(game.board.targets.filter { dot in !game.bursts.contains(where: { $0.id == dot.id }) }) { target in
                            Button { game.tap(target.id) } label: { token(target.ink).contentShape(Circle()) }
                                .buttonStyle(DotButton())
                                .frame(width: size * 0.86, height: size * 0.86)
                                .position(x: (CGFloat(target.cell % 5) + 0.5) * size, y: (CGFloat(target.cell / 5) + 0.5) * size)
                                .accessibilityLabel(target.ink.title)
                                .accessibilityIdentifier("dot-" + target.ink.rawValue)
                        }
                        ForEach(game.bursts) { burst in
                            BurstView(burst: burst, size: size)
                                .position(x: (CGFloat(burst.target.cell % 5) + 0.5) * size, y: (CGFloat(burst.target.cell / 5) + 0.5) * size)
                        }
                        if game.board.phase == "fade" {
                            VStack(spacing: 8) {
                                Text("LEVEL \(game.board.level)").font(.caption.monospaced().bold()).foregroundStyle(mint)
                                Text(theme.name).font(.system(.title, design: .rounded).weight(.black))
                            }.padding(15)
                                .background(backdrop.opacity(0.91), in: RoundedRectangle(cornerRadius: 12))
                                .frame(width: w, height: h)
                                .transition(.opacity)
                                .allowsHitTesting(false)
                        }
                        if game.board.paused {
                            RoundedRectangle(cornerRadius: 18).fill(backdrop.opacity(0.90))
                            VStack(spacing: 12) {
                                Image(systemName: "pause.circle.fill").font(.largeTitle).foregroundStyle(mint)
                                Text("Pause").font(.largeTitle.bold())
                                if !game.isSolo { Text("Für beide Geräte pausiert").font(.footnote).foregroundStyle(.secondary) }
                                Button("Fortsetzen") { game.togglePause() }.buttonStyle(.borderedProminent).tint(mint).foregroundStyle(backdrop)
                            }.frame(width: w, height: h)
                        }
                    }.frame(width: w, height: h)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.36), value: game.board.phase)
                        .position(x: geo.size.width / 2, y: geo.size.height / 2)
                }
                HStack {
                    Text("Tippe \(game.side.enemy.title)  +1").foregroundStyle(mint)
                    Spacer()
                    if game.feedback.isEmpty {
                        Text("★ +20").foregroundStyle(gold)
                        Text("× −1").foregroundStyle(.white.opacity(0.7))
                    } else {
                        Text(game.feedback).foregroundStyle(game.feedback == "+20" ? gold : game.feedback == "+1" ? mint : crimson)
                    }
                }.font(.footnote.monospaced().bold())
                    .padding(8).background(backdrop.opacity(0.91), in: RoundedRectangle(cornerRadius: 8))
                if let hazard = game.board.targets.first(where: { $0.ink.hazard }) {
                    Label(hazard.ink == .monster ? "Sternenmonster! Tippen und Sterne retten" : "Diebessack! Tippen und Kugeln retten", systemImage: "exclamationmark.circle.fill")
                        .font(.caption.weight(.bold)).lineLimit(1).minimumScaleFactor(0.64)
                        .foregroundStyle(hazard.ink.rim).frame(maxWidth: .infinity).frame(height: 21)
                        .background(backdrop.opacity(0.90), in: RoundedRectangle(cornerRadius: 7))
                } else { Color.clear.frame(height: 21).accessibilityHidden(true) }
            }
        }.frame(maxWidth: 540).frame(maxWidth: .infinity)
    }
}
