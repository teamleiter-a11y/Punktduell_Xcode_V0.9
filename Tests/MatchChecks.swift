import Foundation
@main struct Tests {
    static func main() throws {
        var round = Match()
        round.begin(100, firstStarDelay: 10)
        assert(round.board.seconds == 60 && round.board.targets.count == 3)
        assert(round.board.possibleRed == 1 && round.board.possibleBlue == 1)
        let blue = round.board.targets.first { $0.ink == .blue }!
        let red = round.board.targets.first { $0.ink == .red }!
        let black = round.board.targets.first { $0.ink == .black }!
        assert(round.tap(red.id, by: .red, now: 100.2) == 0)
        assert(round.tap(blue.id, by: .red, now: 100.2) == 1)
        assert(round.tap(blue.id, by: .red, now: 100.2) == 0)
        assert(round.tap(black.id, by: .red, now: 100.2) == -1)
        assert(round.board.levelRed == 0 && round.board.possibleRed == 1)
        assert(round.tap(red.id, by: .blue, now: 100.2) == 1)
        round.tick(110)
        let star = round.board.targets.first { $0.ink == .star }!
        assert(round.board.possibleRed == 22 && round.board.possibleBlue == 22)
        assert(round.tap(star.id, by: .red, now: 110.2) == 20)
        assert(round.tap(star.id, by: .blue, now: 110.2) == 0)
        assert(round.board.required(for: .red) == 11 && round.board.reached(by: .red))
        let wire = try JSONDecoder().decode(Packet.self, from: JSONEncoder().encode(Packet(board: round.board)))
        assert(wire.board == round.board)
        assert(round.tap(round.board.targets.first { $0.ink == .blue }!.id, by: .red, now: 160) == 0)

        func catchColors(_ match: inout Match, at t: Double, for player: Ink, stars: Bool = true) {
            for target in match.board.targets where target.ink == player.enemy || (stars && target.ink == .star) {
                _ = match.tap(target.id, by: player, now: t)
            }
        }
        var boundary = Match()
        boundary.begin(0, firstStarDelay: 100)
        catchColors(&boundary, at: 0, for: .red)
        boundary.tick(2.49)
        assert(boundary.board.earned(by: .red) == 1 && boundary.board.possible(for: .red) == 2)
        assert(boundary.board.percent(for: .red) == 50 && boundary.board.reached(by: .red))
        boundary.tick(59.95)
        assert(boundary.board.seconds == 1 && boundary.board.phase == "play")
        boundary.tick(60)
        assert(boundary.board.phase == "fade" && boundary.board.level == 2)
        boundary.tick(60.9)
        assert(boundary.board.phase == "fade")
        boundary.tick(61.25)
        assert(boundary.board.phase == "play" && boundary.board.seconds == 60 && boundary.board.levelRed == 0)
        catchColors(&boundary, at: 61.25, for: .red)
        boundary.tick(64)
        boundary.tick(67)
        assert(boundary.board.possibleRed == 3 && boundary.board.required(for: .red) == 2)
        boundary.tick(121.25)
        assert(boundary.board.phase == "retry" && boundary.board.level == 2 && boundary.board.levelRed == 1)
        boundary.retry(123)
        assert(boundary.board.phase == "play" && boundary.board.level == 2)
        assert(boundary.board.red == 1 && boundary.board.levelRed == 0 && boundary.board.possibleRed == 1)

        for dual in [false, true] {
            var contest = Match()
            contest.begin(0, dual: dual, firstStarDelay: 100)
            catchColors(&contest, at: 0, for: .blue)
            contest.tick(60)
            assert(contest.board.phase == (dual ? "fade" : "retry"))
        }

        var campaign = Match()
        campaign.begin(10)
        var t = 10.0
        let id = campaign.board.matchID
        for level in 1...30 {
            assert(campaign.board.level == level && campaign.board.seconds == 60)
            if level > 1 {
                assert(Match.interval(level) < Match.interval(level - 1))
                assert(Match.lifespan(level) < Match.lifespan(level - 1))
            }
            catchColors(&campaign, at: t, for: .red)
            for step in 1...239 {
                let now = t + 0.25 * Double(step)
                campaign.tick(now)
                assert(campaign.board.phase == "play")
                assert(Set(campaign.board.targets.map(\.cell)).count == campaign.board.targets.count)
                catchColors(&campaign, at: now, for: .red)
            }
            assert(campaign.board.reached(by: .red))
            campaign.tick(t + 60)
            if level < 30 {
                assert(campaign.board.phase == "fade" && campaign.board.level == level + 1)
                t += 60 + Match.interlude
                campaign.tick(t)
            }
        }
        assert(campaign.board.phase == "done" && campaign.board.level == 30 && campaign.board.seconds == 0)
        assert(campaign.board.targets.isEmpty && campaign.board.red > 4000 && campaign.board.matchID == id)
        assert(Match.quota(30) == 8)

        var sightings = Match()
        sightings.begin(0, firstStarDelay: 100)
        sightings.tick(9.99)
        assert(sightings.board.visitor == nil)
        sightings.tick(10)
        assert(sightings.board.visitor?.kind == .shootingStar)
        let first = sightings.board.visitor!
        sightings.tick(36)
        assert(sightings.board.visitor?.kind == .ladybug && sightings.board.visitor?.ordinal == first.ordinal + 1)
        assert(sightings.board.red == 0 && sightings.board.blue == 0)
        assert(sightings.board.targets.count >= 3)

        var pause = Match()
        pause.begin(0, firstStarDelay: 15)
        pause.setPaused(true, now: 0.2)
        let frozen = pause.board
        pause.tick(80)
        assert(pause.board == frozen)
        pause.setPaused(false, now: 80)
        assert(pause.board.seconds == 60 && !pause.board.paused)
        pause.tick(89.79)
        assert(pause.board.visitor == nil)
        pause.tick(89.81)
        assert(pause.board.visitor?.kind == .shootingStar)
        pause.tick(94.81)
        assert(pause.board.targets.contains { $0.ink == .star })

        var sackLevel = Match()
        sackLevel.begin(0, firstStarDelay: 100, startLevel: 3)
        sackLevel.tick(Match.firstSack)
        let sack = sackLevel.board.targets.first { $0.ink == .sack }!
        sackLevel.tick(sack.expires - 0.12)
        sackLevel.tick(sack.expires)
        assert(sackLevel.board.theft?.hazard.id == sack.id)
        for level in [4, 8] {
            var boss = Match()
            boss.begin(0, firstStarDelay: 100, startLevel: level)
            boss.tick(Match.monsterTime)
            let monster = boss.board.targets.first { $0.ink == .monster }!
            let rescue = boss.board.targets.first { $0.ink == .star }!
            assert(boss.board.possibleRed >= 21)
            var defense = boss
            _ = defense.tap(monster.id, by: .red, now: monster.expires - 1)
            defense.tick(monster.expires)
            assert(defense.board.theft == nil && defense.tap(rescue.id, by: .red, now: monster.expires + 0.1) == 20)
            boss.tick(monster.expires)
            assert(boss.board.theft?.victims.map(\.id) == [rescue.id])
        }
        for level in [5, 7] {
            var fish = Match(); fish.begin(0, startLevel: level)
            fish.tick(Match.firstFish)
            assert(fish.board.fishPass == 1)
        }

        var ranks = Ranking()
        for i in 0..<12 { ranks.record(RankEntry(id: UUID(), solo: true, score: i, opponent: 0, date: Date())) }
        let item = RankEntry(id: UUID(), solo: false, score: 20, opponent: 3, date: Date())
        ranks.record(item); ranks.record(item)
        assert(ranks.top(solo: true).map(\.score) == Array((2...11).reversed()))
        assert(ranks.top(solo: false) == [item])
        print("PASS: 30 × 60 s, exact 50%, odd rounding, retry without farming, Solo/WLAN thresholds, final, score and bonus accounting, stars/visitors/hazards/fish, pause, packets and ranking")
    }
}
