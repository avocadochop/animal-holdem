//
//  AnimalHoldem.swift  —  ANIMAL Hold'em
//
//  iPhone用 テキサスホールデム(1ファイル完結 / 外部素材なし / iOS 16以上)
//
//  ■ 入れ方
//    README.md を参照(Macがなくても、GitHub が作ったアプリを Windows から iPhone に入れられます)。
//    Mac がある場合は、Xcode の新規 iOS App の「〇〇App.swift」をこの中身に置き換えても動きます。
//
//  ■ 友達との対戦
//    同じ Wi-Fi、または誰かの「インターネット共有(テザリング)」に全員がつながった状態で、
//    1人が「部屋を作る」→ 表示された7文字のコードを友達が「部屋に入る」で入力します。
//    初回だけ「ローカルネットワーク」の許可を求められるので「許可」を選んでください。
//

import SwiftUI
import Combine
import UIKit
import SceneKit
import Network
import AVFoundation

// MARK: - 1. カードと役判定

nonisolated enum Suit: Int, Codable, CaseIterable, Sendable {
    case spade = 0, heart, diamond, club
    var symbol: String { ["♠", "♥", "♦", "♣"][rawValue] }
    var isRed: Bool { self == .heart || self == .diamond }
}

nonisolated struct Card: Hashable, Codable, Sendable {
    let rank: Int   // 2...14 (14 = A)
    let suit: Suit

    var rankLabel: String {
        switch rank {
        case 14: return "A"
        case 13: return "K"
        case 12: return "Q"
        case 11: return "J"
        default: return "\(rank)"
        }
    }

    static let fullDeck: [Card] = Suit.allCases.flatMap { s in (2...14).map { Card(rank: $0, suit: s) } }
}

nonisolated enum HandRank {
    static let names = ["ハイカード", "ワンペア", "ツーペア", "スリーカード", "ストレート",
                        "フラッシュ", "フルハウス", "フォーカード", "ストレートフラッシュ", "ロイヤルフラッシュ"]

    /// 5〜7枚(それ未満でも可)のカードの強さ。大きいほど強い。
    /// 上位4bit = 役カテゴリ、以下4bit×5 = キッカー。
    static func score(_ cards: [Card]) -> Int {
        var s0 = 0, s1 = 0, s2 = 0, s3 = 0
        for c in cards {
            let bit = 1 << c.rank
            switch c.suit {
            case .spade: s0 |= bit
            case .heart: s1 |= bit
            case .diamond: s2 |= bit
            case .club: s3 |= bit
            }
        }
        return score(s0, s1, s2, s3)
    }

    static func score(_ s0: Int, _ s1: Int, _ s2: Int, _ s3: Int) -> Int {
        let any = s0 | s1 | s2 | s3
        var flush = 0
        if s0.nonzeroBitCount >= 5 { flush = s0 }
        else if s1.nonzeroBitCount >= 5 { flush = s1 }
        else if s2.nonzeroBitCount >= 5 { flush = s2 }
        else if s3.nonzeroBitCount >= 5 { flush = s3 }

        if flush != 0 {
            let sf = straightHigh(flush)
            if sf > 0 { return pack(8, sf, 0, 0, 0, 0) }
        }
        let four = s0 & s1 & s2 & s3
        if four != 0 {
            let q = top(four)
            return pack(7, q, top(any & ~(1 << q)), 0, 0, 0)
        }
        let three = (s0 & s1 & s2) | (s0 & s1 & s3) | (s0 & s2 & s3) | (s1 & s2 & s3)
        let two = (s0 & s1) | (s0 & s2) | (s0 & s3) | (s1 & s2) | (s1 & s3) | (s2 & s3)
        if three != 0 {
            let t = top(three)
            let rest = two & ~(1 << t)
            if rest != 0 { return pack(6, t, top(rest), 0, 0, 0) }
        }
        if flush != 0 { return packTop(5, flush, 5) }
        let st = straightHigh(any)
        if st > 0 { return pack(4, st, 0, 0, 0, 0) }
        if three != 0 {
            let t = top(three)
            let r = any & ~(1 << t)
            let k1 = top(r)
            return pack(3, t, k1, top(r & ~(1 << k1)), 0, 0)
        }
        if two != 0 {
            let p1 = top(two)
            let rest = two & ~(1 << p1)
            if rest != 0 {
                let p2 = top(rest)
                return pack(2, p1, p2, top(any & ~(1 << p1) & ~(1 << p2)), 0, 0)
            }
            let r = any & ~(1 << p1)
            let k1 = top(r)
            let r2 = r & ~(1 << k1)
            let k2 = top(r2)
            return pack(1, p1, k1, k2, top(r2 & ~(1 << k2)), 0)
        }
        return packTop(0, any, 5)
    }

    static func category(_ score: Int) -> Int { score >> 20 }

    static func name(_ score: Int) -> String {
        let cat = category(score)
        if cat == 8 && (score >> 16) & 15 == 14 { return names[9] }
        return names[min(cat, 8)]
    }

    /// 7枚から最強の5枚を選ぶ(勝ち札のハイライト用)
    static func bestFive(_ cards: [Card]) -> [Card] {
        guard cards.count > 5 else { return cards }
        var best: [Card] = [], bestScore = -1
        let n = cards.count
        for mask in 0..<(1 << n) where mask.nonzeroBitCount == 5 {
            let pick = (0..<n).filter { mask & (1 << $0) != 0 }.map { cards[$0] }
            let s = score(pick)
            if s > bestScore { bestScore = s; best = pick }
        }
        return best
    }

    private static func top(_ m: Int) -> Int { m == 0 ? 0 : Int.bitWidth - 1 - m.leadingZeroBitCount }

    private static func straightHigh(_ mask: Int) -> Int {
        var m = mask
        if m & (1 << 14) != 0 { m |= 2 }            // A を 1 としても扱う
        let run = m & (m << 1) & (m << 2) & (m << 3) & (m << 4)
        return top(run)
    }

    private static func pack(_ c: Int, _ a: Int, _ b: Int, _ d: Int, _ e: Int, _ f: Int) -> Int {
        (c << 20) | (a << 16) | (b << 12) | (d << 8) | (e << 4) | f
    }

    private static func packTop(_ c: Int, _ mask: Int, _ count: Int) -> Int {
        var m = mask, out = c
        for _ in 0..<count {
            let t = top(m)
            out = (out << 4) | t
            if t > 0 { m &= ~(1 << t) }
        }
        return out
    }
}

// MARK: - 2. ゲームエンジン(ルール)

nonisolated enum Street: Int, Codable, Sendable {
    case preflop = 0, flop, turn, river, showdown
    var title: String { ["プリフロップ", "フロップ", "ターン", "リバー", "ショーダウン"][rawValue] }
}

nonisolated enum PlayerAction: Codable, Equatable, Sendable {
    case fold
    case check
    case call
    /// そのストリートの合計ベット額を `to` にする
    case raise(to: Int)
}

nonisolated struct LegalActions: Codable, Equatable, Sendable {
    var toCall = 0              // コールに必要な追加額(持ちチップで上限)
    var canCheck = false
    var canRaise = false
    var minRaiseTo = 0          // レイズ後の合計(最小)
    var maxRaiseTo = 0          // オールイン時の合計
    var currentBet = 0
}

nonisolated struct EngineSeat: Codable, Sendable {
    var chips: Int
    var bet = 0                 // 現ストリートのベット
    var committed = 0           // ハンド通算
    var folded = false
    var allIn = false
    var out = false             // 脱落
    var hole: [Card] = []
    var acted = false
    var levelWhenActed = 0

    var inHand: Bool { !out && !folded && !hole.isEmpty }
    var canAct: Bool { inHand && !allIn }
}

nonisolated struct PotShare: Codable, Equatable, Sendable {
    var amount: Int
    var winners: [Int]
    var shares: [Int]           // winners と同順
    var isRefund: Bool
}

/// テキサスホールデム(ノーリミット)のルールだけを担当する純粋なロジック。
nonisolated struct HoldemEngine: Sendable {
    private(set) var seats: [EngineSeat]
    private(set) var board: [Card] = []
    private(set) var street: Street = .preflop
    private(set) var dealer: Int
    private(set) var toAct: Int?
    private(set) var currentBet = 0
    private(set) var minRaise = 0
    private(set) var smallBlind = 0
    private(set) var bigBlind = 0
    private(set) var sbSeat = 0
    private(set) var bbSeat = 0
    private var deck: [Card] = []

    init(chips: [Int], firstDealer: Int = 0) {
        seats = chips.map { EngineSeat(chips: $0, out: $0 <= 0) }
        dealer = firstDealer
    }

    var aliveSeats: [Int] { seats.indices.filter { !seats[$0].out } }
    var contenders: [Int] { seats.indices.filter { seats[$0].inHand } }
    var potTotal: Int { seats.reduce(0) { $0 + $1.committed } }
    var isHandDecided: Bool { contenders.count <= 1 }

    private func next(after i: Int, where ok: (EngineSeat) -> Bool) -> Int? {
        for k in 1...seats.count {
            let j = (i + k) % seats.count
            if ok(seats[j]) { return j }
        }
        return nil
    }

    // MARK: ハンド開始

    mutating func startHand(small: Int, big: Int, deck newDeck: [Card], moveButton: Bool) {
        for i in seats.indices {
            let c = seats[i].chips
            seats[i] = EngineSeat(chips: c, out: c <= 0)
        }
        board = []
        street = .preflop
        deck = newDeck
        smallBlind = small
        bigBlind = big
        if moveButton || seats[dealer].out {
            dealer = next(after: dealer) { !$0.out } ?? dealer
        }
        let headsUp = aliveSeats.count == 2
        sbSeat = headsUp ? dealer : (next(after: dealer) { !$0.out } ?? dealer)
        bbSeat = next(after: sbSeat) { !$0.out } ?? sbSeat

        for _ in 0..<2 {
            for k in 1...seats.count {
                let j = (dealer + k) % seats.count
                if !seats[j].out { seats[j].hole.append(deck.removeLast()) }
            }
        }
        put(small, from: sbSeat)
        put(big, from: bbSeat)
        currentBet = big
        minRaise = big
        toAct = nil
        seekNextActor(from: bbSeat)
    }

    private mutating func put(_ amount: Int, from i: Int) {
        let a = min(amount, seats[i].chips)
        seats[i].chips -= a
        seats[i].bet += a
        seats[i].committed += a
        if seats[i].chips == 0 { seats[i].allIn = true }
    }

    private func needsAction(_ s: EngineSeat) -> Bool {
        s.canAct && (!s.acted || s.bet < currentBet)
    }

    private mutating func seekNextActor(from i: Int) {
        toAct = nil
        guard contenders.count > 1 else { return }
        // 残り1人だけが行動可能で、払う額もなければベットは不要
        let able = seats.indices.filter { seats[$0].canAct }
        if able.count == 1, seats[able[0]].bet >= maxOtherBet(than: able[0]) { return }
        if able.isEmpty { return }
        toAct = next(after: i, where: needsAction)
    }

    private func maxOtherBet(than i: Int) -> Int {
        seats.indices.filter { $0 != i && seats[$0].inHand }.map { seats[$0].bet }.max() ?? 0
    }

    // MARK: アクション

    func legal(for i: Int) -> LegalActions {
        let s = seats[i]
        var l = LegalActions()
        l.currentBet = currentBet
        l.toCall = min(max(0, currentBet - s.bet), s.chips)
        l.canCheck = s.bet >= currentBet
        l.maxRaiseTo = s.bet + s.chips
        // 不完全なオールインレイズでは、行動済みの人にレイズ権は戻らない
        let reopened = !s.acted || currentBet - s.levelWhenActed >= minRaise
        let othersCanRespond = seats.indices.contains { $0 != i && seats[$0].canAct }
        l.canRaise = reopened && l.maxRaiseTo > currentBet && othersCanRespond
        l.minRaiseTo = min(currentBet + minRaise, l.maxRaiseTo)
        return l
    }

    /// 適用された(=正規化された)アクションを返す
    @discardableResult
    mutating func apply(_ action: PlayerAction) -> PlayerAction {
        guard let i = toAct else { return .check }
        let l = legal(for: i)
        var done = action
        switch action {
        case .fold:
            if l.canCheck { done = .check } else { seats[i].folded = true }
        case .check:
            if !l.canCheck { seats[i].folded = true; done = .fold }
        case .call:
            if l.canCheck { done = .check } else { put(currentBet - seats[i].bet, from: i) }
        case .raise(let to):
            if !l.canRaise {
                if l.canCheck { done = .check } else { put(currentBet - seats[i].bet, from: i); done = .call }
            } else {
                let target = max(l.minRaiseTo, min(to, l.maxRaiseTo))
                let step = target - currentBet
                put(target - seats[i].bet, from: i)
                if step >= minRaise { minRaise = step }
                currentBet = target
                done = .raise(to: target)
            }
        }
        seats[i].acted = true
        seats[i].levelWhenActed = currentBet
        seekNextActor(from: i)
        return done
    }

    // MARK: ストリート進行

    /// ベットラウンド終了後に呼ぶ。次のカードを開いて新しい札を返す。
    mutating func advanceStreet() -> [Card] {
        guard street.rawValue < Street.river.rawValue, let nextStreet = Street(rawValue: street.rawValue + 1) else {
            street = .showdown
            return []
        }
        for i in seats.indices {
            seats[i].bet = 0
            seats[i].acted = false
            seats[i].levelWhenActed = 0
        }
        currentBet = 0
        minRaise = bigBlind
        street = nextStreet
        _ = deck.removeLast()   // バーンカード
        let count = nextStreet == .flop ? 3 : 1
        let new = (0..<count).map { _ in deck.removeLast() }
        board += new
        seekNextActor(from: dealer)
        return new
    }

    // MARK: 精算

    func potLayers() -> [(amount: Int, eligible: [Int], contributors: Int)] {
        let levels = Set(seats.map(\.committed)).filter { $0 > 0 }.sorted()
        var out: [(amount: Int, eligible: [Int], contributors: Int)] = []
        var prev = 0
        for lv in levels {
            let payers = seats.indices.filter { seats[$0].committed >= lv }
            let amount = (lv - prev) * payers.count
            let eligible = payers.filter { seats[$0].inHand }
            prev = lv
            if eligible.isEmpty {
                if out.isEmpty { out.append((amount, contenders, payers.count)) } else { out[out.count - 1].amount += amount }
            } else if let last = out.last, last.eligible == eligible {
                out[out.count - 1].amount += amount
            } else {
                out.append((amount, eligible, payers.count))
            }
        }
        return out
    }

    /// ポットを分配してチップを加算する
    mutating func settle() -> [PotShare] {
        var result: [PotShare] = []
        for pot in potLayers() {
            var winners = pot.eligible
            if winners.count > 1 {
                let scores = winners.map { HandRank.score(seats[$0].hole + board) }
                let best = scores.max() ?? 0
                winners = zip(winners, scores).filter { $0.1 == best }.map { $0.0 }
            }
            guard !winners.isEmpty else { continue }
            // 端数チップはボタンの左隣から順に
            winners.sort { ($0 - dealer - 1 + seats.count) % seats.count < ($1 - dealer - 1 + seats.count) % seats.count }
            let base = pot.amount / winners.count
            let odd = pot.amount % winners.count
            let shares = winners.indices.map { base + ($0 < odd ? 1 : 0) }
            for (w, a) in zip(winners, shares) { seats[w].chips += a }
            result.append(PotShare(amount: pot.amount, winners: winners, shares: shares,
                                   isRefund: pot.contributors == 1))
        }
        for i in seats.indices { seats[i].bet = 0; seats[i].committed = 0 }
        toAct = nil
        return result
    }

    mutating func markBusted() -> [Int] {
        let busted = seats.indices.filter { !seats[$0].out && seats[$0].chips == 0 }
        for i in busted { seats[i].out = true }
        return busted
    }

    #if DEBUG
    /// 検証用
    mutating func debugSet(hole: [[Card]], board b: [Card]) {
        for i in seats.indices where i < hole.count { seats[i].hole = hole[i] }
        board = b
    }
    #endif
}

// MARK: - 3. CPUの思考

nonisolated enum CPULevel: Int, Codable, CaseIterable, Sendable {
    case easy = 0, normal, hard
    var title: String { ["やさしい", "ふつう", "つよい"][rawValue] }
}

/// 動物ごとの性格
nonisolated struct Personality: Sendable {
    var tight: Double       // 0=何でも参加 1=堅い
    var aggression: Double  // 0=受け身 1=攻撃的
    var bluff: Double       // ブラフ頻度
}

/// CPUに渡す情報。他人の手札は含まない(イカサマなし)。
nonisolated struct BrainInput: Sendable {
    var hole: [Card]
    var board: [Card]
    var pot: Int
    var legal: LegalActions
    var myBet: Int
    var myChips: Int
    var bigBlind: Int
    var opponents: Int
    var street: Street
    var level: CPULevel
    var person: Personality
}

nonisolated enum CPUBrain {
    /// モンテカルロ法で勝率を見積もる(途中でメインスレッドを譲る)
    static func equity(hole: [Card], board: [Card], opponents: Int, trials: Int) async -> Double {
        guard opponents > 0 else { return 1 }
        var deck = Card.fullDeck.filter { !hole.contains($0) && !board.contains($0) }
        let need = 5 - board.count
        var win = 0.0
        for t in 0..<trials {
            if t % 16 == 15 { await Task.yield() }
            let draw = need + opponents * 2
            for i in 0..<draw { deck.swapAt(i, Int.random(in: i..<deck.count)) }
            let full = board + deck[0..<need]
            let mine = HandRank.score(full + hole)
            var tie = 1.0, lost = false
            for o in 0..<opponents {
                let k = need + o * 2
                let s = HandRank.score(full + deck[k..<(k + 2)])
                if s > mine { lost = true; break }
                if s == mine { tie += 1 }
            }
            if !lost { win += 1 / tie }
        }
        return win / Double(trials)
    }

    /// ベット額を切りのいい数にそろえる
    private static func bet(_ x: BrainInput, to base: Int) -> PlayerAction {
        let l = x.legal, unit = max(1, x.bigBlind / 2)
        var to = max(l.minRaiseTo, base / unit * unit)
        // 残りがわずかになるならオールイン
        if Double(to) > Double(l.maxRaiseTo) * 0.7 { to = l.maxRaiseTo }
        return .raise(to: min(to, l.maxRaiseTo))
    }

    /// 最初の2枚だけの判断。1対1での勝率を手の強さとみなし、人数・レイズ額・性格で参加基準を変える
    private static func preflop(_ x: BrainInput, trials: Int) async -> PlayerAction {
        let l = x.legal, bb = Double(max(1, x.bigBlind))
        let noise = [0.07, 0.025, 0.01][x.level.rawValue]
        let power = await equity(hole: x.hole, board: [], opponents: 1, trials: trials * 2) + Double.random(in: -noise...noise)
        let size = Double(l.currentBet) / bb
        var need = 0.455 + x.person.tight * 0.12 + 0.012 * Double(x.opponents - 1)
        if x.opponents == 1 { need -= 0.06 }
        if size > 1 { need += min(0.17, 0.045 * log2(size)) }
        need -= 0.05 * min(1, Double(x.myBet) / Double(max(1, l.currentBet)))   // ブラインド分は払いやすい
        if x.level == .easy { need -= 0.05 }
        let roll = Double.random(in: 0...1)
        let strong = power > need + 0.075 - x.person.aggression * 0.04
        let bluff = l.currentBet <= x.bigBlind && roll < x.person.bluff * 0.35
        if l.canRaise && (bluff || (strong && roll < 0.35 + x.person.aggression * 0.55 && (size < 10 || power > 0.76))) {
            return bet(x, to: size <= 1 ? Int(bb * Double.random(in: 2.2...3.4)) + x.pot / 6 : Int(Double(l.currentBet) * Double.random(in: 2.4...3.1)))
        }
        if l.canCheck { return .check }
        return power > need ? .call : .fold
    }

    static func decide(_ x: BrainInput) async -> PlayerAction {
        let trials = [60, 160, 320][x.level.rawValue]
        if x.street == .preflop { return await preflop(x, trials: trials) }
        var eq = await equity(hole: x.hole, board: x.board, opponents: x.opponents, trials: trials)
        let noise = [0.16, 0.06, 0.02][x.level.rawValue]
        eq += Double.random(in: -noise...noise)

        let l = x.legal
        let fair = 1.0 / Double(x.opponents + 1)
        let strength = eq / fair                        // 1.0 = 平均的な手
        let potOdds = Double(l.toCall) / Double(max(1, x.pot + l.toCall))
        // 大きなベットには相手の強いレンジを想定して割り引く
        let pressure = x.level == .easy ? 0 : min(0.16, Double(l.toCall) / Double(max(1, x.pot)) * 0.12)
        let effective = eq - pressure
        let roll = Double.random(in: 0...1)
        let aggr = x.person.aggression

        func sized(_ fraction: Double) -> PlayerAction { bet(x, to: l.currentBet + Int(Double(x.pot + l.toCall) * fraction)) }

        if l.canRaise {
            if effective > 0.80 || strength > 2.9 {
                if roll < 0.55 + aggr * 0.4 { return sized(Double.random(in: 0.6...1.1)) }
            } else if strength > 1.75 || effective > 0.62 {
                if roll < 0.25 + aggr * 0.5 && l.toCall <= x.pot { return sized(Double.random(in: 0.35...0.65)) }
            } else if l.canCheck || l.toCall <= x.bigBlind {
                // ブラフ
                let rate = x.person.bluff * (x.level == .easy ? 0.4 : 1.0) / Double(max(1, x.opponents))
                if roll < rate && x.myChips > x.bigBlind * 6 { return sized(Double.random(in: 0.4...0.7)) }
            }
        }
        if l.canCheck { return .check }

        var margin = (x.person.tight - 0.45) * 0.14
        if x.level == .easy { margin -= 0.08 }
        // 自分のスタックの大半がかかるときは慎重に
        if Double(l.toCall) > Double(x.myChips) * 0.5 { margin += 0.05 }
        return effective > potOdds + margin ? .call : .fold
    }
}

// MARK: - 4. 造形エンジン(SDF彫刻 → ポリゴン)
//  外部の3Dモデルを使わず、動物をコードだけで彫刻してメッシュ化する。

typealias V3 = SIMD3<Float>

nonisolated func v3(_ x: Float, _ y: Float, _ z: Float) -> V3 { V3(x, y, z) }
nonisolated func vdot(_ a: V3, _ b: V3) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
nonisolated func vlen(_ a: V3) -> Float { vdot(a, a).squareRoot() }
nonisolated func vnorm(_ a: V3) -> V3 { let l = vlen(a); return l > 1e-8 ? a / l : V3(0, 1, 0) }
nonisolated func vcross(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
nonisolated func clamp01(_ x: Float) -> Float { x < 0 ? 0 : (x > 1 ? 1 : x) }
nonisolated func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = clamp01((x - a) / (b - a)); return t * t * (3 - 2 * t)
}
nonisolated func mixf(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
nonisolated func mixv(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }

/// 再現性のある乱数
nonisolated struct Dice: Sendable {
    var s: UInt32
    init(_ seed: Int) { s = UInt32(truncatingIfNeeded: seed &* 7919 &+ 12345) | 1 }
    mutating func next() -> Float {
        s ^= s << 13; s ^= s >> 17; s ^= s << 5
        return Float(s & 0xFFFFFF) / Float(0x1000000)
    }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * next() }
}

nonisolated enum Noise {
    static func hash(_ x: Int, _ y: Int, _ z: Int = 0) -> Float {
        var h = UInt32(truncatingIfNeeded: x &* 374761393 &+ y &* 668265263 &+ z &* 1274126177)
        h = (h ^ (h >> 13)) &* 1274126177
        h ^= h >> 16
        return Float(h & 0xFFFF) / 65535
    }
    /// period でタイル化できる値ノイズ
    static func value(_ x: Float, _ y: Float, period: Int = 4096, seed: Int = 0) -> Float {
        let fx = x.rounded(.down), fy = y.rounded(.down)
        let tx = x - fx, ty = y - fy
        let ux = tx * tx * (3 - 2 * tx), uy = ty * ty * (3 - 2 * ty)
        func m(_ v: Int) -> Int { let r = v % period; return r < 0 ? r + period : r }
        let x0 = m(Int(fx)), y0 = m(Int(fy)), x1 = m(Int(fx) + 1), y1 = m(Int(fy) + 1)
        let a = hash(x0, y0, seed), b = hash(x1, y0, seed), c = hash(x0, y1, seed), d = hash(x1, y1, seed)
        return mixf(mixf(a, b, ux), mixf(c, d, ux), uy)
    }
    static func fbm(_ x: Float, _ y: Float, octaves: Int, period: Int = 4096, seed: Int = 0) -> Float {
        var sum: Float = 0, amp: Float = 0.5, fx = x, fy = y, p = period
        for o in 0..<octaves {
            sum += amp * value(fx, fy, period: p, seed: seed + o * 17)
            fx *= 2; fy *= 2; amp *= 0.5; p *= 2
        }
        return sum / (1 - amp * 2 + 0.0001) * 1.0
    }
}

/// 粘土のかたまり1個
nonisolated struct Blob: Sendable {
    var isCone = false
    var subtract = false
    var mirror = false
    var tag = 0
    var k: Float = 0.1
    var cx: Float = 0, cy: Float = 0, cz: Float = 0
    var rx: Float = 1, ry: Float = 1, rz: Float = 1
    // 回転(行ベクトル)
    var m00: Float = 1, m01: Float = 0, m02: Float = 0
    var m10: Float = 0, m11: Float = 1, m12: Float = 0
    var m20: Float = 0, m21: Float = 0, m22: Float = 1
    // 円錐用: 終点への相対ベクトル
    var bx: Float = 0, by: Float = 0, bz: Float = 0, bb: Float = 1

    /// 楕円体。rot は度(x, y, z)
    static func ball(_ c: V3, _ r: V3, k: Float = 0.1, rot: V3 = V3(0, 0, 0), mirror: Bool = false,
                     tag: Int = 0, cut: Bool = false) -> Blob {
        var b = Blob()
        b.cx = c.x; b.cy = c.y; b.cz = c.z
        b.rx = r.x; b.ry = r.y; b.rz = r.z
        b.k = k; b.mirror = mirror; b.tag = tag; b.subtract = cut
        if rot.x != 0 || rot.y != 0 || rot.z != 0 {
            let d = Float.pi / 180
            let (sx, cx) = (sin(rot.x * d), cos(rot.x * d))
            let (sy, cy) = (sin(rot.y * d), cos(rot.y * d))
            let (sz, cz) = (sin(rot.z * d), cos(rot.z * d))
            // R = Rz * Ry * Rx の転置
            b.m00 = cz * cy; b.m01 = sz * cy; b.m02 = -sy
            b.m10 = cz * sy * sx - sz * cx; b.m11 = sz * sy * sx + cz * cx; b.m12 = cy * sx
            b.m20 = cz * sy * cx + sz * sx; b.m21 = sz * sy * cx - cz * sx; b.m22 = cy * cx
        }
        return b
    }

    /// 太さの変わる棒
    static func bone(_ a: V3, _ e: V3, _ r1: Float, _ r2: Float, k: Float = 0.1, mirror: Bool = false,
                     tag: Int = 0, cut: Bool = false) -> Blob {
        var b = Blob()
        b.isCone = true
        b.cx = a.x; b.cy = a.y; b.cz = a.z
        b.bx = e.x - a.x; b.by = e.y - a.y; b.bz = e.z - a.z
        b.bb = max(1e-6, b.bx * b.bx + b.by * b.by + b.bz * b.bz)
        b.rx = r1; b.ry = r2
        b.k = k; b.mirror = mirror; b.tag = tag; b.subtract = cut
        return b
    }

    @inline(__always)
    func distance(_ x0: Float, _ y0: Float, _ z0: Float) -> Float {
        let px = (mirror && x0 < 0 ? -x0 : x0) - cx, py = y0 - cy, pz = z0 - cz
        if isCone {
            var h = (px * bx + py * by + pz * bz) / bb
            h = h < 0 ? 0 : (h > 1 ? 1 : h)
            let qx = px - bx * h, qy = py - by * h, qz = pz - bz * h
            return (qx * qx + qy * qy + qz * qz).squareRoot() - (rx + (ry - rx) * h)
        }
        let qx = (m00 * px + m01 * py + m02 * pz) / rx
        let qy = (m10 * px + m11 * py + m12 * pz) / ry
        let qz = (m20 * px + m21 * py + m22 * pz) / rz
        let k0 = (qx * qx + qy * qy + qz * qz).squareRoot()
        if k0 < 1e-5 { return -min(rx, min(ry, rz)) }
        let gx = qx / rx, gy = qy / ry, gz = qz / rz
        let k1 = (gx * gx + gy * gy + gz * gz).squareRoot()
        return k0 * (k0 - 1) / k1
    }
}

nonisolated struct MeshData: Sendable {
    var pos: [Float] = []
    var nrm: [Float] = []
    var uv: [Float] = []
    var col: [Float] = []       // リニアRGBA
    var idx: [UInt32] = []
    var tags: [Int] = []

    var count: Int { pos.count / 3 }
    func p(_ i: Int) -> V3 { V3(pos[i * 3], pos[i * 3 + 1], pos[i * 3 + 2]) }
    func n(_ i: Int) -> V3 { V3(nrm[i * 3], nrm[i * 3 + 1], nrm[i * 3 + 2]) }

    @discardableResult
    mutating func add(_ p: V3, _ n: V3, _ u: Float = 0, _ v: Float = 0) -> UInt32 {
        pos.append(p.x); pos.append(p.y); pos.append(p.z)
        nrm.append(n.x); nrm.append(n.y); nrm.append(n.z)
        uv.append(u); uv.append(v)
        return UInt32(count - 1)
    }
    mutating func quad(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) {
        idx.append(contentsOf: [a, b, c, a, c, d])
    }
    /// 頂点を動かしたあとに法線を作り直す
    mutating func smoothNormals() {
        var sum = [V3](repeating: V3(0, 0, 0), count: count)
        for t in stride(from: 0, to: idx.count, by: 3) {
            let a = Int(idx[t]), b = Int(idx[t + 1]), c = Int(idx[t + 2])
            let f = vcross(p(b) - p(a), p(c) - p(a))
            sum[a] = sum[a] + f; sum[b] = sum[b] + f; sum[c] = sum[c] + f
        }
        for i in 0..<count {
            var k = vnorm(sum[i])
            if vdot(k, n(i)) < 0 { k = k * -1 }
            nrm[i * 3] = k.x; nrm[i * 3 + 1] = k.y; nrm[i * 3 + 2] = k.z
        }
    }
    mutating func append(_ o: MeshData) {
        let base = UInt32(count)
        pos += o.pos; nrm += o.nrm; uv += o.uv; col += o.col
        idx += o.idx.map { $0 + base }
    }
}

nonisolated struct Clay: Sendable {
    var blobs: [Blob]
    init(_ b: [Blob]) { blobs = b }

    func distance(_ x: Float, _ y: Float, _ z: Float) -> Float {
        blobs.withUnsafeBufferPointer { Clay.eval($0, x, y, z) }
    }
    func distance(_ p: V3) -> Float { distance(p.x, p.y, p.z) }

    @inline(__always)
    static func eval(_ b: UnsafeBufferPointer<Blob>, _ x: Float, _ y: Float, _ z: Float) -> Float {
        var d: Float = 1e3
        var i = 0
        let n = b.count
        while i < n {
            let e = b[i].distance(x, y, z)
            let k = b[i].k
            if b[i].subtract {
                let a = -e
                let h = k - (d > a ? d - a : a - d)
                d = (d > a ? d : a) + (h > 0 ? h * h / (4 * k) : 0)
            } else {
                let h = k - (d > e ? d - e : e - d)
                d = (d < e ? d : e) - (h > 0 ? h * h / (4 * k) : 0)
            }
            i += 1
        }
        return d
    }

    func normal(_ p: V3, _ e: Float = 0.01) -> V3 {
        let a = distance(p.x + e, p.y - e, p.z - e)
        let b = distance(p.x - e, p.y - e, p.z + e)
        let c = distance(p.x - e, p.y + e, p.z - e)
        let d = distance(p.x + e, p.y + e, p.z + e)
        return vnorm(V3(a - b - c + d, -a - b + c + d, -a + b - c + d))
    }

    func nearestTag(_ p: V3) -> Int {
        var best: Float = 1e9, t = 0
        for b in blobs where !b.subtract {
            let d = b.distance(p.x, p.y, p.z)
            if d < best { best = d; t = b.tag }
        }
        return t
    }

    /// 点を表面に吸着させる
    func snap(_ q: V3, lift: Float = 0) -> V3 {
        var p = q
        for _ in 0..<4 { p -= normal(p) * distance(p) }
        return p + normal(p) * lift
    }

    /// Surface Nets 法でポリゴン化
    func mesh(min lo: V3, max hi: V3, cell: Float) -> MeshData {
        let nx = Int((hi.x - lo.x) / cell) + 2, ny = Int((hi.y - lo.y) / cell) + 2, nz = Int((hi.z - lo.z) / cell) + 2
        var g = [Float](repeating: 1, count: nx * ny * nz)
        let block = 5
        let half = Float(block) * cell * 0.5
        let reach = half * 1.7320508 * 1.5 + cell
        blobs.withUnsafeBufferPointer { b in
            g.withUnsafeMutableBufferPointer { gp in
                var bz = 0
                while bz < nz {
                    var by = 0
                    while by < ny {
                        var bx = 0
                        while bx < nx {
                            let c = Clay.eval(b, lo.x + Float(bx) * cell + half, lo.y + Float(by) * cell + half, lo.z + Float(bz) * cell + half)
                            let far = c > reach || c < -reach
                            var z = bz
                            while z < bz + block && z < nz {
                                var y = by
                                while y < by + block && y < ny {
                                    var x = bx
                                    var i = x + nx * (y + ny * z)
                                    while x < bx + block && x < nx {
                                        gp[i] = far ? c : Clay.eval(b, lo.x + Float(x) * cell, lo.y + Float(y) * cell, lo.z + Float(z) * cell)
                                        x += 1; i += 1
                                    }
                                    y += 1
                                }
                                z += 1
                            }
                            bx += block
                        }
                        by += block
                    }
                    bz += block
                }
            }
        }
        var out = MeshData()
        var vid = [Int32](repeating: -1, count: nx * ny * nz)
        let sy = nx, sz = nx * ny
        let corner = [0, 1, sy, sy + 1, sz, sz + 1, sz + sy, sz + sy + 1]
        let edges: [(Int, Int)] = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
        for z in 0..<(nz - 1) {
            for y in 0..<(ny - 1) {
                var i = nx * (y + ny * z)
                for x in 0..<(nx - 1) {
                    defer { i += 1 }
                    let first = g[i] < 0
                    if (g[i + 1] < 0) == first && (g[i + sy] < 0) == first && (g[i + sy + 1] < 0) == first
                        && (g[i + sz] < 0) == first && (g[i + sz + 1] < 0) == first
                        && (g[i + sz + sy] < 0) == first && (g[i + sz + sy + 1] < 0) == first { continue }
                    var sx: Float = 0, sY: Float = 0, sZ: Float = 0, cnt: Float = 0
                    for (a, b) in edges {
                        let da = g[i + corner[a]], db = g[i + corner[b]]
                        if (da < 0) == (db < 0) { continue }
                        let t = da / (da - db)
                        let ax = Float(a & 1), ay = Float((a >> 1) & 1), az = Float(a >> 2)
                        let bx = Float(b & 1), by = Float((b >> 1) & 1), bz = Float(b >> 2)
                        sx += ax + (bx - ax) * t; sY += ay + (by - ay) * t; sZ += az + (bz - az) * t
                        cnt += 1
                    }
                    var p = V3(lo.x + (Float(x) + sx / cnt) * cell, lo.y + (Float(y) + sY / cnt) * cell, lo.z + (Float(z) + sZ / cnt) * cell)
                    let n0 = normal(p, cell * 0.5)
                    let d = distance(p)
                    p -= n0 * max(-cell * 0.5, min(cell * 0.5, d))
                    vid[i] = Int32(out.add(p, n0))
                }
            }
        }
        for z in 1..<(nz - 1) {
            for y in 1..<(ny - 1) {
                for x in 1..<(nx - 1) {
                    let i = x + nx * (y + ny * z)
                    let inside = g[i] < 0
                    if inside != (g[i + 1] < 0) {
                        face(&out, vid[i], vid[i - sy], vid[i - sy - sz], vid[i - sz], flip: inside)
                    }
                    if inside != (g[i + sy] < 0) {
                        face(&out, vid[i], vid[i - sz], vid[i - sz - 1], vid[i - 1], flip: inside)
                    }
                    if inside != (g[i + sz] < 0) {
                        face(&out, vid[i], vid[i - 1], vid[i - 1 - sy], vid[i - sy], flip: inside)
                    }
                }
            }
        }
        return out
    }

    private func face(_ m: inout MeshData, _ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, flip: Bool) {
        guard a >= 0, b >= 0, c >= 0, d >= 0 else { return }
        let q = [UInt32(a), UInt32(b), UInt32(c), UInt32(d)]
        // 表裏は法線と突き合わせて決める
        let fa = m.p(Int(a)), fb = m.p(Int(b)), fc = m.p(Int(c))
        let gn = vcross(fb - fa, fc - fa)
        if vdot(gn, m.n(Int(a)) + m.n(Int(c))) >= 0 { m.quad(q[0], q[1], q[2], q[3]) } else { m.quad(q[0], q[3], q[2], q[1]) }
    }
}

nonisolated enum Shape {
    /// 点列に沿ったチューブ
    static func tube(_ pts: [V3], radius: (Float) -> Float, sides: Int = 8) -> MeshData {
        var m = MeshData()
        guard pts.count > 1 else { return m }
        var side = vnorm(vcross(vnorm(pts[1] - pts[0]), abs(vnorm(pts[1] - pts[0]).y) > 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
        for (i, p) in pts.enumerated() {
            let dir = vnorm(pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)])
            side = vnorm(side - dir * vdot(side, dir))
            let up = vcross(dir, side)
            let t = Float(i) / Float(pts.count - 1)
            let r = radius(t)
            for s in 0...sides {
                let a = Float(s) / Float(sides) * 2 * .pi
                let n = side * cos(a) + up * sin(a)
                m.add(p + n * r, n, Float(s) / Float(sides), t)
            }
        }
        let w = UInt32(sides + 1)
        for i in 0..<UInt32(pts.count - 1) {
            for s in 0..<UInt32(sides) { m.quad(i * w + s, i * w + s + 1, (i + 1) * w + s + 1, (i + 1) * w + s) }
        }
        return m
    }

    /// 回転体(下から上への断面)
    static func lathe(_ prof: [(r: Float, y: Float)], sides: Int = 24) -> MeshData {
        var m = MeshData()
        for (i, q) in prof.enumerated() {
            let a = prof[max(0, i - 1)], b = prof[min(prof.count - 1, i + 1)]
            let nr = b.y - a.y, ny = -(b.r - a.r)
            for s in 0...sides {
                let t = Float(s) / Float(sides) * 2 * .pi
                m.add(V3(cos(t) * q.r, q.y, sin(t) * q.r), vnorm(V3(cos(t) * nr, ny, sin(t) * nr)), Float(s) / Float(sides), Float(i) / Float(prof.count - 1))
            }
        }
        let w = UInt32(sides + 1)
        for i in 0..<UInt32(prof.count - 1) {
            for s in 0..<UInt32(sides) { m.quad(i * w + s, (i + 1) * w + s, (i + 1) * w + s + 1, i * w + s + 1) }
        }
        return m
    }

    /// 高さ関数による格子面
    static func sheet(nx: Int, nz: Int, uvScale: Float = 1, _ f: (Float, Float) -> V3) -> MeshData {
        var m = MeshData()
        let e: Float = 0.002
        for j in 0...nz {
            for i in 0...nx {
                let u = Float(i) / Float(nx), v = Float(j) / Float(nz)
                let p = f(u, v)
                let n = vnorm(vcross(f(u, v + e) - f(u, v - e), f(u + e, v) - f(u - e, v)))
                m.add(p, n, u * uvScale, v * uvScale)
            }
        }
        let w = UInt32(nx + 1)
        for j in 0..<UInt32(nz) { for i in 0..<UInt32(nx) { m.quad(j * w + i, (j + 1) * w + i, (j + 1) * w + i + 1, j * w + i + 1) } }
        return m
    }

    /// 虹彩の外周(テクスチャ半径に対する割合)
    static let irisEdge: Float = 0.64

    /// 虹彩が奥まった眼球。上に `cornea` をかぶせると瞳が立体的に見える
    static func iris(_ seg: Int = 28) -> MeshData {
        var m = eyeball(seg)
        let edge = irisEdge * .pi / 2
        for i in 0..<m.count {
            let p = m.p(i), a = acos(max(-1, min(1, p.z)))
            if a >= edge { continue }
            let k = sin(a) / sin(edge)
            let z = cos(edge) + 0.26 * (1 - k * k) + 0.10 * smooth(1, 0.9, k)
            m.pos[i * 3 + 2] = z
            let n = vnorm(V3(p.x * 0.30, p.y * 0.30, 1))
            m.nrm[i * 3] = n.x; m.nrm[i * 3 + 1] = n.y; m.nrm[i * 3 + 2] = n.z
        }
        return m
    }

    /// 透明な角膜。わずかに前へふくらむ
    static func cornea(_ seg: Int = 24) -> MeshData {
        var m = MeshData()
        for j in 0...seg {
            let a = Float(j) / Float(seg) * 1.5
            for i in 0...(seg * 2) {
                let b = Float(i) / Float(seg * 2) * 2 * .pi
                let n = V3(sin(a) * cos(b), sin(a) * sin(b), cos(a))
                m.add(n * (1.005 + 0.035 * smooth(1.1, 0.2, a)), n, 0.5, 0.5)
            }
        }
        let w = UInt32(seg * 2 + 1)
        for j in 0..<UInt32(seg) { for i in 0..<UInt32(seg * 2) { m.quad(j * w + i, (j + 1) * w + i, (j + 1) * w + i + 1, j * w + i + 1) } }
        return m
    }

    /// まぶたの縁の濡れた肉厚
    static func lidRim() -> MeshData {
        let pts = (0...26).map { i -> V3 in let b = (Float(i) / 26 * 2 - 1) * 1.62; return V3(sin(b), 0.0, cos(b)) }
        return tube(pts, radius: { 0.030 + 0.040 * sin($0 * .pi) }, sides: 8)
    }

    /// 前方(+z)から見た平面投影UVを持つ球(眼球用)
    static func eyeball(_ seg: Int = 18) -> MeshData {
        var m = MeshData()
        for j in 0...seg {
            let a = Float(j) / Float(seg) * .pi
            for i in 0...(seg * 2) {
                let b = Float(i) / Float(seg * 2) * 2 * .pi
                let n = V3(sin(a) * cos(b), sin(a) * sin(b), cos(a))
                let r = min(1, a / (.pi / 2)) * 0.5
                m.add(n, n, 0.5 + cos(b) * r, 0.5 - sin(b) * r)
            }
        }
        let w = UInt32(seg * 2 + 1)
        for j in 0..<UInt32(seg) { for i in 0..<UInt32(seg * 2) { m.quad(j * w + i, (j + 1) * w + i, (j + 1) * w + i + 1, j * w + i + 1) } }
        return m
    }

    /// 上半球の殻(まぶた用)
    static func dome(_ seg: Int = 12) -> MeshData {
        var m = MeshData()
        for j in 0...(seg / 2) {
            let a = Float(j) / Float(seg / 2) * .pi / 2
            for i in 0...(seg * 2) {
                let b = Float(i) / Float(seg * 2) * 2 * .pi
                let n = V3(sin(a) * cos(b), cos(a), sin(a) * sin(b))
                m.add(n, n, Float(i) / Float(seg * 2), Float(j) / Float(seg))
            }
        }
        let w = UInt32(seg * 2 + 1)
        for j in 0..<UInt32(seg / 2) { for i in 0..<UInt32(seg * 2) { m.quad(j * w + i, j * w + i + 1, (j + 1) * w + i + 1, (j + 1) * w + i) } }
        return m
    }
}

// MARK: - 5. 動物たち

nonisolated enum Animal: Int, Codable, CaseIterable, Sendable, Identifiable {
    case bear = 0, fox, wolf, tiger, panda, rabbit, lion, panther
    var id: Int { rawValue }
    var emoji: String { ["🐻", "🦊", "🐺", "🐯", "🐼", "🐰", "🦁", "🐈‍⬛"][rawValue] }
    var species: String { ["クマ", "キツネ", "オオカミ", "トラ", "パンダ", "ウサギ", "ライオン", "クロヒョウ"][rawValue] }
    var nickname: String { ["バロン", "ルージュ", "グレイ", "タイガ", "リンリン", "ミミ", "レオ", "ノワール"][rawValue] }
    var tagline: String {
        ["片眼鏡の老紳士。良い手だけを待つ", "真紅の女勝負師。ブラフの名手", "片目に傷を持つ一匹狼。隙を逃さない",
         "傷だらけの成り上がり。攻め抜く", "のんびり屋の看板娘。つい勝負を見届けがち", "臆病に見えて、ここぞで跳ねる令嬢",
         "冠をいただく王者。大きく賭ける", "宝石をまとう闇の女王。読みの達人"][rawValue]
    }
    var female: Bool { [.fox, .panda, .rabbit, .panther].contains(self) }
    var sex: String { female ? "♀" : "♂" }
    var person: Personality {
        switch self {
        case .bear: return Personality(tight: 0.75, aggression: 0.40, bluff: 0.04)
        case .fox: return Personality(tight: 0.35, aggression: 0.65, bluff: 0.32)
        case .wolf: return Personality(tight: 0.60, aggression: 0.60, bluff: 0.12)
        case .tiger: return Personality(tight: 0.35, aggression: 0.90, bluff: 0.20)
        case .panda: return Personality(tight: 0.10, aggression: 0.20, bluff: 0.04)
        case .rabbit: return Personality(tight: 0.70, aggression: 0.55, bluff: 0.14)
        case .lion: return Personality(tight: 0.40, aggression: 0.80, bluff: 0.16)
        case .panther: return Personality(tight: 0.55, aggression: 0.70, bluff: 0.18)
        }
    }
}

/// 頭部の設計図。単位は「頭の半径 ≒ 1」。+z が顔の正面。
nonisolated struct HeadDesign: Sendable {
    var blobs: [Blob] = []
    var eye = V3(0.36, 0.12, 0.80)
    var eyeR: Float = 0.15
    static let gaze: Float = 0.45    // 瞳の外向き補正
    static let eyeSink: Float = 0.60 // 眼球を肌へ埋める深さ(半径比)
    var eyeCenter: V3 { let c = Clay(blobs), s = c.snap(eye); return s - c.normal(s, 0.05) * (eyeR * HeadDesign.eyeSink) }
    var eyeTurn: Float = 14          // 外向き角度
    var iris = V3(0.45, 0.25, 0.08)
    var slitPupil = false
    var pupil: Float = 0.5
    var lidUp: Float = -0.34         // 上まぶたの開き(0に近いほど半目)
    var lidLow: Float = 0.60
    var lidRoll: Float = 0.10        // 目尻のつり上がり
    var scars: [[V3]] = []           // 傷あと(左右非対称)
    var nose = V3(0, -0.08, 1.5)
    var noseSize = V3(0.17, 0.12, 0.12)
    var noseColor = V3(0.03, 0.025, 0.025)
    var mouth: [V3] = []             // 片側の口の線(中央→外)
    var fur: Float = 0.12
    var lay: Float = 0.9             // 毛の寝かせ具合
    var lo = V3(-1.45, -1.25, -1.4), hi = V3(1.45, 1.75, 1.75)
    var lidColor = V3(0.2, 0.12, 0.06)
    var bigEar = false
    var headScale: Float = 1
    var pawColor = V3(0.2, 0.1, 0.05)
}

nonisolated enum Zoo {
    static func rgb(_ hex: Int) -> V3 {
        V3(Float((hex >> 16) & 255) / 255, Float((hex >> 8) & 255) / 255, Float(hex & 255) / 255)
    }
    static func linear(_ c: V3) -> V3 {
        func f(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
        return V3(f(c.x), f(c.y), f(c.z))
    }

    // tag: 0=体毛 1=耳の内側 2=マズル 3=たてがみ
    static func head(_ a: Animal) -> HeadDesign {
        var h = HeadDesign()
        func ball(_ c: V3, _ r: V3, _ k: Float, rot: V3 = V3(0, 0, 0), m: Bool = false, tag: Int = 0, cut: Bool = false) {
            h.blobs.append(.ball(c, r, k: k, rot: rot, mirror: m, tag: tag, cut: cut))
        }
        func bone(_ p: V3, _ q: V3, _ r1: Float, _ r2: Float, _ k: Float, m: Bool = false, tag: Int = 0, cut: Bool = false) {
            h.blobs.append(.bone(p, q, r1, r2, k: k, mirror: m, tag: tag, cut: cut))
        }
        switch a {
        case .bear, .panda:
            let panda = a == .panda
            ball(v3(0, 0.12, -0.12), v3(0.98, 0.88, 0.92), 0.1)
            ball(v3(0.52, -0.22, 0.22), v3(0.50, 0.50, 0.50), 0.35, m: true)
            ball(v3(0, 0.34, 0.50), v3(0.52, 0.34, 0.42), 0.35)
            bone(v3(0, -0.10, 0.62), v3(0, -0.22, panda ? 1.02 : 1.14), 0.40, 0.29, 0.28, tag: 2)
            ball(v3(0.13, -0.30, panda ? 1.10 : 1.22), v3(0.19, 0.17, 0.18), 0.12, m: true, tag: 2)
            ball(v3(0, -0.50, 0.86), v3(0.24, 0.13, 0.32), 0.16, tag: 2)
            ball(v3(0.36, 0.33, 0.70), v3(0.24, 0.10, 0.14), 0.18, rot: v3(0, 20, -12), m: true)
            ball(v3(0.78, 0.86, -0.18), v3(0.34, 0.34, 0.18), 0.10, rot: v3(0, 18, -20), m: true)
            ball(v3(0.80, 0.86, 0.04), v3(0.21, 0.21, 0.13), 0.06, rot: v3(0, 18, -20), m: true, tag: 1, cut: true)
            h.eye = v3(0.35, 0.12, 0.82); h.eyeR = 0.150
            h.nose = v3(0, -0.10, panda ? 1.27 : 1.40); h.noseSize = v3(0.17, 0.12, 0.11)
            h.mouth = [v3(0, -0.22, 1.42), v3(0, -0.40, 1.36), v3(0.10, -0.46, 1.28), v3(0.24, -0.44, 1.12), v3(0.34, -0.36, 0.95)]
            h.fur = panda ? 0.15 : 0.16
            h.iris = panda ? v3(0.16, 0.09, 0.05) : v3(0.42, 0.22, 0.08)
            h.pupil = 0.52
            h.lidUp = panda ? -0.54 : -0.42
            h.lidRoll = panda ? -0.10 : 0.02
            h.headScale = 1.06
            h.lidColor = panda ? rgb(0x0E0D0E) : rgb(0x24140B)
            h.pawColor = panda ? rgb(0x141213) : rgb(0x3E2415)
        case .fox, .wolf:
            let fox = a == .fox
            ball(v3(0, 0.10, -0.12), v3(0.84, 0.76, 0.88), 0.1)
            ball(v3(0.52, -0.20, 0.10), v3(0.48, 0.42, 0.46), 0.32, rot: v3(0, 0, 18), m: true)
            ball(v3(0.86, -0.36, -0.12), v3(0.32, 0.15, 0.22), 0.25, rot: v3(0, 20, -32), m: true)
            ball(v3(0, 0.26, 0.48), v3(0.46, 0.28, 0.40), 0.3)
            if fox {
                bone(v3(0, -0.02, 0.60), v3(0, -0.22, 1.50), 0.32, 0.125, 0.26, tag: 2)
                bone(v3(0, -0.30, 0.62), v3(0, -0.36, 1.30), 0.17, 0.08, 0.14, tag: 2)
                h.nose = v3(0, -0.15, 1.64); h.noseSize = v3(0.105, 0.085, 0.09)
                h.mouth = [v3(0, -0.24, 1.60), v3(0, -0.32, 1.52), v3(0.08, -0.33, 1.35), v3(0.18, -0.33, 1.05), v3(0.32, -0.27, 0.78)]
                h.iris = v3(0.86, 0.50, 0.08)
            } else {
                bone(v3(0, 0.0, 0.62), v3(0, -0.16, 1.42), 0.36, 0.20, 0.26, tag: 2)
                bone(v3(0, -0.32, 0.62), v3(0, -0.38, 1.24), 0.20, 0.12, 0.14, tag: 2)
                ball(v3(0.09, -0.22, 1.42), v3(0.13, 0.12, 0.14), 0.10, m: true, tag: 2)
                h.nose = v3(0, -0.06, 1.60); h.noseSize = v3(0.135, 0.105, 0.10)
                h.mouth = [v3(0, -0.18, 1.58), v3(0, -0.31, 1.52), v3(0.10, -0.33, 1.36), v3(0.22, -0.33, 1.06), v3(0.36, -0.25, 0.78)]
                h.iris = v3(0.90, 0.62, 0.16)
            }
            ball(v3(0.32, 0.29, 0.66), v3(0.24, 0.08, 0.14), 0.16, rot: v3(0, 24, 16), m: true)
            // 耳
            let tip = fox ? v3(0.66, 1.48, -0.16) : v3(0.58, 1.34, -0.14)
            bone(v3(0.50, 0.62, -0.14), tip, 0.31, 0.035, 0.14, m: true)
            bone(v3(0.52, 0.66, 0.12), mixv(v3(0.52, 0.66, 0.12), tip + v3(0, 0, 0.16), 0.80), 0.19, 0.03, 0.05, m: true, tag: 1, cut: true)
            if !fox {
                ball(v3(-0.86, 1.02, -0.12), v3(0.13, 0.07, 0.30), 0.03, rot: v3(0, 0, 28), cut: true)    // 欠けた耳
                h.scars = [[v3(-0.20, 0.52, 0.80), v3(-0.30, 0.30, 0.86), v3(-0.38, 0.05, 0.84), v3(-0.46, -0.22, 0.66)]]
            }
            h.eye = v3(0.33, 0.11, 0.76); h.eyeR = 0.158; h.eyeTurn = 22
            h.slitPupil = fox; h.pupil = fox ? 0.42 : 0.46
            h.lidUp = fox ? -0.36 : -0.32; h.lidRoll = 0.30
            h.fur = fox ? 0.15 : 0.19
            h.lidColor = fox ? rgb(0x5A1A24) : rgb(0x1C1B1C)
            h.pawColor = fox ? rgb(0x1E1210) : rgb(0x6B6864)
        case .tiger, .lion, .panther:
            let dark = a == .panther, lion = a == .lion
            ball(v3(0, 0.12, -0.12), v3(0.92, 0.82, 0.88), 0.1)
            ball(v3(0.50, -0.20, 0.24), v3(0.46, 0.44, 0.46), 0.32, m: true)
            ball(v3(0, 0.28, 0.50), v3(0.44, 0.32, 0.40), 0.3)
            bone(v3(0, 0.20, 0.78), v3(0, 0.02, 1.16), 0.23, 0.17, 0.22)
            ball(v3(0, -0.18, 0.92), v3(0.34, 0.27, 0.36), 0.25, tag: 2)
            ball(v3(0.17, -0.22, 1.14), v3(0.22, 0.19, 0.20), 0.09, m: true, tag: 2)
            ball(v3(0, -0.50, 0.90), v3(0.21, 0.15, 0.24), 0.12, tag: 2)
            ball(v3(0.35, 0.32, 0.70), v3(0.26, 0.09, 0.14), 0.16, rot: v3(0, 22, 14), m: true)
            ball(v3(0.70, 0.84, -0.14), v3(0.28, 0.30, 0.15), 0.12, rot: v3(0, 16, -24), m: true)
            ball(v3(0.72, 0.84, 0.03), v3(0.18, 0.20, 0.11), 0.05, rot: v3(0, 16, -24), m: true, tag: 1, cut: true)
            if lion {
                ball(v3(0, 0.30, -0.42), v3(1.22, 1.10, 0.62), 0.12, tag: 3)
                ball(v3(0.88, -0.28, -0.22), v3(0.46, 0.80, 0.46), 0.25, rot: v3(0, 0, 14), m: true, tag: 3)
                ball(v3(0, -0.92, 0.12), v3(0.66, 0.56, 0.50), 0.3, tag: 3)
                ball(v3(0, 0.84, 0.06), v3(0.50, 0.30, 0.40), 0.22, tag: 3)
                h.lo = v3(-1.7, -1.7, -1.35); h.hi = v3(1.7, 1.65, 1.6)
            }
            if a == .tiger {
                h.scars = [[v3(0.40, -0.02, 0.92), v3(0.56, -0.20, 0.78), v3(0.70, -0.40, 0.52)],
                           [v3(0.52, -0.02, 0.84), v3(0.68, -0.18, 0.66), v3(0.78, -0.32, 0.46)]]
            } else if lion {
                h.scars = [[v3(-0.24, 0.24, 0.98), v3(-0.02, 0.16, 1.10), v3(0.22, 0.02, 1.02)]]
            }
            h.eye = v3(0.35, 0.11, 0.82); h.eyeR = 0.168; h.eyeTurn = 16
            h.nose = v3(0, -0.03, 1.31); h.noseSize = v3(0.15, 0.095, 0.09)
            h.noseColor = dark ? rgb(0x0C0A0B) : rgb(0x8A4A44)
            h.mouth = [v3(0, -0.12, 1.36), v3(0, -0.27, 1.32), v3(0.12, -0.37, 1.28), v3(0.28, -0.36, 1.12), v3(0.40, -0.28, 0.95)]
            h.iris = dark ? v3(0.72, 0.78, 0.16) : (lion ? v3(0.80, 0.52, 0.12) : v3(0.84, 0.60, 0.14))
            h.pupil = 0.40
            h.lidUp = -0.36; h.lidRoll = 0.26
            h.fur = dark ? 0.085 : 0.12
            h.lidColor = dark ? rgb(0x0F4A3A) : rgb(0x120D0B)
            h.pawColor = dark ? rgb(0x17161A) : (lion ? rgb(0xB9864B) : rgb(0xC8702A))
        case .rabbit:
            ball(v3(0, 0.05, -0.08), v3(0.80, 0.78, 0.86), 0.1)
            ball(v3(0.40, -0.24, 0.34), v3(0.44, 0.42, 0.46), 0.3, m: true)
            ball(v3(0, -0.10, 0.72), v3(0.34, 0.32, 0.34), 0.3, tag: 2)
            ball(v3(0.13, -0.22, 0.98), v3(0.17, 0.15, 0.15), 0.10, m: true, tag: 2)
            ball(v3(0, -0.44, 0.78), v3(0.18, 0.12, 0.20), 0.12, tag: 2)
            ball(v3(0.42, 0.30, 0.56), v3(0.24, 0.10, 0.16), 0.18, rot: v3(0, 34, -8), m: true)
            ball(v3(0.38, 1.36, -0.26), v3(0.23, 0.86, 0.13), 0.14, rot: v3(-6, 0, -9), m: true)
            ball(v3(0.39, 1.38, -0.12), v3(0.135, 0.70, 0.09), 0.05, rot: v3(-6, 0, -9), m: true, tag: 1, cut: true)
            h.eye = v3(0.45, 0.12, 0.66); h.eyeR = 0.200; h.eyeTurn = 34
            h.nose = v3(0, -0.07, 1.09); h.noseSize = v3(0.09, 0.06, 0.06)
            h.noseColor = rgb(0xC98C88)
            h.mouth = [v3(0, -0.12, 1.12), v3(0, -0.28, 1.09), v3(0.09, -0.34, 1.05), v3(0.20, -0.32, 0.95)]
            h.iris = v3(0.30, 0.13, 0.07); h.pupil = 0.70
            h.lidUp = -0.66; h.lidRoll = -0.05
            h.fur = 0.13
            h.hi = v3(1.45, 2.4, 1.45)
            h.bigEar = true
            h.headScale = 0.94
            h.lidColor = rgb(0x6E4A46)
            h.pawColor = rgb(0xEFE8DE)
        }
        return h
    }

    /// 毛色(sRGB)。p は頭部座標
    static func coat(_ a: Animal, _ p: V3, _ n: V3, _ tag: Int, _ h: HeadDesign) -> V3 {
        let ax = abs(p.x)
        let grain = Noise.value(p.x * 5 + 40, p.y * 5 + p.z * 4 + 40, seed: 3) - 0.5
        let e = V3(ax, p.y, p.z) - h.eye
        let eyeD = vlen(e)
        var c: V3
        switch a {
        case .bear:
            c = mixv(rgb(0x5A351D), rgb(0x3B2112), smooth(0.1, 0.9, p.y + grain))
            let m = smooth(0.86, 1.08, p.z) * smooth(0.12, -0.05, p.y - 0.02)
            c = mixv(c, rgb(0xA98258), m)
            if tag == 1 { c = rgb(0x6B4A33) }
        case .panda:
            c = rgb(0xF8F5EF)
            let patch = vlen(V3(e.x * 1.05 - e.y * 0.35 - 0.02, e.y * 0.85 + e.x * 0.45 + 0.05, e.z * 0.6))
            c = mixv(rgb(0x100F11), c, smooth(0.24, 0.31, patch))
            if ax > 0.42 { c = mixv(c, rgb(0x100F11), smooth(0.62, 0.72, p.y - (ax - 0.8) * 0.3)) }
        case .fox:
            c = mixv(rgb(0xC4561A), rgb(0x9C3E12), smooth(0.0, 0.9, p.y + grain * 0.6))
            let white = smooth(0.06, -0.10, p.y + 0.20 - ax * 0.10 + grain * 0.06) * smooth(-0.6, 0.0, p.z)
            c = mixv(c, rgb(0xF0E7DA), white)
            let tear = smooth(0.13, 0.05, abs(ax - 0.25 + (1.0 - p.z) * 0.10)) * smooth(0.75, 0.95, p.z) * smooth(1.35, 1.0, p.z) * smooth(-0.16, -0.05, p.y)
            c = mixv(c, rgb(0x3A1B10), tear * 0.6)
            if p.y > 0.95 { c = mixv(c, rgb(0x17100F), smooth(0.98, 1.20, p.y)) }
            if tag == 1 { c = rgb(0xE8D8C6) }
        case .wolf:
            c = mixv(rgb(0x7E7B78), rgb(0x3C3A3C), smooth(0.05, 0.75, p.y + grain * 0.7))
            let white = smooth(0.08, -0.12, p.y + 0.16 - ax * 0.16 + grain * 0.10) * smooth(-0.7, -0.1, p.z)
            c = mixv(c, rgb(0xDAD5CC), white)
            let bridge = smooth(0.20, 0.08, ax) * smooth(0.6, 0.9, p.z) * smooth(-0.10, 0.02, p.y)
            c = mixv(c, rgb(0x55504E), bridge * 0.7)
            let browSpot = smooth(0.16, 0.08, vlen(e - V3(-0.02, 0.24, 0)))
            c = mixv(c, rgb(0xCBC4B8), browSpot * 0.8)
            if tag == 1 { c = rgb(0xB9AFA5) }
        case .tiger:
            c = mixv(rgb(0xD9782A), rgb(0xB85E1C), smooth(0.0, 0.9, p.y))
            let white = max(smooth(0.05, -0.07, p.y + 0.10 - ax * 0.05) * smooth(0.1, 0.5, p.z),
                            smooth(0.26, 0.14, vlen(V3(e.x, e.y - 0.17, e.z * 0.7))),
                            smooth(0.75, 0.95, ax) * smooth(0.25, -0.05, p.y) * smooth(-0.2, 0.2, p.z))
            c = mixv(c, rgb(0xF1EADF), white)
            // 縞模様
            let warp = Noise.value(p.x * 3 + 9, p.y * 3 + p.z * 2 + 9, seed: 8) * 0.9
            var stripe: Float = 0
            if p.y > 0.30 {     // 額
                let w = abs(sin((p.y * 1.15 + ax * 0.55 + p.z * 0.25 + warp * 0.18) * 11))
                stripe = smooth(0.62, 0.86, w) * smooth(0.30, 0.42, p.y) * smooth(0.02, 0.08, ax + (sin(p.y * 13) > 0 ? 0.1 : 0))
            }
            if ax > 0.52 {      // 頬
                let w = abs(sin((p.y * 0.9 - ax * 0.8 + p.z * 0.4 + warp * 0.2) * 9))
                stripe = max(stripe, smooth(0.66, 0.88, w) * smooth(0.52, 0.66, ax) * smooth(1.0, 0.75, p.z))
            }
            if p.z < -0.1 {
                let w = abs(sin((p.y * 1.2 + p.z * 0.5 + warp * 0.25) * 8))
                stripe = max(stripe, smooth(0.6, 0.85, w))
            }
            c = mixv(c, rgb(0x15100E), stripe * (tag == 2 && p.z > 0.95 ? 0 : 0.95))
            if tag == 1 { c = rgb(0xE9DCCB) }
        case .lion:
            c = mixv(rgb(0xC9985C), rgb(0xA9763C), smooth(0.1, 0.8, p.y))
            let pale = smooth(0.05, -0.07, p.y + 0.09) * smooth(0.6, 0.9, p.z)
            c = mixv(c, rgb(0xEFE0C6), pale)
            if tag == 3 {
                let far = smooth(0.75, 1.35, vlen(V3(p.x, p.y * 0.9, 0)))
                c = mixv(rgb(0x8E5524), rgb(0x3A1D0D), clamp01(far + grain * 0.7))
            }
            if tag == 1 { c = rgb(0x8A6238) }
        case .panther:
            c = mixv(rgb(0x1D1B20), rgb(0x100F12), smooth(0.0, 0.8, p.y + grain))
            let spot = Noise.value(p.x * 7 + 50, p.y * 7 + p.z * 5 + 50, seed: 21)
            c = mixv(c, rgb(0x2A262B), smooth(0.62, 0.75, spot) * 0.7)
            if tag == 1 { c = rgb(0x3A3234) }
        case .rabbit:
            c = mixv(rgb(0xF4EEE6), rgb(0xDDD0C0), smooth(0.2, 0.9, p.y + grain * 0.6))
            c = mixv(c, rgb(0xF6F1E9), smooth(-0.05, -0.25, p.y) * smooth(0.0, 0.5, p.z))
            if tag == 1 || (p.y > 0.85 && n.z > 0.75) { c = rgb(0xD9A79B) }
            if p.y > 1.7 { c = mixv(c, rgb(0x8E7866), smooth(1.8, 2.15, p.y)) }
        }
        // 目のふち
        if a != .panda { c = mixv(h.lidColor, c, smooth(h.eyeR * 0.84, h.eyeR * 1.10, eyeD)) }
        // 傷あと: 毛が抜けて地肌が見える
        c = mixv(rgb(0x8A544C), c, smooth(0.022, 0.065, scarDistance(p, h)))
        // 個体差のような微妙なムラ
        return c * (1 + grain * 0.18)
    }

    static func scarDistance(_ p: V3, _ h: HeadDesign) -> Float {
        var best: Float = 9
        for s in h.scars {
            for (a, b) in zip(s, s.dropFirst()) {
                let ab = b - a, t = clamp01(vdot(p - a, ab) / max(1e-5, vdot(ab, ab)))
                best = min(best, vlen(p - a - ab * t))
            }
        }
        return best
    }

    /// 毛の長さの倍率
    static func furMask(_ a: Animal, _ p: V3, _ tag: Int, _ h: HeadDesign) -> Float {
        let q = V3(abs(p.x), p.y, p.z)
        var f = smooth(h.eyeR * 0.80, h.eyeR * 1.75, vlen(q - h.eye))
        f *= smooth(h.noseSize.x * 1.0, h.noseSize.x * 3.6, vlen(q - h.nose))
        f *= smooth(0.03, 0.13, scarDistance(p, h))
        if tag == 2 { f *= 0.55 }
        if tag == 1 { f *= 0.5 }
        if h.bigEar && p.y > 0.8 { f *= 0.4 }
        if tag == 3 { f *= 2.7 }
        else {
            // 頬毛は長め
            f *= 1 + 0.9 * smooth(0.55, 0.9, q.x) * smooth(0.2, -0.3, p.y)
        }
        return f
    }

    /// 毛束ごとの長さのばらつき
    static func tuft(_ p: V3) -> Float {
        0.72 + 0.34 * Noise.value(p.x * 8 + 60, p.y * 8 + p.z * 5 + 60, seed: 12) + 0.28 * Noise.value(p.x * 19 + 60, p.y * 19 - p.z * 13 + 90, seed: 13)
    }

    /// 毛の流れ(後ろ・下へ)
    static func comb(_ a: Animal, _ p: V3, _ n: V3) -> V3 {
        var d = vnorm(V3(p.x * 0.75, p.y * 0.35 - 0.38, -0.8))
        if p.y > 0.9 { d = vnorm(V3(p.x * 0.3, 0.8, -0.3)) }
        return d - n * vdot(d, n)
    }
}

/// 装身具の1パーツ
nonisolated struct Gear: Sendable {
    enum Place: Int, Sendable { case head = 0, lids, body, rightArm, leftArm }
    var place: Place
    var mesh: MeshData
    var color: Int
    var rough: Float
    var metal: Float
    var glow: Float = 0
    var alpha: Float = 1
}

nonisolated extension Shape {
    static func ball(_ c: V3, _ r: V3, seg: Int = 8) -> MeshData {
        var m = eyeball(seg)
        for i in 0..<m.count {
            let p = m.p(i) * r + c, n = vnorm(m.n(i) / r)
            m.pos[i * 3] = p.x; m.pos[i * 3 + 1] = p.y; m.pos[i * 3 + 2] = p.z
            m.nrm[i * 3] = n.x; m.nrm[i * 3 + 1] = n.y; m.nrm[i * 3 + 2] = n.z
        }
        return m
    }
    static func basis(_ axis: V3) -> (V3, V3) {
        let s = vnorm(vcross(axis, abs(axis.y) > 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
        return (s, vcross(axis, s))
    }
    static func ring(_ c: V3, axis: V3, _ R: Float, _ r: Float, seg: Int = 36) -> MeshData {
        let (s, u) = basis(vnorm(axis))
        let pts = (0...seg).map { i -> V3 in let a = Float(i) / Float(seg) * 2 * .pi; return c + (s * cos(a) + u * sin(a)) * R }
        return tube(pts, radius: { _ in r }, sides: 8)
    }
    /// 軸の向きに置いた円盤
    static func disc(_ c: V3, axis: V3, _ r: Float, _ h: Float, seg: Int = 28) -> MeshData {
        turned(c, axis: axis, [(0, 0), (r, 0), (r, h * 0.8), (r * 0.93, h), (0, h)], seg: seg)
    }

    /// 平たい帯(指輪・革ベルト・王冠の台など)
    static func band(_ c: V3, axis: V3, _ R: Float, _ w: Float, _ thick: Float, seg: Int = 48) -> MeshData {
        turned(c, axis: axis, [(R, -w), (R + thick * 0.8, -w), (R + thick, -w * 0.8), (R + thick, w * 0.8), (R + thick * 0.8, w), (R, w), (R, -w)], seg: seg)
    }

    /// 角の丸い直方体。s,u,ax は互いに直交する向き
    static func block(_ c: V3, _ s: V3, _ u: V3, _ ax: V3, _ half: V3, bevel: Float) -> MeshData {
        var m = eyeball(6)
        func f(_ x: Float, _ h: Float) -> Float { (x > 0.12 ? 1 : (x < -0.12 ? -1 : 0)) * max(0, h - bevel) + x * bevel }
        for i in 0..<m.count {
            let n = m.n(i)
            let q = c + s * f(n.x, half.x) + u * f(n.y, half.y) + ax * f(n.z, half.z)
            let k = vnorm(s * n.x + u * n.y + ax * n.z)
            m.pos[i * 3] = q.x; m.pos[i * 3 + 1] = q.y; m.pos[i * 3 + 2] = q.z
            m.nrm[i * 3] = k.x; m.nrm[i * 3 + 1] = k.y; m.nrm[i * 3 + 2] = k.z
        }
        return m
    }

    /// 1つずつかみ合う鎖
    static func chain(_ pts: [V3], link: Float, wire: Float) -> MeshData {
        var m = MeshData()
        var acc: Float = 0, next: Float = 0, k = 0
        for (a, b) in zip(pts, pts.dropFirst()) {
            let l = vlen(b - a), d = vnorm(b - a)
            let (s, u) = basis(d)
            while next <= acc + l {
                let c = a + d * (next - acc)
                let side = k % 2 == 0 ? vnorm(s + u) : vnorm(s - u)
                let loop = (0...10).map { i -> V3 in
                    let q = Float(i) / 10 * 2 * .pi
                    return c + d * (cos(q) * link * 0.74) + side * (sin(q) * link * 0.46)
                }
                m.append(tube(loop, radius: { _ in wire }, sides: 6))
                next += link * 0.98
                k += 1
            }
            acc += l
        }
        return m
    }

    /// ブリリアントカットの石(面ごとに平らな法線)
    static func brilliant(_ c: V3, axis: V3, _ r: Float, tall: Float = 1) -> MeshData {
        let ax = vnorm(axis), (s, u) = basis(ax)
        func at(_ k: Float, _ rad: Float, _ h: Float) -> V3 {
            let q = k / 8 * 2 * .pi
            return c + s * (cos(q) * rad * r) + u * (sin(q) * rad * r * tall) + ax * (h * r)
        }
        var m = MeshData()
        let core = c + ax * (r * 0.05)
        func tri(_ a: V3, _ b: V3, _ d: V3) {
            var n = vnorm(vcross(b - a, d - a)), q = (a, b, d)
            if vdot(n, (a + b + d) / 3 - core) < 0 { n = n * -1; q = (a, d, b) }
            let i = m.add(q.0, n, 0.5, 0.5)
            m.add(q.1, n, 0.5, 0.5); m.add(q.2, n, 0.5, 0.5)
            m.idx += [i, i + 1, i + 2]
        }
        let top = c + ax * (r * 0.46), tip = c - ax * (r * 0.55)
        for i in 0..<8 {
            let k = Float(i)
            tri(top, at(k, 0.52, 0.46), at(k + 1, 0.52, 0.46))
            tri(at(k, 0.52, 0.46), at(k + 1, 0.52, 0.46), at(k + 0.5, 0.80, 0.27))
            tri(at(k, 0.52, 0.46), at(k - 0.5, 0.80, 0.27), at(k + 0.5, 0.80, 0.27))
            tri(at(k - 0.5, 0.80, 0.27), at(k + 0.5, 0.80, 0.27), at(k, 1, 0))
            tri(at(k + 0.5, 0.80, 0.27), at(k, 1, 0), at(k + 1, 1, 0))
            tri(at(k, 1, 0), at(k + 1, 1, 0), tip)
        }
        return m
    }

    /// 軸の向きに置いた回転体
    static func turned(_ c: V3, axis: V3, _ prof: [(r: Float, y: Float)], seg: Int = 28) -> MeshData {
        let ax = vnorm(axis), (s, u) = basis(ax)
        var m = lathe(prof, sides: seg)
        for i in 0..<m.count {
            let p = m.p(i), n = m.n(i)
            let q = c + s * p.x + ax * p.y - u * p.z, k = s * n.x + ax * n.y - u * n.z
            m.pos[i * 3] = q.x; m.pos[i * 3 + 1] = q.y; m.pos[i * 3 + 2] = q.z
            m.nrm[i * 3] = k.x; m.nrm[i * 3 + 1] = k.y; m.nrm[i * 3 + 2] = k.z
        }
        return m
    }
}

/// 傷・宝飾品・時計などを仕立てる
nonisolated enum Jeweler {
    static let gold = 0xE3B25A, rose = 0xDDA488, steel = 0xC4C9CE, pearl = 0xF6EEE4, ruby = 0xB00D24, jade = 0x2E9C6A, emerald = 0x0B8F5E

    static func make(_ a: Animal, _ d: HeadDesign, head: Clay, body: Clay, bulk b: Float) -> [Gear] {
        var out: [Gear] = []
        func add(_ p: Gear.Place, _ m: MeshData, _ color: Int, _ rough: Float = 0.2, _ metal: Float = 1, glow: Float = 0, alpha: Float = 1) {
            out.append(Gear(place: p, mesh: m, color: color, rough: rough, metal: metal, glow: glow, alpha: alpha))
        }
        // 傷の盛り上がり
        for s in d.scars {
            var pts: [V3] = []
            for (p, q) in zip(s, s.dropFirst()) { for i in 0..<6 { pts.append(head.snap(mixv(p, q, Float(i) / 6), lift: -0.002)) } }
            if let e = s.last { pts.append(head.snap(e, lift: -0.002)) }
            add(.head, Shape.tube(pts, radius: { 0.012 * sin(max(0.12, min(0.95, $0)) * .pi) + 0.003 }, sides: 6), 0x9C6058, 0.6, 0)
        }
        // まつげ(まぶたと一緒に動く)
        if a.female {
            var m = MeshData()
            for k in 0..<17 {
                let t = Float(k) / 16 * 2 - 1, an = t * 1.18
                let long = 0.62 + 0.38 * sin((Float(k) / 16 * 0.75 + 0.25) * .pi)
                let e = V3(sin(an), -0.02, cos(an)), o = V3(sin(an * 1.3), 0, cos(an * 1.05))
                m.append(Shape.tube((0...5).map { i in
                    let q = Float(i) / 5
                    return e + o * (0.42 * long * q) + V3(t * 0.10 * q * q, (-0.05 * q + 0.30 * q * q) * long, 0)
                }, radius: { 0.020 * (1.04 - $0) }, sides: 5))
            }
            add(.lids, m, 0x070506, 0.45, 0)
        }
        /// 首から胸へ垂れる線
        func necklace(_ yTop: Float, _ drop: Float, _ lift: Float, _ n: Int = 40) -> [V3] {
            (0...n).map { i in
                let f = -Float.pi + 2 * .pi * Float(i) / Float(n)
                return body.snap(V3(0.13 * b * sin(f), yTop - drop * (0.5 + 0.5 * cos(f)), -0.095 + 0.14 * b * cos(f)), lift: lift)
            }
        }
        func chest(_ x: Float, _ y: Float, _ lift: Float) -> V3 { body.snap(V3(x, y, 0.06 * b), lift: lift) }
        /// 爪留めの石。周りを小粒の石で囲む
        func gem(_ p: Gear.Place, _ c: V3, _ r: Float, _ color: Int, axis: V3 = V3(0, 0.12, 1), metal: Int = gold, tall: Float = 1.2, halo: Bool = false) {
            let ax = vnorm(axis), (s, u) = Shape.basis(ax)
            add(p, Shape.brilliant(c + ax * (r * 0.25), axis: ax, r, tall: tall), color, 0.05, 0.72, glow: 0.10)
            var seat = Shape.turned(c, axis: ax, [(r * 0.55, -r * 0.35), (r * 0.98, r * 0.05), (r * 1.04, r * 0.16), (r * 0.94, r * 0.16)], seg: 24)
            for i in 0..<4 {
                let q = (Float(i) + 0.5) / 4 * 2 * .pi
                let e = c + s * (cos(q) * r * 0.98) + u * (sin(q) * r * 0.98 * tall)
                seat.append(Shape.ball(e + ax * (r * 0.32), V3(r, r, r) * 0.13, seg: 5))
            }
            add(p, seat, metal, 0.17)
            if halo {
                var stones = MeshData(), beads = MeshData()
                for i in 0..<14 {
                    let q = Float(i) / 14 * 2 * .pi
                    let e = c + s * (cos(q) * r * 1.32) + u * (sin(q) * r * 1.32 * tall)
                    stones.append(Shape.brilliant(e + ax * (r * 0.06), axis: ax, r * 0.24))
                    beads.append(Shape.ball(e, V3(r, r, r) * 0.27, seg: 5))
                }
                add(p, stones, 0xF2F6F8, 0.04, 0.85, glow: 0.12)
                add(p, beads, metal, 0.2)
            }
        }
        let elbow = V3(0.285 * b, 0.015, 0.02), wrist = V3(0.150, 0.035, 0.185), along = vnorm(wrist - elbow)
        func watch(_ case_: Int, _ strap: Int, _ size: Float, steelBand: Bool, dial: Int, bezel: Int? = nil) {
            let c = wrist + along * 0.022
            let up = vnorm(V3(0, 1, 0) - along * along.y), sd = vcross(along, up)
            func round(_ q: Float) -> V3 { up * cos(q) + sd * sin(q) }
            if steelBand {
                // 三列リンクのブレス
                var mid = MeshData(), side = MeshData()
                for i in 0..<26 {
                    let q = Float(i) / 26 * 2 * .pi
                    if abs(q) < 0.40 || abs(q - 2 * .pi) < 0.40 { continue }
                    let o = round(q), tan = vcross(along, o)
                    mid.append(Shape.block(c + o * 0.0485, tan, along, o, V3(0.0053, 0.0042 * size, 0.0021), bevel: 0.0012))
                    for k in [Float(-1), 1] {
                        side.append(Shape.block(c + o * 0.0480 + along * (k * 0.0085 * size), tan, along, o, V3(0.0053, 0.0040 * size, 0.0019), bevel: 0.0012))
                    }
                }
                add(.leftArm, mid, strap, 0.14)
                add(.leftArm, side, strap, 0.36)
            } else {
                add(.leftArm, Shape.band(c, axis: along, 0.0465, 0.0095 * size, 0.0026), strap, 0.55, 0)
                var stitch = MeshData()
                for i in 0..<34 {
                    let o = round(0.45 + Float(i) / 33 * (2 * .pi - 0.9)), tan = vcross(along, o)
                    for k in [Float(-1), 1] {
                        let e = c + o * 0.0493 + along * (k * 0.0072 * size)
                        stitch.append(Shape.tube([e - tan * 0.0018, e + tan * 0.0018], radius: { _ in 0.0005 }, sides: 5))
                    }
                }
                add(.leftArm, stitch, 0xD9C7A2, 0.8, 0)
            }
            let f = c + up * 0.0475, r = 0.0225 * size
            // ケースとラグ
            var body = Shape.turned(f, axis: up, [(0, 0), (r * 0.90, 0), (r, 0.0018), (r * 1.02, 0.0050), (r * 0.98, 0.0072), (r * 0.94, 0.0078)], seg: 40)
            for i in [Float(-1), 1] {
                for k in [Float(-1), 1] {
                    let lug = f + sd * (i * r * 1.02) + along * (k * r * 0.52) + up * 0.0020
                    body.append(Shape.block(lug, sd, along, up, V3(0.0046, 0.0026, 0.0022) * size, bevel: 0.0010))
                }
            }
            add(.leftArm, body, case_, 0.24)
            // ぎざぎざのベゼルと竜頭
            add(.leftArm, Shape.turned(f, axis: up, [(r * 0.96, 0.0066), (r * 0.97, 0.0092), (r * 0.90, 0.0102), (r * 0.80, 0.0096), (r * 0.79, 0.0084)], seg: 40), bezel ?? case_, 0.10, bezel == nil ? 1 : 0.4)
            var mill = MeshData()
            for i in 0..<44 { let q = Float(i) / 44 * 2 * .pi; mill.append(Shape.ball(f + (sd * sin(q) + along * cos(q)) * (r * 0.985) + up * 0.0080, V3(0.0009, 0.0011, 0.0009) * size, seg: 4)) }
            add(.leftArm, mill, case_, 0.2)
            add(.leftArm, Shape.turned(f + along * (r * 1.0) + up * 0.0045, axis: along, [(0, 0), (0.0026, 0), (0.0028, 0.0010), (0.0028, 0.0034), (0.0020, 0.0042), (0, 0.0042)], seg: 14), case_, 0.2)
            // 文字盤
            add(.leftArm, Shape.disc(f + up * 0.0080, axis: up, r * 0.80, 0.0006), dial, 0.30, 0.55)
            let z = f + up * 0.0090
            var marks = MeshData()
            for h in 0..<12 {
                let q = Float(h) / 12 * 2 * .pi, o = sd * sin(q) + along * cos(q)
                let big = h % 3 == 0
                marks.append(Shape.block(z + o * (r * 0.66), o, vcross(up, o), up, V3(big ? 0.0021 : 0.0014, big ? 0.0008 : 0.0005, 0.0004) * size, bevel: 0.0003))
            }
            for h in 0..<60 { let q = Float(h) / 60 * 2 * .pi; marks.append(Shape.ball(z + (sd * sin(q) + along * cos(q)) * (r * 0.765), V3(0.00022, 0.00022, 0.00022) * size, seg: 3)) }
            for (q, l, w) in [(Float(-1.0), Float(0.45), Float(0.0009)), (1.05, 0.66, 0.0007)] {
                let o = sd * sin(q) + along * cos(q)
                marks.append(Shape.block(z + o * (r * l * 0.42) + up * 0.0006, o, vcross(up, o), up, V3(r * l * 0.55, w, 0.0003), bevel: 0.0003))
            }
            marks.append(Shape.ball(z + up * 0.0008, V3(0.0012, 0.0008, 0.0012), seg: 5))
            add(.leftArm, marks, 0xF4E9CC, 0.18, 0.9, glow: 0.10)
            // 風防ガラス
            add(.leftArm, Shape.turned(f, axis: up, [(r * 0.80, 0.0094), (r * 0.62, 0.0106), (r * 0.32, 0.0113), (0.00001, 0.0115)], seg: 30), 0xDCE8F0, 0.03, 0, alpha: 0.10)
        }
        func fingerRing(_ color: Int, _ stone: Int?) {
            let c = wrist + V3(-0.0145, -0.012, 0.120), ax = V3(-0.17, -0.35, 1)
            add(.rightArm, Shape.band(c, axis: ax, 0.0212, 0.0036, 0.0022, seg: 32), color, 0.17)
            for k in [Float(-1), 1] { add(.rightArm, Shape.ring(c + vnorm(ax) * (k * 0.0036), axis: ax, 0.0232, 0.0008, seg: 30), color, 0.12) }
            let top = c + vnorm(V3(0, 1, 0.35)) * 0.0245
            if let s = stone { gem(.rightArm, top, 0.0078, s, axis: V3(0, 1, 0.5), metal: color, tall: 1.15, halo: true) } else {
                add(.rightArm, Shape.block(top - V3(0, 0.0015, 0), V3(1, 0, 0), vnorm(V3(0, 0.35, -1)), vnorm(V3(0, 1, 0.35)), V3(0.0085, 0.0070, 0.0022), bevel: 0.0014), color, 0.28)
                add(.rightArm, Shape.block(top + V3(0, 0.0005, 0), V3(1, 0, 0), vnorm(V3(0, 0.35, -1)), vnorm(V3(0, 1, 0.35)), V3(0.0058, 0.0045, 0.0012), bevel: 0.0008), 0x0D0E11, 0.08, 0.2)
            }
        }
        /// 彫りの入った腕輪
        func bangle(_ color: Int, _ k: Float, _ r: Float, _ metal: Float, _ rough: Float, twist: Bool = false, stones: Int? = nil) {
            let c = wrist + along * k, ax = vnorm(along + V3(0, 0.12, 0)), (s, u) = Shape.basis(ax)
            if twist {
                for p in [Float(0), .pi] {
                    let pts = (0...110).map { i -> V3 in
                        let q = Float(i) / 110 * 2 * .pi, w = q * 15 + p
                        return c + (s * cos(q) + u * sin(q)) * (0.0468 + r * 0.55 * cos(w)) + ax * (r * 0.55 * sin(w))
                    }
                    add(.rightArm, Shape.tube(pts, radius: { _ in r * 0.62 }, sides: 7), color, rough, metal)
                }
            } else { add(.rightArm, Shape.ring(c, axis: ax, 0.0468, r, seg: 56), color, rough, metal) }
            if let g = stones {
                var m = MeshData()
                for i in 0..<34 {
                    let q = Float(i) / 34 * 2 * .pi, o = s * cos(q) + u * sin(q)
                    m.append(Shape.brilliant(c + o * (0.0468 + r * 0.85), axis: o, r * 0.80))
                }
                add(.rightArm, m, g, 0.04, 0.85, glow: 0.10)
            }
        }
        func earring(_ p: V3, both: Bool = true, _ f: (V3, Float) -> Void) {
            for s in both ? [Float(1), -1] : [Float(1)] {
                let q = head.snap(p, lift: 0.02)
                f(V3(q.x * s, q.y, q.z), s)
            }
        }

        switch a {
        case .bear:
            // 片眼鏡と鎖
            let t = d.eyeTurn * .pi / 180, ax = vnorm(V3(sin(t), 0.02, cos(t)))
            let c = head.snap(d.eye) + ax * 0.15
            add(.head, Shape.turned(c, axis: ax, [(0.205, -0.018), (0.236, -0.018), (0.242, 0), (0.236, 0.018), (0.205, 0.018), (0.205, -0.018)], seg: 56), gold, 0.15)
            var knurl = MeshData()
            let (s, u) = Shape.basis(ax)
            for i in 0..<64 { let q = Float(i) / 64 * 2 * .pi; knurl.append(Shape.ball(c + (s * cos(q) + u * sin(q)) * 0.240, V3(0.007, 0.007, 0.007), seg: 4)) }
            add(.head, knurl, gold, 0.2)
            add(.head, Shape.turned(c, axis: ax, [(0.207, 0), (0.15, 0.012), (0.08, 0.019), (0.0001, 0.021)], seg: 40), 0xDDEBF0, 0.02, 0, alpha: 0.10)
            let from = c + V3(0.22, -0.07, -0.05)
            add(.head, Shape.ring(from, axis: V3(0, 0, 1), 0.026, 0.008, seg: 18), gold)
            add(.head, Shape.chain((0...26).map { i in let q = Float(i) / 26; return from + V3(0.40 * q, -0.66 * sin(q * .pi * 0.62), -0.44 * q) }, link: 0.034, wire: 0.0055), gold, 0.18)
            // 懐中時計の鎖
            add(.body, Shape.chain((0...24).map { i in let q = Float(i) / 24; return chest((-0.005 - 0.085 * q) * b, -0.055 - 0.035 * sin(q * .pi), 0.004) }, link: 0.0072, wire: 0.0011), gold, 0.18)
            fingerRing(gold, ruby)
        case .fox:
            earring(v3(0.66, 0.52, 0.02)) { p, s in
                add(.head, Shape.ring(p + V3(0.05 * s, -0.17, 0.02), axis: V3(1, 0, 0.55 * s), 0.15, 0.017, seg: 40), gold, 0.13)
                gem(.head, p + V3(0.05 * s, -0.36, 0.03), 0.042, ruby)
            }
            // 二連の首飾り: 編み鎖+石のしずく
            add(.body, Shape.chain(necklace(0.208, 0.026, 0.005, 90), link: 0.0086, wire: 0.0014), gold, 0.16)
            let line = necklace(0.196, 0.034, 0.006, 72)
            add(.body, Shape.tube(line, radius: { _ in 0.0019 }, sides: 7), gold, 0.14)
            for i in stride(from: 26, through: 46, by: 4) where i != 34 && i != 38 { gem(.body, line[i] + V3(0, -0.006, 0.002), 0.0048, ruby) }
            gem(.body, chest(0, 0.150, 0.008), 0.0105, ruby, halo: true)
            bangle(gold, 0.012, 0.0030, 1, 0.16, twist: true); bangle(gold, 0.021, 0.0024, 1, 0.14, stones: 0xF2F6F8); bangle(rose, 0.030, 0.0030, 1, 0.18, twist: true)
            fingerRing(gold, ruby)
        case .wolf:
            earring(v3(0.74, 0.98, 0.02), both: false) { p, _ in
                add(.head, Shape.ring(p, axis: V3(0.3, 1, 0), 0.075, 0.016, seg: 26), steel, 0.2)
                add(.head, Shape.ring(p + V3(-0.02, 0.11, -0.01), axis: V3(0.3, 1, 0), 0.066, 0.012, seg: 26), steel, 0.2)
            }
            watch(steel, steel, 1.12, steelBand: true, dial: 0x0E1B33, bezel: 0x12141A)
            fingerRing(steel, nil)
        case .tiger:
            add(.body, Shape.chain(necklace(0.205, 0.075, 0.008, 120), link: 0.0190, wire: 0.0036), gold, 0.15)
            // 虎の爪跡を彫ったメダル
            let c = chest(0, 0.106, 0.008), ax = V3(0, 0.25, 1)
            add(.body, Shape.turned(c, axis: ax, [(0, 0), (0.021, 0), (0.023, 0.002), (0.022, 0.005), (0.019, 0.0056), (0.018, 0.0040), (0, 0.0040)], seg: 44), gold, 0.17)
            for i in -1...1 { let x = Float(i) * 0.0065; add(.body, Shape.tube([c + V3(x + 0.004, 0.011, 0.0025), c + V3(x, 0, 0.0052), c + V3(x - 0.004, -0.011, 0.0075)], radius: { 0.0016 * sin(max(0.1, min(0.95, $0)) * .pi) }, sides: 6), 0x241505, 0.5, 0.3) }
            earring(v3(0.92, 0.84, 0.0), both: false) { p, _ in add(.head, Shape.ring(p, axis: V3(0.2, 1, 0), 0.085, 0.020, seg: 30), gold, 0.14) }
            watch(gold, gold, 1.2, steelBand: true, dial: 0x101012)
            fingerRing(gold, 0x15151C)
        case .panda:
            // 牡丹の花: 花びらを一枚ずつ重ねる
            let c = head.snap(v3(0.62, 0.72, 0.28), lift: 0.05), ax = vnorm(V3(0.5, 0.35, 0.8)), (s, u) = Shape.basis(ax)
            for (n, len, open, k, turn) in [(8, 0.34, 0.22, 0xA10E20, 0), (7, 0.28, 0.55, 0xC21A2E, 0.4), (6, 0.21, 0.95, 0xD9344A, 0.9), (5, 0.13, 1.35, 0xE85A6C, 0.2)] as [(Int, Float, Float, Int, Float)] {
                var m = MeshData()
                for i in 0..<n {
                    let q = Float(i) / Float(n) * 2 * .pi + turn, o = s * cos(q) + u * sin(q), side = vcross(ax, o)
                    m.append(Shape.sheet(nx: 8, nz: 8) { x, y in
                        let wide = len * 0.62 * pow(sin(min(1, 0.12 + y * 0.80) * .pi * 0.86), 0.6), v = x * 2 - 1
                        let lift = open * y + 0.35 * y * y
                        let ruffle = 0.018 * sin(v * 9 + Float(i) * 2) * y * y
                        return c + o * (len * y * cos(lift)) + ax * (len * y * sin(lift) + wide * v * v * 0.30 + ruffle) + side * (wide * v)
                    })
                }
                add(.head, m, k, 0.62, 0)
            }
            var pollen = MeshData()
            for i in 0..<14 { let q = Float(i) * 2.4, r = 0.012 * Float(i).squareRoot(); pollen.append(Shape.ball(c + (s * cos(q) + u * sin(q)) * r + ax * 0.13, V3(0.012, 0.012, 0.012), seg: 4)) }
            add(.head, pollen, 0xF2C84A, 0.6, 0)
            earring(v3(0.98, 0.42, 0.10)) { p, s in
                let o = p + V3(0.03 * s, 0, 0.04)
                add(.head, Shape.ball(o + V3(0, -0.07, 0), V3(0.030, 0.030, 0.030), seg: 7), gold, 0.15)
                add(.head, Shape.chain([o + V3(0, -0.08, 0), o + V3(0, -0.17, 0)], link: 0.026, wire: 0.0048), gold, 0.18)
                add(.head, Shape.turned(o + V3(0, -0.22, 0), axis: V3(0.12 * s, 0, 1), [(0.030, -0.014), (0.072, -0.012), (0.078, 0), (0.072, 0.012), (0.030, 0.014), (0.024, 0), (0.030, -0.014)], seg: 32), jade, 0.10, 0.06, glow: 0.10)
                var tassel = MeshData()
                for i in 0..<14 { let q = Float(i) * 2.4, r = 0.010 * Float(i).squareRoot() * 0.7; tassel.append(Shape.tube([o + V3(cos(q) * r * 0.4, -0.30, sin(q) * r * 0.4), o + V3(cos(q) * r, -0.40, sin(q) * r), o + V3(cos(q) * r * 1.2, -0.52, sin(q) * r * 1.2)], radius: { _ in 0.0055 }, sides: 5)) }
                add(.head, tassel, 0xB4121F, 0.7, 0)
            }
            bangle(jade, 0.022, 0.0078, 0.06, 0.10)
            bangle(gold, 0.036, 0.0026, 1, 0.16, twist: true)
        case .rabbit:
            // 耳の付け根のサテンリボン
            let c = head.snap(v3(0.42, 0.86, 0.10), lift: 0.07)
            var bow = MeshData()
            for s in [Float(1), -1] {
                // 輪
                bow.append(Shape.sheet(nx: 10, nz: 22) { x, y in
                    let v = x * 2 - 1, q = y * 2 * .pi
                    let open = sin(y * .pi), wide = 0.045 + 0.085 * open
                    let fold = 0.012 * cos(v * 8) * (1 - open * 0.7)
                    return c + V3(s * 0.27 * pow(open, 0.75), 0.02 + wide * v + 0.03 * open, 0.055 * sin(q) + fold)
                })
                // 垂れ
                bow.append(Shape.sheet(nx: 8, nz: 12) { x, y in
                    let v = x * 2 - 1
                    let cut = y > 0.86 ? abs(v) * 0.05 * (y - 0.86) / 0.14 : 0
                    return c + V3(s * (0.03 + 0.15 * y) + (0.028 + 0.045 * y) * v, -0.30 * y - cut, 0.02 + 0.022 * sin(y * 7 + v * 2))
                })
            }
            add(.head, bow, 0xC23A5A, 0.32, 0)
            add(.head, Shape.ball(c + V3(0, 0.01, 0.035), V3(0.050, 0.058, 0.050), seg: 10), 0xA82C4A, 0.34, 0)
            gem(.head, c + V3(0, 0.01, 0.092), 0.022, 0xF2F6F8, metal: rose)
            var pearls = MeshData()
            let line = necklace(0.198, 0.050, 0.008, 52)
            for (i, p) in line.dropLast().enumerated() {
                let r = 0.0060 + 0.0032 * (0.5 - 0.5 * cos(Float(i) / 52 * 2 * .pi))     // 中央ほど大粒
                pearls.append(Shape.ball(p, V3(r, r, r), seg: 9))
            }
            add(.body, pearls, pearl, 0.20, 0.32)
            earring(v3(0.70, 0.34, 0.10)) { p, _ in add(.head, Shape.ball(p, V3(0.036, 0.036, 0.036), seg: 9), pearl, 0.20, 0.32) }
            watch(rose, 0x6E2440, 0.80, steelBand: false, dial: 0xF3E6E0)
        case .lion:
            // 斜めにかぶった小さな王冠
            let top = V3(0.10, 1.14, 0.16)
            func rim(_ q: Float) -> Float {
                let k = (q / (2 * .pi) * 5).truncatingRemainder(dividingBy: 1)
                return 0.15 + 0.21 * pow(1 - abs(k * 2 - 1), 1.35)
            }
            func wall(_ q: Float, _ h: Float, _ out: Float) -> V3 { top + V3(cos(q), 0, sin(q)) * (0.36 + 0.16 * h + out) + V3(-h * 0.12, h, 0) }
            for out in [Float(0), 0.016] {
                add(.head, Shape.sheet(nx: 100, nz: 6) { x, y in let q = x * 2 * .pi; return wall(q, rim(q) * y, out) }, gold, 0.20)
            }
            // 縁の玉飾りと、台の撚り紋
            add(.head, Shape.tube((0...150).map { i in let q = Float(i) / 150 * 2 * .pi; return wall(q, rim(q), 0.008) }, radius: { _ in 0.013 }, sides: 7), gold, 0.13)
            for (y, r) in [(Float(0.0), Float(0.024)), (0.125, 0.015)] { add(.head, Shape.tube((0...60).map { i in wall(Float(i) / 60 * 2 * .pi, y, 0.012) }, radius: { _ in r }, sides: 9), gold, 0.13) }
            var beads = MeshData()
            for i in 0..<56 { beads.append(Shape.ball(wall(Float(i) / 56 * 2 * .pi, 0.040, 0.020), V3(0.013, 0.013, 0.013), seg: 5)) }
            add(.head, beads, gold, 0.16)
            add(.head, Shape.ball(top + V3(-0.01, 0.07, 0), V3(0.35, 0.20, 0.35), seg: 14), 0x6A0C1A, 0.92, 0)
            for i in 0..<5 {
                let q = (Float(i) + 0.5) / 5 * 2 * .pi, o = V3(cos(q), 0.1, sin(q))
                add(.head, Shape.ball(wall(q, rim(q) + 0.035, 0.008), V3(0.036, 0.036, 0.036), seg: 9), pearl, 0.2, 0.3)
                gem(.head, wall(q, 0.175, 0.024), 0.040, i % 2 == 0 ? ruby : emerald, axis: o, tall: 1.25)
                gem(.head, wall(q + .pi / 5, 0.083, 0.022), 0.020, 0xF2F6F8, axis: o, tall: 1)
            }
            watch(gold, 0x3A1D10, 1.25, steelBand: false, dial: 0xEFE3C4)
            fingerRing(gold, ruby)
            // 勲章: リボンと放射状の星
            let m = chest(-0.085 * b, 0.030, 0.006)
            add(.body, Shape.sheet(nx: 6, nz: 6) { x, y in m + V3((x - 0.5) * 0.022, 0.012 + y * 0.030, 0.001 + 0.0015 * sin(x * .pi)) }, 0x8E1424, 0.6, 0)
            add(.body, Shape.sheet(nx: 2, nz: 6) { x, y in m + V3((x - 0.5) * 0.006, 0.012 + y * 0.030, 0.0030) }, 0xF2ECDE, 0.6, 0)
            var star = MeshData()
            for i in 0..<16 {
                let q = Float(i) / 16 * 2 * .pi, l: Float = i % 2 == 0 ? 0.019 : 0.013, o = V3(cos(q), sin(q), 0), k = V3(-sin(q), cos(q), 0)
                star.append(Shape.block(m + o * (l * 0.5) + V3(0, 0, 0.002), o, k, V3(0, 0, 1), V3(l * 0.5, 0.0019, 0.0014), bevel: 0.0010))
            }
            add(.body, star, gold, 0.18)
            gem(.body, m + V3(0, 0, 0.004), 0.0072, ruby, tall: 1)
        case .panther:
            earring(v3(0.86, 0.50, 0.12)) { p, s in
                let o = p + V3(0.02 * s, -0.06, 0.03)
                gem(.head, o, 0.026, 0xF2F6F8, metal: steel, tall: 1)
                add(.head, Shape.chain([o, o + V3(0, -0.15, 0)], link: 0.028, wire: 0.0048), steel, 0.16)
                gem(.head, o + V3(0, -0.25, 0), 0.056, emerald, metal: steel, tall: 1.35, halo: true)
            }
            // 粒石をつないだ首飾り+しずく形のエメラルド
            let line = necklace(0.200, 0.062, 0.006, 88)
            var stones = MeshData()
            for i in stride(from: 0, to: 88, by: 1) {
                let p = line[i], out = vnorm(V3(p.x, 0.02, p.z + 0.095))
                stones.append(Shape.brilliant(p, axis: out, 0.0042))
            }
            add(.body, stones, 0xF2F6F8, 0.04, 0.85, glow: 0.10)
            add(.body, Shape.tube(line, radius: { _ in 0.0024 }, sides: 6), steel, 0.2)
            for i in stride(from: 26, through: 62, by: 6) {
                let mid = i == 44
                gem(.body, line[i] + V3(0, mid ? -0.018 : -0.010, 0.003), mid ? 0.0125 : 0.0066, emerald, metal: steel, tall: 1.35, halo: mid)
            }
            bangle(steel, 0.016, 0.0036, 1, 0.12, stones: 0xF2F6F8); bangle(steel, 0.028, 0.0032, 1, 0.12, stones: emerald)
            fingerRing(steel, emerald)
        }
        return out
    }
}

nonisolated struct FurMesh: Sendable {
    var base: MeshData
    var shells: [MeshData]
}

/// 1体分の造形データ(バックグラウンドで生成)
nonisolated struct AnimalModel: Sendable {
    var animal: Animal
    var design: HeadDesign
    var head: FurMesh
    var strands: MeshData    // 1本ずつの立体の毛
    var pawStrands: MeshData
    var mouth: MeshData
    var nose: MeshData
    var torso: MeshData
    var sleeve: MeshData    // 右腕(+x)。左は反転して使う
    var paw: FurMesh
    var claws: MeshData
    var bulk: Float
    var gear: [Gear]

    static let shellCount = 14
    static let pawShells = 6

    /// くぼみほど暗くなる陰(造形の距離関数から求める)
    static func shade(_ clay: Clay, _ p: V3, _ n: V3, _ h: Float) -> Float {
        let near = clamp01(clay.distance(p + n * h) / h), far = clamp01(clay.distance(p + n * (h * 2.6)) / (h * 2.6))
        return 0.50 + 0.50 * smooth(0.1, 0.95, near * 0.55 + far * 0.45)
    }

    /// 根元から先へ寝ていく毛の位置
    static func along(_ p: V3, _ n: V3, _ comb: V3, _ len: Float, _ lay: Float, _ t: Float) -> V3 {
        p + n * (len * t * (1.12 - 0.55 * lay * t)) + comb * (len * pow(t, 1.5) * (0.55 + 0.75 * lay))
    }

    static func fur(_ src: MeshData, length: (V3, Int) -> Float, lay: (Int) -> Float, reach: Float, comb: (V3, V3) -> V3,
                    color: (V3, V3, Int) -> V3, tile: Float, clay: Clay, shells n: Int) -> FurMesh {
        // 主軸ごとにUVを割り当て(境目では頂点を複製)
        var m = MeshData()
        var map: [Int: UInt32] = [:]
        var lens: [Float] = [], lays: [Float] = [], combs: [V3] = [], cols: [V3] = []
        m.idx.reserveCapacity(src.idx.count)
        for t in stride(from: 0, to: src.idx.count, by: 3) {
            let ia = Int(src.idx[t]), ib = Int(src.idx[t + 1]), ic = Int(src.idx[t + 2])
            let nn = src.n(ia) + src.n(ib) + src.n(ic)
            let ux = abs(nn.x), uy = abs(nn.y), uz = abs(nn.z)
            let axis = ux > uy && ux > uz ? 0 : (uy > uz ? 1 : 2)
            for i in [ia, ib, ic] {
                let key = i * 3 + axis
                if let j = map[key] { m.idx.append(j); continue }
                let p = src.p(i), nr = src.n(i)
                let u = axis == 0 ? p.z : p.x, v = axis == 1 ? p.z : p.y
                let j = m.add(p, nr, u / tile, v / tile)
                map[key] = j
                m.idx.append(j)
                let tag = clay.nearestTag(p)
                lens.append(length(p, tag))
                lays.append(lay(tag))
                combs.append(comb(p, nr))
                cols.append(Zoo.linear(color(p, nr, tag)) * shade(clay, p, nr, reach))
            }
        }
        func painted(_ gain: Float) -> [Float] {
            var c: [Float] = []
            c.reserveCapacity(cols.count * 4)
            for k in cols { c.append(min(1, k.x * gain)); c.append(min(1, k.y * gain)); c.append(min(1, k.z * gain)); c.append(1) }
            return c
        }
        var shells: [MeshData] = []
        // 毛がほとんどない三角形は省いて描画負荷を減らす
        var furry: [UInt32] = []
        for t in stride(from: 0, to: m.idx.count, by: 3) {
            let a = m.idx[t], b = m.idx[t + 1], c = m.idx[t + 2]
            if max(lens[Int(a)], lens[Int(b)], lens[Int(c)]) > 0.012 { furry += [a, b, c] }
        }
        for s in 1...max(1, n) {
            let t = Float(s) / Float(n)
            var sh = MeshData()
            sh.pos.reserveCapacity(m.pos.count)
            for i in 0..<m.count {
                let nr = m.n(i)
                let p = along(m.p(i), nr, combs[i], lens[i], lays[i], t)
                sh.pos.append(p.x); sh.pos.append(p.y); sh.pos.append(p.z)
            }
            sh.nrm = m.nrm; sh.uv = m.uv
            sh.col = painted(0.62 + 0.78 * t)
            sh.idx = furry
            shells.append(sh)
        }
        m.col = painted(0.42)
        return FurMesh(base: m, shells: shells)
    }

    /// 毛先まで立体の毛を植える。輪郭がほつれ、縞や傷の境目もくっきり出る
    static func strands(_ src: MeshData, count: Int, seed: Int, width: Float, length: (V3, Int) -> Float, lay: (Int) -> Float,
                        reach: Float, comb: (V3, V3) -> V3, color: (V3, V3, Int) -> V3, clay: Clay) -> MeshData {
        var m = MeshData()
        var dice = Dice(seed)
        var sum: [Float] = []
        var total: Float = 0
        for t in stride(from: 0, to: src.idx.count, by: 3) {
            let a = src.p(Int(src.idx[t])), b = src.p(Int(src.idx[t + 1])), c = src.p(Int(src.idx[t + 2]))
            total += vlen(vcross(b - a, c - a))
            sum.append(total)
        }
        guard total > 0 else { return m }
        m.pos.reserveCapacity(count * 21); m.nrm.reserveCapacity(count * 21); m.idx.reserveCapacity(count * 30)
        var walk: Float = 0
        var tri = 0
        for k in 0..<count {
            // 面積に比例して均等に
            walk = total * (Float(k) + dice.next()) / Float(count)
            while tri < sum.count - 1 && sum[tri] < walk { tri += 1 }
            var u = dice.next(), v = dice.next()
            if u + v > 1 { u = 1 - u; v = 1 - v }
            let ia = Int(src.idx[tri * 3]), ib = Int(src.idx[tri * 3 + 1]), ic = Int(src.idx[tri * 3 + 2])
            let p = src.p(ia) * (1 - u - v) + src.p(ib) * u + src.p(ic) * v
            let n = vnorm(src.n(ia) * (1 - u - v) + src.n(ib) * u + src.n(ic) * v)
            let tag = clay.nearestTag(p)
            let len = length(p, tag) * dice.range(0.75, 1.32)
            if len < width * 2.2 { continue }
            let jitter = V3(dice.range(-1, 1), dice.range(-1, 1), dice.range(-1, 1)) * 0.26
            let flow = comb(p, n) + (jitter - n * vdot(jitter, n))
            let ly = lay(tag) * dice.range(0.7, 1.1)
            let col = Zoo.linear(color(p, n, tag)) * (shade(clay, p, n, reach) * dice.range(0.66, 1.34))
            let twist = dice.range(0, .pi)
            let w = min(width, len * 0.16) * dice.range(0.7, 1.25)
            let first = UInt32(m.count)
            let start = p - n * (width * 1.5)
            for s in 0...3 {
                let t = Float(s) / 3
                let q = along(start, n, flow, len, ly, t)
                let dir = vnorm(along(start, n, flow, len, ly, t + 0.05) - q)
                let sd = vnorm(vcross(dir, abs(vdot(dir, n)) > 0.95 ? V3(1, 0, 0) : n)), up = vcross(sd, dir)
                let across = (sd * cos(twist) + up * sin(twist)) * (w * (1 - t * t * 0.85) * 0.5)
                let nn = vnorm(n + dir * 0.25 + jitter * 0.5)
                let c = col * (0.55 + 0.90 * t)
                for side in s == 3 ? [Float(0)] : [Float(-1), 1] {
                    m.add(q + across * side, nn, 0.5, 0.5)
                    m.col += [min(1, c.x), min(1, c.y), min(1, c.z), 1]
                }
            }
            // 裏からも同じ明るさで見えるよう両面分の面を張る
            for j in 0..<UInt32(2) {
                let a = first + j * 2
                m.idx += [a, a + 1, a + 2, a + 1, a + 3, a + 2, a, a + 2, a + 1, a + 1, a + 2, a + 3]
            }
            let a = first + 4
            m.idx += [a, a + 1, a + 2, a, a + 2, a + 1]
        }
        return m
    }

    static func make(_ a: Animal, detail: Float = 1) -> AnimalModel {
        let d = Zoo.head(a)
        let clay = Clay(d.blobs)
        let raw = clay.mesh(min: d.lo, max: d.hi, cell: 0.050 / detail)
        let length = { (p: V3, t: Int) -> Float in d.fur * Zoo.furMask(a, p, t, d) * Zoo.tuft(p) }
        let lay = { (t: Int) -> Float in t == 3 ? 0.55 : (t == 1 ? 0.35 : d.lay) }
        let comb = { (p: V3, n: V3) -> V3 in Zoo.comb(a, p, n) }
        let coat = { (p: V3, n: V3, t: Int) -> V3 in Zoo.coat(a, p, n, t, d) }
        let head = fur(raw, length: length, lay: lay, reach: 0.13, comb: comb, color: coat, tile: 0.95, clay: clay, shells: shellCount)
        let hairs = strands(raw, count: a == .lion ? 12500 : 9000, seed: a.rawValue + 5, width: 0.0105,
                            length: length, lay: lay, reach: 0.13, comb: comb, color: coat, clay: clay)

        // 口の線
        var mouth = MeshData()
        for side in [Float(1), Float(-1)] {
            var line: [V3] = []
            for i in 0..<(d.mouth.count - 1) {
                for s in 0..<5 {
                    let q = mixv(d.mouth[i], d.mouth[i + 1], Float(s) / 5)
                    let sp = clay.snap(q, lift: 0.002)
                    line.append(V3(sp.x * side, sp.y, sp.z))
                }
            }
            mouth.append(Shape.tube(line, radius: { 0.013 * (1 - $0 * 0.75) }, sides: 6))
        }

        // 鼻
        let ns = d.noseSize
        let noseClay = Clay([
            .ball(v3(0, 0.02, 0), v3(1, 0.62, 0.7), k: 0.3),
            .ball(v3(0, -0.45, 0.05), v3(0.42, 0.6, 0.55), k: 0.4),
            .ball(v3(0.62, -0.12, 0.0), v3(0.42, 0.42, 0.55), k: 0.3, mirror: true),
            .ball(v3(0.48, -0.16, 0.62), v3(0.17, 0.12, 0.3), k: 0.12, rot: v3(0, 0, 25), mirror: true, cut: true)
        ])
        var nose = noseClay.mesh(min: v3(-1.25, -1.25, -0.9), max: v3(1.25, 0.9, 0.95), cell: 0.075)
        for i in 0..<nose.count {
            // 鼻の穴と溝を暗く、上面はうっすら明るく
            let k = shade(noseClay, nose.p(i), nose.n(i), 0.22) * (0.9 + 0.2 * Noise.value(nose.p(i).x * 6 + 9, nose.p(i).y * 6 + 9, seed: 2))
            let c = Zoo.linear(d.noseColor) * (k * k)
            nose.col += [min(1, c.x), min(1, c.y), min(1, c.z), 1]
            nose.uv[i * 2] = nose.pos[i * 3] * 0.5; nose.uv[i * 2 + 1] = nose.pos[i * 3 + 1] * 0.5
            nose.pos[i * 3] = nose.pos[i * 3] * ns.x + d.nose.x
            nose.pos[i * 3 + 1] = nose.pos[i * 3 + 1] * ns.y + d.nose.y
            nose.pos[i * 3 + 2] = nose.pos[i * 3 + 2] * ns.z + d.nose.z
            let n = vnorm(nose.n(i) / ns)
            nose.nrm[i * 3] = n.x; nose.nrm[i * 3 + 1] = n.y; nose.nrm[i * 3 + 2] = n.z
        }

        // 胴体(単位: メートル, 椅子に座った上半身)
        let b: Float = [1.16, 0.87, 1.04, 1.12, 1.05, 0.82, 1.12, 0.91][a.rawValue]
        let body = Clay([
            .ball(v3(0, -0.12, -0.10), v3(0.205 * b, 0.30, 0.150 * b), k: 0.1),
            .ball(v3(0, 0.08, -0.10), v3(0.200 * b, 0.155, 0.130 * b), k: 0.12),
            .ball(v3(0.165 * b, 0.115, -0.105), v3(0.085, 0.075, 0.085), k: 0.10, mirror: true),
            .bone(v3(0, 0.12, -0.11), v3(0, 0.27, -0.085), 0.115 * b, 0.075 * b, k: 0.09)
        ])
        var torso = body.mesh(min: v3(-0.36, -0.46, -0.36), max: v3(0.36, 0.32, 0.16), cell: 0.021)
        for i in 0..<torso.count {
            // 前面 = テクスチャの左半分 / 背面 = 右半分(無地)
            let p = torso.p(i), n = torso.n(i)
            let u = clamp01((p.x / b + 0.30) / 0.60)
            torso.uv[i * 2] = n.z > -0.15 ? u * 0.5 : 0.5 + u * 0.5
            torso.uv[i * 2 + 1] = clamp01((0.30 - p.y) / 0.60)
        }

        // 腕
        let shoulder = v3(0.185 * b, 0.10, -0.10), elbow = v3(0.285 * b, 0.015, 0.02), wrist = v3(0.150, 0.035, 0.185)
        let arm = Clay([
            .ball(shoulder, v3(0.078, 0.078, 0.078), k: 0.05),
            .bone(shoulder, elbow, 0.066, 0.054, k: 0.05),
            .bone(elbow, wrist, 0.054, 0.041, k: 0.05),
            .ball(v3(0.262 * b, 0.05, -0.02), v3(0.05, 0.016, 0.03), k: 0.04, rot: v3(0, 30, 40)),
            .ball(mixv(elbow, wrist, 0.45) + v3(0, 0.02, 0), v3(0.042, 0.03, 0.016), k: 0.03)
        ])
        var sleeve = arm.mesh(min: v3(0.04, -0.09, -0.22), max: v3(0.42, 0.22, 0.26), cell: 0.0095)
        // 布のしわ: ひじの内側と袖口に寄る
        let fore = vnorm(wrist - elbow), upper = vnorm(elbow - shoulder)
        let across = vnorm(vcross(fore, V3(0, 1, 0))), around = (across, vcross(across, fore))
        for i in 0..<sleeve.count {
            let p = sleeve.p(i), n = sleeve.n(i)
            let q = vdot(p - elbow, fore), r = vdot(p - elbow, upper)
            let wob = Noise.value(p.x * 24 + 30, p.y * 24 + p.z * 17 + 30, seed: 41) * 2.6 + Noise.value(p.x * 60 + 30, p.y * 60 + p.z * 40 + 30, seed: 42) * 0.8
            func ridge(_ x: Float) -> Float { let s = sin(x) * 0.5 + 0.5; return s * s * s }
            let bend = exp(-pow(vlen(p - elbow) / 0.085, 2)), cuff = exp(-pow((q - 0.15) / 0.05, 2)), sh = exp(-pow(vlen(p - shoulder) / 0.10, 2))
            let h = ridge(q * 150 + wob * 2.2) * (bend * 0.0065 + cuff * 0.0042) + ridge(r * 95 + wob * 2.4) * (sh * 0.0045 + 0.0016) - 0.0022 * bend
            let d = p + n * h
            sleeve.pos[i * 3] = d.x; sleeve.pos[i * 3 + 1] = d.y; sleeve.pos[i * 3 + 2] = d.z
            // 腕に巻きつく向きの布目(継ぎ目は腕の下側)
            let o = p - elbow - fore * q
            sleeve.uv[i * 2] = atan2(vdot(o, around.0), vdot(o, around.1)) / .pi * 7; sleeve.uv[i * 2 + 1] = q * 44
        }
        sleeve.smoothNormals()

        let pawClay = Clay([
            .bone(wrist - v3(-0.012, 0, 0.03), wrist + v3(-0.012, -0.006, 0.05), 0.034, 0.041, k: 0.03),
            .ball(wrist + v3(-0.016, -0.010, 0.075), v3(0.048, 0.026, 0.046), k: 0.03, rot: v3(0, -14, 0)),
            .bone(wrist + v3(0.014, -0.012, 0.100), wrist + v3(0.013, -0.022, 0.128), 0.0165, 0.0145, k: 0.010),
            .bone(wrist + v3(-0.012, -0.010, 0.108), wrist + v3(-0.017, -0.021, 0.138), 0.0170, 0.0150, k: 0.010),
            .bone(wrist + v3(-0.038, -0.010, 0.104), wrist + v3(-0.046, -0.021, 0.131), 0.0165, 0.0145, k: 0.010),
            .bone(wrist + v3(-0.056, -0.014, 0.078), wrist + v3(-0.071, -0.023, 0.096), 0.0150, 0.0130, k: 0.010)
        ])
        let pawRaw = pawClay.mesh(min: v3(0.03, -0.04, 0.10), max: v3(0.23, 0.11, 0.36), cell: 0.0088)
        let pc = d.pawColor
        let pawComb = { (_: V3, n: V3) -> V3 in let k = V3(0, -0.2, 1); return k - n * vdot(k, n) }
        let pawCoat = { (p: V3, _: V3, _: Int) -> V3 in pc * (0.9 + 0.25 * Noise.value(p.x * 60, p.z * 60 + p.y * 40, seed: 5)) }
        // 爪の生えぎわへ向かって短く
        let pawLen = { (p: V3, _: Int) -> Float in 0.0085 * smooth(0.135, 0.070, p.z - wrist.z) + 0.0022 }
        let paw = fur(pawRaw, length: pawLen, lay: { _ in 1 }, reach: 0.010, comb: pawComb, color: pawCoat,
                      tile: 0.13, clay: pawClay, shells: pawShells)
        let pawHairs = strands(pawRaw, count: 2600, seed: 31, width: 0.0009, length: pawLen, lay: { _ in 1 }, reach: 0.010,
                               comb: pawComb, color: pawCoat, clay: pawClay)
        var claws = MeshData()
        for (r, t) in [(v3(0.013, -0.024, 0.138), v3(0.013, -0.031, 0.155)), (v3(-0.018, -0.023, 0.148), v3(-0.020, -0.031, 0.166)),
                       (v3(-0.048, -0.023, 0.141), v3(-0.052, -0.031, 0.158)), (v3(-0.076, -0.024, 0.103), v3(-0.085, -0.031, 0.114))] {
            claws.append(Shape.tube([wrist + r, wrist + mixv(r, t, 0.5) + v3(0, 0.002, 0), wrist + t], radius: { 0.0055 * (1.02 - $0) }, sides: 6))
        }
        return AnimalModel(animal: a, design: d, head: head, strands: hairs, pawStrands: pawHairs, mouth: mouth, nose: nose, torso: torso,
                           sleeve: sleeve, paw: paw, claws: claws, bulk: b,
                           gear: Jeweler.make(a, d, head: clay, body: body, bulk: b))
    }
}

// MARK: - 6. 質感(テクスチャもすべてコードで生成)

nonisolated struct PixelMap: Sendable {
    let w: Int, h: Int
    var px: [UInt8]

    init(_ w: Int, _ h: Int, _ f: (Int, Int) -> (Float, Float, Float, Float)) {
        self.w = w; self.h = h
        px = [UInt8](repeating: 255, count: w * h * 4)
        px.withUnsafeMutableBufferPointer { p in
            var i = 0
            for y in 0..<h {
                for x in 0..<w {
                    let c = f(x, y)
                    let a = clamp01(c.3)
                    p[i] = UInt8(clamp01(c.0) * a * 255); p[i + 1] = UInt8(clamp01(c.1) * a * 255)
                    p[i + 2] = UInt8(clamp01(c.2) * a * 255); p[i + 3] = UInt8(a * 255)
                    i += 4
                }
            }
        }
    }

    static func color(_ w: Int, _ h: Int, _ f: (Int, Int) -> V3) -> PixelMap {
        PixelMap(w, h) { let c = f($0, $1); return (c.x, c.y, c.z, 1) }
    }

    /// 高さ → 法線マップ(タイル可)
    static func bump(_ w: Int, _ h: Int, strength: Float, _ height: (Int, Int) -> Float) -> PixelMap {
        var g = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { g[y * w + x] = height(x, y) } }
        return PixelMap(w, h) { x, y in
            let dx = g[y * w + (x + 1) % w] - g[y * w + (x + w - 1) % w]
            let dy = g[((y + 1) % h) * w + x] - g[((y + h - 1) % h) * w + x]
            let n = vnorm(V3(-dx * strength, dy * strength, 1))
            return (n.x * 0.5 + 0.5, n.y * 0.5 + 0.5, n.z * 0.5 + 0.5, 1)
        }
    }

    @MainActor var image: UIImage {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(px) as CFData),
              let cg = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                               space: space, bitmapInfo: info, provider: provider, decode: nil,
                               shouldInterpolate: true, intent: .defaultIntent) else { return UIImage() }
        return UIImage(cgImage: cg)
    }
}

/// バックグラウンドで計算しておくピクセル素材
nonisolated struct PixelKit: Sendable {
    var furShells: [PixelMap] = []
    var furBase: PixelMap
    var pawShells: [PixelMap] = []
    var feltBump: PixelMap
    var leatherBump: PixelMap
    var clothBump: PixelMap

    static func make() -> PixelKit {
        // 毛並み: 1本ずつ植え、先へ行くほど細くなりながら近くの毛と束になる
        let n = 512
        struct Hair { var x, y, cx, cy, tall, r, tone: Float }
        var hairs: [Hair] = []
        var dice = Dice(77)
        for _ in 0..<1500 {
            let cx = dice.range(0, Float(n)), cy = dice.range(0, Float(n))
            let tall = dice.range(0.62, 1), tone = dice.range(0.74, 1.10), spread = dice.range(7, 15)
            for _ in 0..<Int(dice.range(9, 16)) {
                let q = dice.range(0, 2 * .pi), d = spread * dice.next().squareRoot()
                hairs.append(Hair(x: cx + cos(q) * d, y: cy + sin(q) * d, cx: cx, cy: cy,
                                  tall: tall * dice.range(0.72, 1.05), r: dice.range(0.95, 1.6), tone: tone * dice.range(0.84, 1.18)))
            }
        }
        // 束に入らない短い下毛
        for _ in 0..<9000 {
            let x = dice.range(0, Float(n)), y = dice.range(0, Float(n))
            hairs.append(Hair(x: x, y: y, cx: x, cy: y, tall: dice.range(0.25, 0.7), r: dice.range(0.9, 1.4), tone: dice.range(0.55, 0.95)))
        }
        func shell(_ t: Float) -> PixelMap {
            var alpha = [Float](repeating: 0, count: n * n)
            var tone = [Float](repeating: 0.8, count: n * n)
            for h in hairs where h.tall > t {
                let u = t / h.tall, pull = 0.62 * u * u
                let x = mixf(h.x, h.cx, pull), y = mixf(h.y, h.cy, pull)
                let r = h.r * (1.75 - 1.35 * u)
                let R = Int(r + 1.5)
                for j in -R...R {
                    for i in -R...R {
                        let px = Int(x.rounded(.down)) + i, py = Int(y.rounded(.down)) + j
                        let dx = Float(px) + 0.5 - x, dy = Float(py) + 0.5 - y
                        let c = clamp01(r + 0.5 - (dx * dx + dy * dy).squareRoot())
                        if c <= 0 { continue }
                        let k = ((py % n + n) % n) * n + (px % n + n) % n
                        if c > alpha[k] { alpha[k] = c; tone[k] = h.tone }
                    }
                }
            }
            return PixelMap(n, n) { x, y in
                let i = y * n + x, s = min(1, tone[i])
                return (s, s, s, alpha[i])
            }
        }
        let count = AnimalModel.shellCount
        let shells = (1...count).map { shell(Float($0) / Float(count + 1)) }
        let base = PixelMap(n, n) { x, y in
            let s = 0.62 + 0.30 * Noise.value(Float(x) / 3, Float(y) / 3, period: 171, seed: 6) * Noise.value(Float(x) / 9, Float(y) / 9, period: 57, seed: 7) * 1.6
            return (min(1, s), min(1, s), min(1, s), 1)
        }
        let paws = (1...AnimalModel.pawShells).map { shell(Float($0) / Float(AnimalModel.pawShells + 1)) }
        let felt = PixelMap.bump(128, 128, strength: 2.2) { x, y in
            Noise.hash(x, y, 3) * 0.6 + Noise.value(Float(x) / 3, Float(y) / 8, period: 1000, seed: 4) * 0.5
        }
        let leather = PixelMap.bump(256, 256, strength: 3.2) { x, y in
            // 細胞状のシボ
            let fx = Float(x) / 256 * 22, fy = Float(y) / 256 * 22
            var d1: Float = 9, d2: Float = 9
            for j in -1...1 {
                for i in -1...1 {
                    let gx = Int(fx) + i, gy = Int(fy) + j
                    let wx = (gx + 22) % 22, wy = (gy + 22) % 22
                    let ox = Float(gx) + Noise.hash(wx, wy, 1) - fx, oy = Float(gy) + Noise.hash(wx, wy, 2) - fy
                    let d = (ox * ox + oy * oy).squareRoot()
                    if d < d1 { d2 = d1; d1 = d } else if d < d2 { d2 = d }
                }
            }
            return smooth(0, 0.35, d2 - d1)
        }
        let cloth = PixelMap.bump(64, 64, strength: 1.5) { x, y in
            // 斜めに綾の走るウール地
            let twill = sin((Float(x) + Float(y)) / 64 * 2 * .pi * 6) * 0.5 + 0.5
            return twill * 0.55 + Noise.hash(x, y, 9) * 0.45
        }
        return PixelKit(furShells: shells, furBase: base, pawShells: paws, feltBump: felt, leatherBump: leather, clothBump: cloth)
    }
}

extension UIColor {
    convenience init(hex: Int, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                  blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

/// UIKit描画の薄いラッパー
@MainActor
struct Canvas {
    let cg: CGContext
    let size: CGSize

    static func image(_ w: CGFloat, _ h: CGFloat, opaque: Bool = true, _ draw: (Canvas) -> Void) -> UIImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = opaque
        return UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: f).image { c in
            draw(Canvas(cg: c.cgContext, size: CGSize(width: w, height: h)))
        }
    }

    func fill(_ c: UIColor) { rect(0, 0, size.width, size.height, c) }
    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ c: UIColor) {
        shape(UIBezierPath(rect: CGRect(x: x, y: y, width: w, height: h)), c)
    }
    func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ c: UIColor) {
        shape(UIBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), c)
    }
    func ring(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ w: CGFloat, _ c: UIColor) {
        line(UIBezierPath(ovalIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), w, c)
    }
    func shape(_ p: UIBezierPath, _ c: UIColor) { c.setFill(); p.fill() }
    func line(_ p: UIBezierPath, _ w: CGFloat, _ c: UIColor) { c.setStroke(); p.lineWidth = w; p.stroke() }
    func poly(_ pts: [(CGFloat, CGFloat)], _ c: UIColor) { shape(Canvas.path(pts, close: true), c) }
    func stroke(_ pts: [(CGFloat, CGFloat)], _ w: CGFloat, _ c: UIColor) { line(Canvas.path(pts, close: false), w, c) }

    static func path(_ pts: [(CGFloat, CGFloat)], close: Bool) -> UIBezierPath {
        let p = UIBezierPath()
        for (i, q) in pts.enumerated() {
            if i == 0 { p.move(to: CGPoint(x: q.0, y: q.1)) } else { p.addLine(to: CGPoint(x: q.0, y: q.1)) }
        }
        if close { p.close() }
        return p
    }

    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: UIFont, _ c: UIColor) {
        let at: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: c]
        let str = s as NSString
        let z = str.size(withAttributes: at)
        str.draw(at: CGPoint(x: x - z.width / 2, y: y - z.height / 2), withAttributes: at)
    }

    func vertical(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ stops: [(CGFloat, UIColor)]) {
        cg.saveGState()
        cg.clip(to: CGRect(x: x, y: y, width: w, height: h))
        if let g = Canvas.gradient(stops) {
            cg.drawLinearGradient(g, start: CGPoint(x: x, y: y), end: CGPoint(x: x, y: y + h), options: [])
        }
        cg.restoreGState()
    }

    func glow(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ stops: [(CGFloat, UIColor)]) {
        if let g = Canvas.gradient(stops) {
            let c = CGPoint(x: x, y: y)
            cg.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        }
    }

    private static func gradient(_ stops: [(CGFloat, UIColor)]) -> CGGradient? {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { $0.1.cgColor } as CFArray,
                   locations: stops.map { $0.0 })
    }
}

/// 質感のプリセットと画像キャッシュ
@MainActor
enum Look {
    private static var cache: [String: UIImage] = [:]
    static var kit: PixelKit?

    static func image(_ key: String, _ make: () -> UIImage) -> UIImage {
        if let i = cache[key] { return i }
        let i = make()
        cache[key] = i
        return i
    }
    static func pixels(_ key: String, _ make: () -> PixelMap) -> UIImage { image(key) { make().image } }

    static func pbr(_ color: Any, _ rough: CGFloat, metal: CGFloat = 0, normal: UIImage? = nil, bump: CGFloat = 1,
                    tile: (Float, Float) = (1, 1), normalTile: (Float, Float)? = nil,
                    emission: Any? = nil, emit: CGFloat = 1) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = NSNumber(value: Double(rough))
        m.metalness.contents = NSNumber(value: Double(metal))
        setTile(m.diffuse, tile)
        if let n = normal {
            m.normal.contents = n
            m.normal.intensity = bump
            setTile(m.normal, normalTile ?? tile)
        }
        if let e = emission {
            m.emission.contents = e
            m.emission.intensity = emit
            setTile(m.emission, tile)
        }
        return m
    }

    /// 光源の影響を受けない発光面
    static func glow(_ color: Any, _ intensity: CGFloat = 1, add: Bool = false, twoSided: Bool = false) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .constant
        m.diffuse.contents = color
        m.diffuse.intensity = intensity
        m.isDoubleSided = twoSided
        if add {
            m.blendMode = .add
            m.writesToDepthBuffer = false
        }
        return m
    }

    static func setTile(_ p: SCNMaterialProperty, _ t: (Float, Float)) {
        p.wrapS = .repeat
        p.wrapT = .repeat
        p.mipFilter = .linear
        p.maxAnisotropy = 8
        if t.0 != 1 || t.1 != 1 { p.contentsTransform = SCNMatrix4MakeScale(t.0, t.1, 1) }
    }

    static func geometry(_ m: MeshData, _ mat: SCNMaterial) -> SCNGeometry {
        func src(_ a: [Float], _ s: SCNGeometrySource.Semantic, _ c: Int) -> SCNGeometrySource {
            let data = a.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: data, semantic: s, vectorCount: a.count / c, usesFloatComponents: true,
                                     componentsPerVector: c, bytesPerComponent: 4, dataOffset: 0, dataStride: 4 * c)
        }
        var s = [src(m.pos, .vertex, 3), src(m.nrm, .normal, 3), src(m.uv, .texcoord, 2)]
        if !m.col.isEmpty { s.append(src(m.col, .color, 4)) }
        let d = m.idx.withUnsafeBufferPointer { Data(buffer: $0) }
        let e = SCNGeometryElement(data: d, primitiveType: .triangles, primitiveCount: m.idx.count / 3, bytesPerIndex: 4)
        let g = SCNGeometry(sources: s, elements: [e])
        g.materials = [mat]
        return g
    }

    // MARK: カード

    static func suitPath(_ s: Suit, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat) -> UIBezierPath {
        let p = UIBezierPath()
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: cx + x * r, y: cy + y * r) }
        switch s {
        case .diamond:
            p.move(to: pt(0, -1.05))
            p.addQuadCurve(to: pt(0.78, 0), controlPoint: pt(0.30, -0.42))
            p.addQuadCurve(to: pt(0, 1.05), controlPoint: pt(0.30, 0.42))
            p.addQuadCurve(to: pt(-0.78, 0), controlPoint: pt(-0.30, 0.42))
            p.addQuadCurve(to: pt(0, -1.05), controlPoint: pt(-0.30, -0.42))
        case .heart:
            p.move(to: pt(0, 1))
            p.addCurve(to: pt(-0.98, -0.32), controlPoint1: pt(-0.25, 0.62), controlPoint2: pt(-0.98, 0.25))
            p.addCurve(to: pt(0, -0.48), controlPoint1: pt(-0.98, -1.05), controlPoint2: pt(-0.18, -1.1))
            p.addCurve(to: pt(0.98, -0.32), controlPoint1: pt(0.18, -1.1), controlPoint2: pt(0.98, -1.05))
            p.addCurve(to: pt(0, 1), controlPoint1: pt(0.98, 0.25), controlPoint2: pt(0.25, 0.62))
        case .spade:
            p.move(to: pt(0, -1.05))
            p.addCurve(to: pt(-0.95, 0.28), controlPoint1: pt(-0.25, -0.62), controlPoint2: pt(-0.95, -0.25))
            p.addCurve(to: pt(-0.10, 0.52), controlPoint1: pt(-0.95, 0.85), controlPoint2: pt(-0.32, 0.88))
            p.addQuadCurve(to: pt(-0.36, 1.02), controlPoint: pt(-0.12, 0.88))
            p.addLine(to: pt(0.36, 1.02))
            p.addQuadCurve(to: pt(0.10, 0.52), controlPoint: pt(0.12, 0.88))
            p.addCurve(to: pt(0.95, 0.28), controlPoint1: pt(0.32, 0.88), controlPoint2: pt(0.95, 0.85))
            p.addCurve(to: pt(0, -1.05), controlPoint1: pt(0.95, -0.25), controlPoint2: pt(0.25, -0.62))
        case .club:
            for (x, y) in [(0.0, -0.52), (-0.50, 0.22), (0.50, 0.22)] as [(CGFloat, CGFloat)] {
                p.append(UIBezierPath(ovalIn: CGRect(x: cx + (x - 0.47) * r, y: cy + (y - 0.47) * r, width: 0.94 * r, height: 0.94 * r)))
            }
            p.append(Canvas.path([(cx - 0.30 * r, cy - 0.2 * r), (cx + 0.30 * r, cy - 0.2 * r), (cx + 0.12 * r, cy + 0.5 * r),
                                  (cx + 0.34 * r, cy + 1.02 * r), (cx - 0.34 * r, cy + 1.02 * r), (cx - 0.12 * r, cy + 0.5 * r)], close: true))
        }
        return p
    }

    static let red = UIColor(hex: 0xB3121F), ink = UIColor(hex: 0x15151B)

    static func serif(_ size: CGFloat, _ weight: UIFont.Weight = .bold) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard let d = base.fontDescriptor.withDesign(.serif) else { return base }
        return UIFont(descriptor: d, size: size)
    }

    static func face(_ c: Card) -> UIImage {
        image("card\(c.rank)-\(c.suit.rawValue)") {
            Canvas.image(300, 420) { g in
                let col = c.suit.isRed ? red : ink
                g.fill(UIColor(hex: 0xF8F4EA))
                g.line(UIBezierPath(roundedRect: CGRect(x: 5, y: 5, width: 290, height: 410), cornerRadius: 20), 2, UIColor(hex: 0xCFC6B2))
                // スマホでも読めるよう大きなインデックス
                let label = c.rankLabel
                g.text(label, label.count > 1 ? 62 : 56, 66, serif(label.count > 1 ? 92 : 108), col)
                g.shape(suitPath(c.suit, 56, 158, 32), col)
                if c.rank >= 11 && c.rank <= 13 {
                    let gold = UIColor(hex: 0xB98A2E)
                    let frame = CGRect(x: 116, y: 60, width: 156, height: 318)
                    g.vertical(frame.minX, frame.minY, frame.width, frame.height,
                               [(0, c.suit.isRed ? UIColor(hex: 0x7A0F1B) : UIColor(hex: 0x1B2747)),
                                (1, c.suit.isRed ? UIColor(hex: 0x3D070E) : UIColor(hex: 0x0B1024))])
                    g.line(UIBezierPath(rect: frame), 5, gold)
                    g.line(UIBezierPath(rect: frame.insetBy(dx: 9, dy: 9)), 1.5, gold)
                    // 王冠
                    let x = frame.midX, y: CGFloat = 138
                    let w: CGFloat = c.rank == 11 ? 34 : 46
                    g.poly([(x - w, y - 22), (x - w * 0.45, y + 2), (x, y - 34), (x + w * 0.45, y + 2), (x + w, y - 22), (x + w * 0.8, y + 28), (x - w * 0.8, y + 28)], gold)
                    for q in [-w, 0, w] { g.disc(x + q, q == 0 ? y - 38 : y - 26, 6, UIColor(hex: 0xF0D48A)) }
                    g.text(label, x, 246, serif(120, .heavy), UIColor(hex: 0xF3DDA0))
                    g.shape(suitPath(c.suit, x, 336, 24), UIColor(hex: 0xF3DDA0))
                } else {
                    g.shape(suitPath(c.suit, 190, 262, c.rank == 14 ? 88 : 74), col)
                }
            }
        }
    }

    static func back() -> UIImage {
        image("cardback") {
            Canvas.image(300, 420) { g in
                g.fill(UIColor(hex: 0xF3EDDF))
                let r = CGRect(x: 16, y: 16, width: 268, height: 388)
                g.vertical(r.minX, r.minY, r.width, r.height, [(0, UIColor(hex: 0x7C0E1D)), (0.5, UIColor(hex: 0x9E1626)), (1, UIColor(hex: 0x6A0A17))])
                let gold = UIColor(hex: 0xD9B25F)
                g.cg.saveGState()
                g.cg.clip(to: r)
                var k: CGFloat = -420
                while k < 720 {
                    g.stroke([(k, 0), (k + 420, 420)], 1.4, gold.withAlphaComponent(0.42))
                    g.stroke([(k, 420), (k + 420, 0)], 1.4, gold.withAlphaComponent(0.42))
                    k += 24
                }
                g.cg.restoreGState()
                g.line(UIBezierPath(rect: r.insetBy(dx: 7, dy: 7)), 3, gold)
                g.disc(150, 210, 62, UIColor(hex: 0x5A0813))
                g.ring(150, 210, 62, 4, gold)
                g.ring(150, 210, 53, 1.5, gold)
                // 肉球
                g.shape(UIBezierPath(ovalIn: CGRect(x: 124, y: 204, width: 52, height: 40)), gold)
                for (x, y) in [(118, 194), (138, 178), (162, 178), (182, 194)] as [(CGFloat, CGFloat)] {
                    g.shape(UIBezierPath(ovalIn: CGRect(x: x - 9, y: y - 12, width: 18, height: 24)), gold)
                }
            }
        }
    }

    // MARK: チップ

    static let chipColors: [(value: Int, main: Int, stripe: Int)] = [
        (5000, 0xC9992E, 0x2A1D08), (1000, 0xD8C23A, 0x3A2C08), (500, 0x5B2C86, 0xF0E6F5), (100, 0x17171C, 0xE9E3D6),
        (25, 0x15603A, 0xF1ECDD), (5, 0xA31622, 0xF4EEE2)
    ]

    static func chipSide(_ i: Int) -> UIImage {
        image("chipside\(i)") {
            let c = chipColors[i]
            return Canvas.image(512, 32) { g in
                g.fill(UIColor(hex: c.main))
                for k in 0..<8 { g.rect(CGFloat(k) * 64 + 18, 0, 26, 32, UIColor(hex: c.stripe)) }
                g.rect(0, 0, 512, 4, UIColor(white: 0, alpha: 0.75))
                g.rect(0, 4, 512, 3, UIColor(white: 1, alpha: 0.18))
                g.rect(0, 28, 512, 4, UIColor(white: 0, alpha: 0.5))
            }
        }
    }

    static func chipTop(_ i: Int) -> UIImage {
        image("chiptop\(i)") {
            let c = chipColors[i]
            return Canvas.image(256, 256) { g in
                g.fill(UIColor(hex: c.main))
                for k in 0..<8 {
                    let a = CGFloat(k) * .pi / 4 + 0.35
                    g.poly([(128 + cos(a - 0.16) * 130, 128 + sin(a - 0.16) * 130), (128 + cos(a + 0.16) * 130, 128 + sin(a + 0.16) * 130),
                            (128 + cos(a + 0.15) * 92, 128 + sin(a + 0.15) * 92), (128 + cos(a - 0.15) * 92, 128 + sin(a - 0.15) * 92)], UIColor(hex: c.stripe))
                }
                g.ring(128, 128, 84, 5, UIColor(hex: c.stripe))
                g.disc(128, 128, 74, UIColor(hex: 0xF2EBDB))
                g.text(c.value >= 1000 ? "\(c.value / 1000)K" : "\(c.value)", 128, 128, serif(62, .heavy), UIColor(hex: c.main == 0xD8C23A ? 0x5A4708 : c.main))
            }
        }
    }

    // MARK: 目

    /// 虹彩(角膜の映り込みは別の層が受け持つので、ここでは光を描かない)
    static func eye(_ d: HeadDesign, key: String) -> UIImage {
        image("eye" + key) {
            Canvas.image(512, 512) { g in
                func u(_ v: V3, _ k: Float, _ a: CGFloat = 1) -> UIColor {
                    UIColor(red: CGFloat(clamp01(v.x * k)), green: CGFloat(clamp01(v.y * k)), blue: CGFloat(clamp01(v.z * k)), alpha: a)
                }
                var q = Dice(Int(d.eyeR * 1000) + Int(d.iris.x * 900))
                let c: CGFloat = 256, R = CGFloat(Shape.irisEdge) * 256
                // 白目は動物らしく暗め。縁に細い血管
                g.fill(UIColor(hex: 0x1C110D))
                g.glow(c, c, 250, [(0, UIColor(hex: 0xA8968A)), (0.90, UIColor(hex: 0x8C7468)), (1, UIColor(hex: 0x2A1712))])
                for _ in 0..<46 {
                    let t = CGFloat(q.range(0, 2 * .pi)), w = CGFloat(q.range(-0.10, 0.10))
                    g.stroke([(c + cos(t) * 252, c + sin(t) * 252), (c + cos(t + w) * 236, c + sin(t + w) * 236), (c + cos(t - w) * 218, c + sin(t - w) * 218)],
                             1.2, UIColor(hex: 0x6E1F18, alpha: 0.45))
                }
                // 角膜の縁のにじみ
                g.disc(c, c, R + 7, UIColor(hex: 0x0A0605, alpha: 0.55))
                g.disc(c, c, R + 2, UIColor(hex: 0x080504))
                g.glow(c, c, R, [(0, u(d.iris, 0.62)), (0.44, u(d.iris, 0.98)), (0.66, u(d.iris, 0.74)), (0.84, u(d.iris, 0.34)), (1, u(d.iris, 0.05))])
                // 放射状の繊維(二層)
                let warm = V3(min(1, d.iris.x * 1.25 + 0.10), d.iris.y * 1.15 + 0.06, d.iris.z + 0.03)
                for k in 0..<420 {
                    let t = CGFloat(k) / 420 * 2 * .pi + CGFloat(q.range(-0.012, 0.012))
                    let r0 = R * CGFloat(q.range(0.22, 0.48)), r1 = R * CGFloat(q.range(0.66, 0.95)), w = CGFloat(q.range(-0.05, 0.05))
                    let bright = q.next() > 0.45
                    g.stroke([(c + cos(t) * r0, c + sin(t) * r0), (c + cos(t + w) * (r0 + r1) / 2, c + sin(t + w) * (r0 + r1) / 2), (c + cos(t) * r1, c + sin(t) * r1)],
                             CGFloat(q.range(1.0, 3.0)), bright ? u(warm, 1.5, CGFloat(q.range(0.14, 0.50))) : UIColor(white: 0, alpha: CGFloat(q.range(0.14, 0.46))))
                }
                // 瞳孔まわりの波打つ輪
                for k in 0..<90 {
                    let t = CGFloat(k) / 90 * 2 * .pi, r = R * (0.46 + 0.035 * sin(t * 9) + CGFloat(q.range(-0.015, 0.015)))
                    g.disc(c + cos(t) * r, c + sin(t) * r, CGFloat(q.range(1.5, 4.5)), u(warm, 1.35, 0.20))
                }
                let p = CGFloat(d.pupil) * R
                for (k, al) in [(1.10, 0.35), (1.05, 0.55), (1.0, 1)] as [(CGFloat, CGFloat)] {
                    let r = p * k
                    if d.slitPupil { g.shape(UIBezierPath(ovalIn: CGRect(x: c - r * 0.42, y: c - r * 1.75, width: r * 0.84, height: r * 3.5)), UIColor(white: 0, alpha: al)) } else {
                        g.disc(c, c, r, UIColor(white: 0, alpha: al))
                    }
                }
                // 上まぶたが落とす影
                g.vertical(0, 0, 512, 300, [(0, UIColor(white: 0, alpha: 0.85)), (0.45, UIColor(white: 0, alpha: 0.42)), (1, UIColor(white: 0, alpha: 0))])
            }
        }
    }

    // MARK: 衣装

    struct Outfit {
        var jacket: Int, lapel: Int, shirt: Int, vest: Int?, tie: Int, bow: Bool, pocket: Int, button: Int, openCollar = false
        var cuff: Int
    }

    static func outfit(_ a: Animal) -> Outfit {
        switch a {
        case .bear: return Outfit(jacket: 0x26382C, lapel: 0x1A281F, shirt: 0xE9E4D8, vest: 0x5A3E24, tie: 0x7A1420, bow: true, pocket: 0xD8B25A, button: 0xC79A3C, cuff: 0xE9E4D8)
        case .fox: return Outfit(jacket: 0x6E0F24, lapel: 0x4A0816, shirt: 0xD9A84A, vest: nil, tie: 0, bow: false, pocket: 0, button: 0xE8B64C, cuff: 0xD9A84A)
        case .wolf: return Outfit(jacket: 0x33383F, lapel: 0x24282E, shirt: 0x15171B, vest: 0x272B31, tie: 0x8A95A3, bow: false, pocket: 0xBCC6D2, button: 0x8D949C, cuff: 0x15171B)
        case .tiger: return Outfit(jacket: 0x121318, lapel: 0x1E1A14, shirt: 0x8E1A14, vest: nil, tie: 0, bow: false, pocket: 0xC8701E, button: 0xC79A3C, openCollar: true, cuff: 0x8E1A14)
        case .panda: return Outfit(jacket: 0xB4121F, lapel: 0x8C0C17, shirt: 0xE8B64C, vest: nil, tie: 0, bow: false, pocket: 0, button: 0xE8B64C, cuff: 0xE8B64C)
        case .rabbit: return Outfit(jacket: 0x86A9C8, lapel: 0xF7F2EA, shirt: 0xF7F2EA, vest: nil, tie: 0, bow: false, pocket: 0, button: 0xF6EEE4, cuff: 0xF7F2EA)
        case .lion: return Outfit(jacket: 0x16213F, lapel: 0xB08A3A, shirt: 0xF2ECDE, vest: 0x8E6B2A, tie: 0x5E0F1C, bow: false, pocket: 0xE9D9A8, button: 0xE2BC58, cuff: 0xF2ECDE)
        case .panther: return Outfit(jacket: 0x0E0E13, lapel: 0x0B3D30, shirt: 0x0E0E13, vest: nil, tie: 0, bow: false, pocket: 0, button: 0x0B8F5E, cuff: 0x0B5A44)
        }
    }

    static func torso(_ a: Animal) -> UIImage {
        image("torso\(a.rawValue)") {
            let o = outfit(a)
            return Canvas.image(1024, 512) { g in
                g.fill(UIColor(hex: o.jacket))
                if a.female { gown(a, o, g) } else { suit(a, o, g) }
            }
        }
    }

    /// 女性陣のドレス
    private static func gown(_ a: Animal, _ o: Outfit, _ g: Canvas) {
        let cx: CGFloat = 256
        let dark = UIColor(white: 0, alpha: 0.32), gold = UIColor(hex: o.button)
        var q = Dice(a.rawValue + 70)
        // 腰に向かう縫い線と陰影
        for s in [CGFloat(-1), 1] {
            g.stroke([(cx + s * 118, 60), (cx + s * 92, 190), (cx + s * 74, 330), (cx + s * 96, 512)], 2.5, dark)
        }
        switch a {
        case .fox:
            // ワイン色のベルベット+金刺繍の前身頃
            g.poly([(cx - 80, 40), (cx + 80, 40), (cx + 62, 200), (cx + 40, 340), (cx, 372), (cx - 40, 340), (cx - 62, 200)], UIColor(hex: o.lapel))
            for s in [CGFloat(-1), 1] { g.stroke([(cx + s * 80, 40), (cx + s * 62, 200), (cx + s * 40, 340), (cx, 372)], 5, gold) }
            for k in 0..<6 {
                let y = 96 + CGFloat(k) * 44, w = 34 - CGFloat(k) * 3
                for s in [CGFloat(-1), 1] {
                    let p = UIBezierPath()
                    p.move(to: CGPoint(x: cx, y: y + 26))
                    p.addCurve(to: CGPoint(x: cx + s * w, y: y), controlPoint1: CGPoint(x: cx + s * w, y: y + 34), controlPoint2: CGPoint(x: cx + s * w * 1.5, y: y + 8))
                    p.addQuadCurve(to: CGPoint(x: cx + s * 7, y: y + 4), controlPoint: CGPoint(x: cx + s * w * 0.6, y: y - 14))
                    g.line(p, 3, gold)
                }
                g.disc(cx, y + 26, 5, gold)
            }
            g.stroke([(cx - 130, 330), (cx, 384), (cx + 130, 330)], 16, UIColor(hex: 0x2C040C))
        case .panda:
            // チャイナドレス
            for _ in 0..<46 {
                let x = CGFloat(q.range(40, 990)), y = CGFloat(q.range(80, 500)), r = CGFloat(q.range(9, 15))
                for i in 0..<5 { let t = CGFloat(i) / 5 * 2 * .pi; g.disc(x + cos(t) * r * 0.55, y + sin(t) * r * 0.55, r * 0.42, UIColor(hex: 0xE8B64C, alpha: 0.42)) }
                g.disc(x, y, r * 0.22, UIColor(hex: 0xB4121F))
            }
            g.poly([(cx - 74, 30), (cx + 74, 30), (cx + 66, 100), (cx - 66, 100)], UIColor(hex: o.lapel))
            g.stroke([(cx - 66, 100), (cx + 66, 100)], 5, gold)
            g.stroke([(cx, 44), (cx, 104), (cx + 40, 142), (cx + 100, 168), (cx + 128, 220), (cx + 132, 512)], 9, gold)
            g.stroke([(cx, 44), (cx, 104), (cx + 40, 142), (cx + 100, 168), (cx + 128, 220), (cx + 132, 512)], 3, UIColor(hex: o.lapel))
            for (x, y) in [(cx, 74), (cx + 22, 124), (cx + 74, 156), (cx + 130, 250), (cx + 132, 330)] as [(CGFloat, CGFloat)] {
                g.stroke([(x - 20, y), (x + 20, y)], 6, gold)
                g.disc(x, y, 8, gold)
            }
        case .rabbit:
            for k in 0..<130 { g.disc(CGFloat(k % 26) * 40 + (k / 26 % 2 == 0 ? 0 : 20), CGFloat(k / 26) * 96 + 60 + CGFloat(k % 3) * 14, 5, UIColor(white: 1, alpha: 0.42)) }
            // 丸襟とレース
            for s in [CGFloat(-1), 1] {
                let p = UIBezierPath()
                p.move(to: CGPoint(x: cx, y: 118))
                p.addCurve(to: CGPoint(x: cx + s * 128, y: 96), controlPoint1: CGPoint(x: cx + s * 20, y: 190), controlPoint2: CGPoint(x: cx + s * 124, y: 178))
                p.addLine(to: CGPoint(x: cx + s * 86, y: 20))
                p.addLine(to: CGPoint(x: cx, y: 40))
                p.close()
                g.shape(p, UIColor(hex: o.lapel))
                for i in 0...9 { let t = CGFloat(i) / 9; g.disc(cx + s * (8 + 118 * t), 128 + sin(t * .pi) * 38 - t * 26, 9, UIColor(hex: o.lapel)) }
                for i in 0...9 { let t = CGFloat(i) / 9; g.disc(cx + s * (8 + 118 * t), 128 + sin(t * .pi) * 38 - t * 26, 3, UIColor(hex: 0x86A9C8)) }
            }
            for k in 0..<5 { g.disc(cx, 188 + CGFloat(k) * 34, 7, dark); g.disc(cx - 1, 186 + CGFloat(k) * 34, 6.5, gold) }
            g.rect(0, 356, 1024, 34, UIColor(hex: 0xD8506E))
            g.rect(0, 356, 1024, 4, UIColor(white: 1, alpha: 0.25))
        default:
            // 黒いスパンコール+エメラルドのショール
            for _ in 0..<2600 {
                let v = q.next()
                g.disc(CGFloat(q.next()) * 1024, CGFloat(q.next()) * 512, 2.2, v > 0.90 ? UIColor(hex: 0x8FE8CC, alpha: 0.9) : UIColor(white: 0.55, alpha: CGFloat(v) * 0.45))
            }
            for s in [CGFloat(-1), 1] {
                let p = UIBezierPath()
                p.move(to: CGPoint(x: cx + s * 84, y: 10))
                p.addCurve(to: CGPoint(x: cx, y: 350), controlPoint1: CGPoint(x: cx + s * 96, y: 150), controlPoint2: CGPoint(x: cx + s * 50, y: 260))
                p.addLine(to: CGPoint(x: cx, y: 392))
                p.addCurve(to: CGPoint(x: cx + s * 168, y: 40), controlPoint1: CGPoint(x: cx + s * 110, y: 330), controlPoint2: CGPoint(x: cx + s * 170, y: 190))
                p.close()
                g.shape(p, UIColor(hex: o.lapel))
                g.line(p, 2.5, UIColor(hex: 0x1C8A6A))
            }
        }
    }

    /// 男性陣のスーツ
    private static func suit(_ a: Animal, _ o: Outfit, _ g: Canvas) {
        let cx: CGFloat = 256
        let top: CGFloat = 70, low: CGFloat = o.vest == nil ? 330 : 300
        let dark = UIColor(white: 0, alpha: 0.35)
        if a == .wolf || a == .bear {   // 細いストライプ
            var x: CGFloat = 0
            while x < 1024 { g.rect(x, 0, 1.4, 512, UIColor(white: 1, alpha: a == .wolf ? 0.13 : 0.07)); x += 17 }
        }
        // シャツとベスト
        g.poly([(cx - 92, top - 70), (cx + 92, top - 70), (cx + 70, top + 60), (cx, low), (cx - 70, top + 60)], UIColor(hex: o.shirt))
        for k in 0..<5 { g.rect(cx - 40 + CGFloat(k) * 18, top, 1.5, 200, UIColor(white: 0, alpha: 0.07)) }
        if let v = o.vest {
            g.poly([(cx - 66, 170), (cx, 262), (cx + 66, 170), (cx + 74, 200), (cx + 40, 360), (cx, 340), (cx - 40, 360), (cx - 74, 200)], UIColor(hex: v))
            g.stroke([(cx - 66, 170), (cx, 262), (cx + 66, 170)], 3, UIColor(white: 1, alpha: 0.14))
            for k in 0..<3 { g.disc(cx, 280 + CGFloat(k) * 22, 4.5, UIColor(hex: o.button)) }
        }
        if o.openCollar {
            g.poly([(cx - 40, top - 70), (cx + 40, top - 70), (cx + 26, 130), (cx, 208), (cx - 26, 130)], UIColor(hex: 0xEBDCC6))
        } else if !o.bow {
            g.poly([(cx - 13, 100), (cx + 13, 100), (cx + 9, 122), (cx + 21, 236), (cx, 262), (cx - 21, 236), (cx - 9, 122)], UIColor(hex: o.tie))
            g.stroke([(cx - 9, 122), (cx + 9, 122)], 3, dark)
            for k in 0..<6 { g.stroke([(cx - 15, 146 + CGFloat(k) * 18), (cx + 15, 134 + CGFloat(k) * 18)], 2.4, UIColor(white: 1, alpha: 0.16)) }
            g.rect(cx - 17, 190, 34, 4, UIColor(hex: o.button))     // ネクタイピン
        } else {
            for k in 0..<4 { g.disc(cx, 140 + CGFloat(k) * 30, 3.4, UIColor(white: 0, alpha: 0.55)) }
        }
        if a == .lion {     // 飾帯
            g.poly([(cx + 122, 10), (cx + 160, 60), (cx - 66, 420), (cx - 112, 380)], UIColor(hex: 0xA3182A))
            for (p, r) in [((cx + 128, 18), (cx - 104, 388)), ((cx + 154, 52), (cx - 74, 412))] as [((CGFloat, CGFloat), (CGFloat, CGFloat))] { g.stroke([p, r], 4, UIColor(hex: 0xE2BC58)) }
        }
        // 襟
        for s in [CGFloat(-1), 1] {
            let shade = [(cx + s * 98, 6), (cx + s * 150, 118), (cx + s * 124, 142), (cx + s * 136, 168), (cx + s * 8, low + 34), (cx, low + 6), (cx + s * 62, 130)] as [(CGFloat, CGFloat)]
            g.poly(shade.map { ($0.0 + s * 5, $0.1 + 5) }, dark)
            g.poly(shade, UIColor(hex: o.lapel))
            if a == .tiger { // 襟の金刺繍
                for k in 0..<7 { let t = CGFloat(k) / 7; g.ring(cx + s * (118 - 92 * t), 150 + 170 * t, 7 - 3 * t, 2, UIColor(hex: 0xC79A3C)) }
                g.stroke([shade[3], shade[4]], 2.5, UIColor(hex: 0xC79A3C))
            }
            g.stroke([shade[1], shade[2], shade[3]], 2.5, dark)
            g.stroke([shade[0], shade[6], shade[5]], 2, UIColor(white: 1, alpha: 0.10))
            // カラー
            g.poly([(cx + s * (o.openCollar ? 30 : 4), 92), (cx + s * 60, 40), (cx + s * 78, 96), (cx + s * (o.openCollar ? 62 : 34), 140)], UIColor(hex: o.shirt))
            g.stroke([(cx + s * (o.openCollar ? 30 : 4), 92), (cx + s * (o.openCollar ? 62 : 34), 140), (cx + s * 78, 96)], 2, UIColor(white: 0, alpha: 0.35))
        }
        g.stroke([(cx, low + 6), (cx + 6, 512)], 2.5, dark)
        for k in 0..<2 {
            g.disc(cx + 16, low + 34 + CGFloat(k) * 48, 8, dark)
            g.disc(cx + 14, low + 32 + CGFloat(k) * 48, 7, UIColor(hex: o.button))
        }
        // ポケットチーフ
        g.stroke([(cx + 128, 214), (cx + 184, 206)], 4, dark)
        g.poly([(cx + 134, 212), (cx + 142, 186), (cx + 152, 202), (cx + 162, 182), (cx + 174, 206)], UIColor(hex: o.pocket))
    }
}

// MARK: - 7. キャラクターの組み立てと演技

@MainActor
final class Vault {
    static let shared = Vault()
    private var models: [Animal: AnimalModel] = [:]
    private var parts: [Animal: Parts] = [:]

    struct Parts {
        var head: SCNGeometry, headShells: [SCNGeometry]
        var mouth: SCNGeometry, nose: SCNGeometry, torso: SCNGeometry, sleeve: SCNGeometry
        var paw: SCNGeometry, pawShells: [SCNGeometry], claws: SCNGeometry
        var strands: SCNGeometry, pawStrands: SCNGeometry
        var neckFur: [SCNMaterial], neckColor: V3
        var gear: [(Gear.Place, SCNGeometry)]
        var model: AnimalModel
    }

    /// 必要な動物を並列に彫刻する
    func prepare(_ animals: [Animal]) async {
        if Look.kit == nil { Look.kit = await Task.detached(priority: .userInitiated) { PixelKit.make() }.value }
        let todo = Set(animals).filter { models[$0] == nil }
        let jobs = todo.map { a in Task.detached(priority: .userInitiated) { AnimalModel.make(a) } }
        for j in jobs { let m = await j.value; models[m.animal] = m }
    }

    /// 同じ質感のパーツは1つにまとめて描画を軽くする
    private static func polish(_ g: [Gear]) -> [(Gear.Place, SCNGeometry)] {
        var groups: [String: Gear] = [:], order: [String] = []
        for p in g {
            let key = "\(p.place.rawValue)-\(p.color)-\(p.rough)-\(p.metal)-\(p.glow)-\(p.alpha)"
            if groups[key] == nil { groups[key] = p; order.append(key) } else { groups[key]?.mesh.append(p.mesh) }
        }
        return order.compactMap { k in
            guard let p = groups[k] else { return nil }
            let c = UIColor(hex: p.color, alpha: CGFloat(p.alpha))
            let m = Look.pbr(c, CGFloat(p.rough), metal: CGFloat(p.metal), emission: p.glow > 0 ? UIColor(hex: p.color) : nil, emit: CGFloat(p.glow))
            m.isDoubleSided = true
            if p.alpha < 1 { m.blendMode = .alpha; m.writesToDepthBuffer = false }
            return (p.place, Look.geometry(p.mesh, m))
        }
    }

    func get(_ a: Animal) -> Parts? {
        if let p = parts[a] { return p }
        guard let m = models[a], let kit = Look.kit else { return nil }
        func furMat(_ img: UIImage, shell: Bool) -> SCNMaterial {
            let mat = Look.pbr(img, 0.88)
            if shell {
                // 半透明のまま重ねると、層の数だけ反射が足されて白く光ってしまう。
                // 毛の無い所を抜き、残りは不透明として描く
                mat.blendMode = .replace
                mat.shaderModifiers = [.surface: CharacterRig.cutout]
            }
            return mat
        }
        let shellImgs = kit.furShells.enumerated().map { i, p in Look.pixels("fs\(i)") { p } }
        let pawImgs = kit.pawShells.enumerated().map { i, p in Look.pixels("ps\(i)") { p } }
        let base = Look.pixels("fb") { kit.furBase }
        let cloth = Look.pixels("cloth") { kit.clothBump }
        let o = Look.outfit(a)
        let skin = Look.pbr(UIColor(hex: 0x120A08), 0.45)
        let noseMat = Look.pbr(UIColor.white, 0.24, normal: Look.pixels("leather") { kit.leatherBump }, bump: 0.75, normalTile: (3, 3))
        let hairMat = Look.pbr(UIColor.white, 0.62)
        let p = Parts(
            head: Look.geometry(m.head.base, furMat(base, shell: false)),
            headShells: zip(m.head.shells, shellImgs).map { Look.geometry($0.0, furMat($0.1, shell: true)) },
            mouth: Look.geometry(m.mouth, skin),
            nose: Look.geometry(m.nose, noseMat),
            torso: Look.geometry(m.torso, Look.pbr(Look.torso(a), 0.80, normal: cloth, bump: 0.35, normalTile: (72, 36))),
            sleeve: Look.geometry(m.sleeve, Look.pbr(UIColor(hex: o.jacket), 0.80, normal: cloth, bump: 0.35)),
            paw: Look.geometry(m.paw.base, furMat(base, shell: false)),
            pawShells: zip(m.paw.shells, pawImgs).map { Look.geometry($0.0, furMat($0.1, shell: true)) },
            claws: Look.geometry(m.claws, Look.pbr(UIColor(hex: 0x1C1614), 0.3)),
            strands: Look.geometry(m.strands, hairMat),
            pawStrands: Look.geometry(m.pawStrands, hairMat),
            neckFur: [furMat(base, shell: false)] + pawImgs.map { furMat($0, shell: true) },
            neckColor: Zoo.linear(Zoo.coat(a, V3(0.3, -0.05, -0.9), V3(0, 0, -1), a == .lion ? 3 : 0, m.design)),
            gear: Vault.polish(m.gear),
            model: m)
        parts[a] = p
        return p
    }
}

@MainActor
final class CharacterRig {
    enum Mood { case idle, bet, call, check, fold, allIn, think, win, lose, peek, cover }

    let animal: Animal
    let root = SCNNode()
    private let body = SCNNode()
    private let torso = SCNNode()
    private let neck = SCNNode()        // 視線
    private let sway = SCNNode()        // 演技
    private let head = SCNNode()
    private var arms: [SCNNode] = []
    private var lids: [SCNNode] = []
    private var eyes: [SCNNode] = []
    private let order: Int
    private var stretching = false
    let headHeight: Float
    static let cutout = """
    #pragma body
    float cover = _surface.diffuse.a;
    if (cover < 0.4) { discard_fragment(); }
    _surface.diffuse = float4(_surface.diffuse.rgb / cover, 1.0);
    """
    static let neckBase = V3(0, 0.245, -0.075)

    static let headSize: Float = 0.146

    /// 「軽め」では立体の毛を消し、毛の層を1枚おきにする
    static var rich = true
    static func thin(_ root: SCNNode) {
        root.enumerateHierarchy { n, _ in if n.name == "fluff" { n.isHidden = !rich } }
    }

    init?(_ a: Animal, order: Int) {
        guard let p = Vault.shared.get(a) else { return nil }
        animal = a
        self.order = order
        let d = p.model.design
        let o = Look.outfit(a)
        let hs = CharacterRig.headSize * d.headScale
        headHeight = 0.345 + hs * (d.bigEar ? 2.2 : (a == .lion ? 1.65 : 1.35))

        root.addChildNode(body)
        torso.geometry = p.torso
        body.addChildNode(torso)

        // 首飾り
        if o.bow { body.addChildNode(CharacterRig.bowTie(UIColor(hex: o.tie), bulk: p.model.bulk)) }

        func wear(_ place: Gear.Place, on n: SCNNode) { for (k, g) in p.gear where k == place { n.addChildNode(SCNNode(geometry: g)) } }
        wear(.body, on: body)

        // 腕
        for side in [Float(1), Float(-1)] {
            let flip = SCNNode()
            flip.scale = SCNVector3(side, 1, 1)
            let pivot = V3(0.185 * p.model.bulk, 0.10, -0.10)
            let arm = SCNNode()
            arm.position = SCNVector3(pivot.x, pivot.y, pivot.z)
            let inner = SCNNode()
            inner.position = SCNVector3(-pivot.x, -pivot.y, -pivot.z)
            inner.addChildNode(SCNNode(geometry: p.sleeve))
            inner.addChildNode(CharacterRig.pawNode(p, order: order))
            let cuff = SCNNode(geometry: SCNTorus(ringRadius: 0.037, pipeRadius: 0.009))
            cuff.geometry?.materials = [Look.pbr(UIColor(hex: o.cuff), 0.7)]
            cuff.position = SCNVector3(0.151, 0.036, 0.183)
            cuff.eulerAngles = SCNVector3(Float.pi / 2, -0.55, 0)
            inner.addChildNode(cuff)
            wear(side > 0 ? .rightArm : .leftArm, on: inner)
            arm.addChildNode(inner)
            flip.addChildNode(arm)
            body.addChildNode(flip)
            arms.append(arm)
        }

        // 頭
        neck.position = SCNVector3(CharacterRig.neckBase.x, CharacterRig.neckBase.y, CharacterRig.neckBase.z)
        body.addChildNode(neck)
        neck.addChildNode(sway)
        head.position = SCNVector3(0, 0.105, 0.035)
        head.scale = SCNVector3(hs, hs, hs)
        sway.addChildNode(head)
        head.addChildNode(SCNNode(geometry: p.head))
        for (i, g) in p.headShells.enumerated() {
            let n = SCNNode(geometry: g)
            n.castsShadow = false
            n.name = i % 2 == 1 ? "fluff" : nil
            n.renderingOrder = order * 40 + 10 + i
            head.addChildNode(n)
        }
        let hair = SCNNode(geometry: p.strands)
        hair.name = "fluff"
        hair.castsShadow = false
        head.addChildNode(hair)
        head.addChildNode(SCNNode(geometry: p.mouth))
        head.addChildNode(SCNNode(geometry: p.nose))
        wear(.head, on: head)

        let ec = d.eyeCenter
        let eyeGeo = Look.geometry(Shape.iris(), Look.pbr(Look.eye(d, key: "\(a.rawValue)"), 0.55))
        // 角膜: 拡散色を持たず、映り込みだけを足す
        let wet = Look.pbr(UIColor(white: 0.23, alpha: 1), 0.04, metal: 1)
        wet.blendMode = .add
        wet.writesToDepthBuffer = false
        let corneaGeo = Look.geometry(Shape.cornea(), wet)
        let rimGeo = Look.geometry(Shape.lidRim(), Look.pbr(UIColor(hex: 0x140B0A), 0.18))
        let lidMat = Look.pbr(UIColor(red: CGFloat(d.lidColor.x), green: CGFloat(d.lidColor.y), blue: CGFloat(d.lidColor.z), alpha: 1), 0.72,
                              normal: Look.kit.map { k in Look.pixels("leather") { k.leatherBump } }, bump: 0.6, normalTile: (3, 1.5))
        lidMat.isDoubleSided = true
        let lidGeo = Look.geometry(Shape.dome(), lidMat)
        for side in [Float(1), Float(-1)] {
            let socket = SCNNode()
            socket.position = SCNVector3(ec.x * side, ec.y, ec.z)
            socket.eulerAngles = SCNVector3(-0.05, side * d.eyeTurn * .pi / 180, 0)
            let ball = SCNNode(geometry: eyeGeo)
            ball.scale = SCNVector3(d.eyeR, d.eyeR, d.eyeR)
            // 瞳がまぶたの開きの中央に来る向き
            ball.eulerAngles = SCNVector3(0.02, side * d.eyeTurn * HeadDesign.gaze * .pi / 180, 0)
            let cornea = SCNNode(geometry: corneaGeo)
            cornea.castsShadow = false
            cornea.renderingOrder = order * 40 + 38
            ball.addChildNode(cornea)
            socket.addChildNode(ball)
            // 目頭の涙丘
            let duct = SCNNode(geometry: SCNSphere(radius: CGFloat(d.eyeR * 0.13)))
            duct.geometry?.materials = [Look.pbr(UIColor(hex: 0x4A1D1B), 0.2)]
            duct.position = SCNVector3(-side * d.eyeR * 0.93, -d.eyeR * 0.10, d.eyeR * 0.42)
            socket.addChildNode(duct)
            eyes.append(ball)
            let up = SCNNode(geometry: lidGeo)
            up.scale = SCNVector3(d.eyeR * 1.035, d.eyeR * 1.035, d.eyeR * 1.035)
            up.eulerAngles = SCNVector3(d.lidUp, 0, side * d.lidRoll)
            socket.addChildNode(up)
            up.addChildNode(SCNNode(geometry: rimGeo))
            wear(.lids, on: up)
            lids.append(up)
            let low = SCNNode(geometry: lidGeo)
            low.scale = up.scale
            low.eulerAngles = SCNVector3(Float.pi + d.lidLow, 0, 0)
            low.addChildNode(SCNNode(geometry: rimGeo))
            socket.addChildNode(low)
            head.addChildNode(socket)
        }
        if a != .bear && a != .panda { addWhiskers(d) }
        startIdle()
        CharacterRig.thin(root)
    }

    static func pawNode(_ p: Vault.Parts, order: Int) -> SCNNode {
        let n = SCNNode()
        n.addChildNode(SCNNode(geometry: p.paw))
        for (i, g) in p.pawShells.enumerated() {
            let s = SCNNode(geometry: g)
            s.castsShadow = false
            s.renderingOrder = order * 40 + 5 + i
            n.addChildNode(s)
        }
        let hair = SCNNode(geometry: p.pawStrands)
        hair.name = "fluff"
        hair.castsShadow = false
        n.addChildNode(hair)
        n.addChildNode(SCNNode(geometry: p.claws))
        return n
    }

    private static func bowTie(_ c: UIColor, bulk: Float) -> SCNNode {
        let clay = Clay([
            .ball(v3(0.030, 0, 0), v3(0.030, 0.021, 0.010), k: 0.006, rot: v3(0, 12, 8), mirror: true),
            .ball(v3(0.052, 0.002, -0.003), v3(0.012, 0.026, 0.010), k: 0.012, mirror: true),
            .ball(v3(0, 0, 0.005), v3(0.010, 0.013, 0.010), k: 0.003)
        ])
        let m = clay.mesh(min: v3(-0.08, -0.04, -0.03), max: v3(0.08, 0.04, 0.03), cell: 0.0048)
        let n = SCNNode(geometry: Look.geometry(m, Look.pbr(c, 0.38)))
        n.position = SCNVector3(0, 0.158, 0.030 * bulk + 0.002)
        n.eulerAngles = SCNVector3(-0.25, 0, 0)
        return n
    }

    private func addWhiskers(_ d: HeadDesign) {
        let clay = Clay(d.blobs)
        var m = MeshData()
        let z = d.nose.z - 0.16
        for side in [Float(1), Float(-1)] {
            for k in 0..<4 {
                let root = clay.snap(V3(0.22, d.nose.y - 0.14 - Float(k % 2) * 0.07, z - Float(k) * 0.07))
                let out = V3(0.62 + Float(k) * 0.05, 0.10 - Float(k) * 0.09, -0.12)
                let pts = (0...6).map { i -> V3 in
                    let t = Float(i) / 6
                    let q = root + out * t + V3(0, -0.16 * t * t, 0)
                    return V3(q.x * side, q.y, q.z)
                }
                m.append(Shape.tube(pts, radius: { 0.0065 * (1.05 - $0) }, sides: 4))
            }
        }
        let n = SCNNode(geometry: Look.geometry(m, Look.pbr(UIColor(hex: animal == .panther ? 0x8D8A88 : 0xEDE8E0), 0.4)))
        n.castsShadow = false
        head.addChildNode(n)
        // ひげの生えぎわの黒い点
        var dots = MeshData()
        for side in [Float(1), Float(-1)] {
            for row in 0..<3 {
                for k in 0..<4 {
                    let q = clay.snap(V3(0.13 + Float(k) * 0.055, d.nose.y - 0.12 - Float(row) * 0.055 - Float(k) * 0.008, z + 0.12 - Float(k) * 0.05), lift: 0.012)
                    dots.append(Shape.ball(V3(q.x * side, q.y, q.z), V3(0.010, 0.010, 0.010), seg: 4))
                }
            }
        }
        let spots = SCNNode(geometry: Look.geometry(dots, Look.pbr(UIColor(hex: animal == .rabbit ? 0x8A6A60 : 0x120C0A), 0.7)))
        spots.castsShadow = false
        head.addChildNode(spots)
    }

    // MARK: 演技

    private func ease(_ a: SCNAction) -> SCNAction { a.timingMode = .easeInEaseOut; return a }
    private func turn(_ x: CGFloat, _ y: CGFloat, _ z: CGFloat, _ t: TimeInterval) -> SCNAction {
        ease(.rotateTo(x: x, y: y, z: z, duration: t))
    }

    private func startIdle() {
        let t = Double.random(in: 1.7...2.3)
        body.runAction(.repeatForever(.sequence([ease(.moveBy(x: 0, y: 0.005, z: 0.002, duration: t)),
                                                 ease(.moveBy(x: 0, y: -0.005, z: -0.002, duration: t))])))
        let gap = Double.random(in: 2.6...4.6)
        for lid in lids {
            let open = CGFloat(lid.eulerAngles.x), roll = CGFloat(lid.eulerAngles.z)
            lid.runAction(.repeatForever(.sequence([.wait(duration: gap),
                                                    .rotateTo(x: 0.80, y: 0, z: roll, duration: 0.07),
                                                    .rotateTo(x: open, y: 0, z: roll, duration: 0.13)])))
        }
        idleHead()
    }

    private func idleHead() {
        let a = CGFloat.random(in: 0.02...0.05), t = Double.random(in: 1.6...2.6)
        sway.runAction(.repeatForever(.sequence([turn(a, 0.05, a * 0.8, t), turn(-a * 0.6, -0.04, -a, t * 1.2), turn(0, 0, 0, t)])), forKey: "act")
    }

    /// シーン座標の点を見る
    func gaze(at world: SCNVector3, in space: SCNNode, duration: TimeInterval = 0.55) {
        guard !stretching else { return }
        let p = root.convertPosition(world, from: space)
        let dx = p.x, dy = p.y - 0.36, dz = max(0.05, p.z + 0.05)
        let yaw = max(-1.0, min(1.0, atan2(dx, dz)))
        let pitch = max(-0.45, min(0.40, -atan2(dy, (dx * dx + dz * dz).squareRoot())))
        neck.runAction(turn(CGFloat(pitch * 0.85), CGFloat(yaw * 0.8), 0, duration), forKey: "gaze")
    }

    func act(_ mood: Mood) {
        sway.removeAction(forKey: "act")
        var seq: [SCNAction] = []
        switch mood {
        case .idle: break
        case .check:
            // コンコンと卓を叩く
            seq = [turn(0.10, 0, 0, 0.16), turn(0, 0, 0, 0.25)]
            let knock = SCNAction.sequence([turn(-0.16, 0, 0, 0.12), turn(0.02, 0, 0, 0.08), turn(-0.13, 0, 0, 0.10), turn(0, 0, 0, 0.10)])
            arms[0].runAction(knock)
        case .call, .bet:
            seq = [turn(0.12, 0, 0, 0.22), turn(0, 0, 0, 0.45)]
            push(0.10, 0.3)
        case .allIn:
            seq = [turn(0.20, 0, 0, 0.35), .wait(duration: 0.5), turn(-0.10, 0, 0, 0.4), .wait(duration: 0.8), turn(0, 0, 0, 0.5)]
            push(0.17, 0.45)
        case .fold:
            seq = [turn(0.16, 0.22, 0, 0.3), turn(0.16, -0.18, 0, 0.35), turn(0.12, 0, 0, 0.3), .wait(duration: 0.8), turn(0, 0, 0, 0.6)]
        case .think:
            seq = [turn(0.10, 0.08, 0.14, 0.7), .wait(duration: 1.2), turn(-0.05, -0.08, 0.06, 0.8), .wait(duration: 0.9)]
        case .peek:
            seq = [turn(0.34, 0, 0, 0.45), .wait(duration: 0.8), turn(0, 0, 0, 0.5)]
        case .cover:
            // 手札を両前足で隠して、相手をにらむ
            seq = [turn(-0.10, 0, 0, 0.15), .wait(duration: 1.6), turn(0.05, 0.10, 0, 0.2), turn(0.05, -0.10, 0, 0.2), turn(0, 0, 0, 0.4)]
            for a in arms {
                a.runAction(.sequence([ease(.moveBy(x: -0.075, y: 0.012, z: 0.125, duration: 0.18)), .wait(duration: 2.0),
                                       ease(.moveBy(x: 0.075, y: -0.012, z: -0.125, duration: 0.45))]))
            }
        case .win:
            seq = [turn(-0.22, 0, 0.08, 0.3), turn(-0.10, 0.10, -0.08, 0.3), turn(-0.22, -0.10, 0.08, 0.3), turn(-0.08, 0, 0, 0.4), .wait(duration: 0.7), turn(0, 0, 0, 0.5)]
            for (i, a) in arms.enumerated() {
                _ = i
                a.runAction(.sequence([turn(-0.55, 0, 0.18, 0.35), .wait(duration: 0.9), turn(0, 0, 0, 0.5)]))
            }
        case .lose:
            seq = [turn(0.38, 0, 0.10, 0.8), .wait(duration: 1.4), turn(0, 0, 0, 0.9)]
        }
        let total = seq.reduce(0) { $0 + $1.duration }
        sway.runAction(.sequence(seq), forKey: "act")
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((total + 0.05) * 1_000_000_000))
            self?.idleHead()
        }
    }

    // MARK: 首のばし

    /// 体の付け根から `end` まで伸びる毛むくじゃらの首
    static func neckNodes(_ a: Animal, order: Int) -> (node: SCNNode, update: (V3, V3, V3) -> Void)? {
        guard let p = Vault.shared.get(a) else { return nil }
        let node = SCNNode()
        let layers = p.neckFur.enumerated().map { i, _ -> SCNNode in
            let n = SCNNode()
            n.castsShadow = i == 0
            n.renderingOrder = i == 0 ? 0 : order * 40 + 5 + i
            node.addChildNode(n)
            return n
        }
        let c = p.neckColor, bulk = p.model.bulk
        return (node, { from, mid, to in
            let pts = (0...22).map { k -> V3 in
                // 襟元からいったん真上へ伸び、弧を描いて頭へ向かう
                let t = Float(k) / 22, u = 1 - t
                let up = from + V3(0, min(0.24, vlen(mid - from) * 0.8), 0)
                return from * (u * u * u) + up * (3 * u * u * t) + mid * (3 * u * t * t) + to * (t * t * t)
            }
            let length = zip(pts, pts.dropFirst()).reduce(Float(0)) { $0 + vlen($1.1 - $1.0) }
            for (i, n) in layers.enumerated() {
                let f = Float(i) / Float(max(1, layers.count - 1))
                var m = Shape.tube(pts, radius: { t in (0.066 - 0.018 * sin(t * .pi) + 0.032 * exp(-t * 9)) * bulk + f * 0.013 }, sides: 16)
                for k in 0..<m.count { m.uv[k * 2] *= 3; m.uv[k * 2 + 1] *= max(1, length / 0.12) }
                let g = i == 0 ? Float(0.55) : 0.66 + 0.6 * f
                m.col.reserveCapacity(m.count * 4)
                for _ in 0..<m.count { m.col += [min(1, c.x * g), min(1, c.y * g), min(1, c.z * g), 1] }
                n.geometry = Look.geometry(m, p.neckFur[i])
            }
        })
    }

    /// 首を伸ばして `cards` をのぞき込む(座標は space 基準)
    func stretch(headAt: V3, cards: V3, in space: SCNNode) {
        guard !stretching, let tube = CharacterRig.neckNodes(animal, order: order) else { return }
        stretching = true
        neck.removeAction(forKey: "gaze")
        func local(_ v: V3) -> V3 {
            let q = root.convertPosition(SCNVector3(v.x, v.y, v.z), from: space)
            return V3(q.x, q.y, q.z)
        }
        let base = CharacterRig.neckBase, goal = local(headAt) - V3(0, 0.10, 0), look = local(cards)
        body.addChildNode(tube.node)
        let grow = 1.1, hold = 1.7, back = 0.42
        let start = Date()
        Task { [weak self] in
            while let self, self.root.parent != nil {
                let t = Date().timeIntervalSince(start)
                if t > grow + hold + back { break }
                var k: Float
                if t < grow {
                    let u = Float(t / grow) - 1
                    k = 1 + 2.2 * u * u * u + 1.2 * u * u        // 少し行き過ぎて戻る
                } else if t < grow + hold { k = 1 } else {
                    let u = Float((t - grow - hold) / back)
                    k = 1 - u * u
                }
                k = max(0, k)
                let wob = sin(Float(t) * 7) * 0.02 * min(1, k)
                let end = base + (goal - base) * k + V3(0, sin(min(1, k) * .pi) * 0.10, 0)
                let mid = (base + end) * 0.5 + V3(wob, 0.26 * min(1, k), 0)
                tube.update(base + V3(0, -0.05, 0.035), mid, end + V3(0, 0.02, 0))
                let d = look - (end + V3(0, 0.10, 0))
                let flat = (d.x * d.x + d.z * d.z).squareRoot()
                let sniff = t > grow && t < grow + hold ? sin(Float(t - grow) * 6) * 0.16 : 0
                let q = smooth(0.1, 0.9, k)
                SCNTransaction.begin()
                SCNTransaction.animationDuration = 0
                self.neck.position = SCNVector3(end.x, end.y, end.z)
                self.neck.eulerAngles = SCNVector3(min(1.15, -atan2(d.y, max(0.02, flat))) * q, (atan2(d.x, d.z) + sniff) * q, 0)
                SCNTransaction.commit()
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            guard let self else { return }
            tube.node.removeFromParentNode()
            self.neck.position = SCNVector3(base.x, base.y, base.z)
            self.neck.eulerAngles = SCNVector3(0, 0, 0)
            self.stretching = false
        }
    }

    /// 1人称で振り返ったときに見せる、頭のない自分の体
    func hideHead() { neck.isHidden = true }

    private func push(_ d: CGFloat, _ t: TimeInterval) {
        arms[0].runAction(.sequence([ease(.moveBy(x: -0.03, y: 0.015, z: d, duration: t)), .wait(duration: 0.12), ease(.moveBy(x: 0.03, y: -0.015, z: -d, duration: t * 1.3))]))
        body.runAction(.sequence([ease(.moveBy(x: 0, y: -0.008, z: d * 0.35, duration: t)), .wait(duration: 0.15), ease(.moveBy(x: 0, y: 0.008, z: -d * 0.35, duration: t * 1.4))]))
    }
}

// MARK: - 8. 会場

/// 照明の強さ(開発中は起動引数 -tkey 0.2 のように変えて比較できる)
@MainActor
enum Tune {
    static let key = value("tkey", 1)
    static let fill = value("tfill", 1)
    static let rim = value("trim", 1)
    static let env = value("tenv", 1)
    static let white = value("twhite", 1.0)
    static let exposure = value("texp", 99)        // 99 = 会場ごとの設定

    private static func value(_ k: String, _ d: CGFloat) -> CGFloat {
        #if DEBUG
        if let v = UserDefaults.standard.string(forKey: k), let x = Double(v) { return CGFloat(x) }
        #endif
        return d
    }
}

nonisolated enum Venue: Int, Codable, CaseIterable, Sendable, Identifiable {
    case bar = 0, casino, beach
    var id: Int { rawValue }
    var title: String { ["古びたバー", "カジノVIPルーム", "リゾート地の海辺"][rawValue] }
    var subtitle: String { ["灯りを落とした雨の夜、煙とネオン", "摩天楼を見下ろす特別室", "抜ける青空、白い砂浜と碧い海"][rawValue] }
    /// 自動露出は画面の平均を明るめに揃えるため、夜の会場ほど下げて雰囲気を保つ
    var exposure: CGFloat { [-1.3, -1.4, 0.0][rawValue] }
    /// 手札をのぞくときの紙の明るさ(会場の明るさに合わせる)
    var peekCard: CGFloat { [0.78, 0.74, 0.60][rawValue] }
    /// その紙にのる灯りの色
    var peekTint: Int { [0xFFE6C4, 0xFFEFD8, 0xFFFFFF][rawValue] }
    var icon: String { ["wineglass", "crown", "beach.umbrella"][rawValue] }
}

/// 会場計算用のピクセル素材
nonisolated struct VenuePixels: Sendable {
    var maps: [String: PixelMap] = [:]

    static func make(_ v: Venue) -> VenuePixels {
        var m: [String: PixelMap] = [:]
        func wood(_ base: V3, _ dark: V3, planks: Int, seed: Int) -> PixelMap {
            PixelMap.color(256, 256) { x, y in
                let pw = 256 / planks, id = x / pw
                let off = Noise.hash(id, seed) * 256
                let edge = Float(min(x % pw, pw - 1 - x % pw))
                let g = Noise.fbm(Float(x) / 5, (Float(y) + off) / 46, octaves: 3, seed: seed + id)
                let ring = sin((g * 9 + Float(x) * 0.05) * 3) * 0.5 + 0.5
                var c = mixv(dark, base, clamp01(g * 0.75 + ring * 0.3))
                c *= 0.78 + 0.40 * Noise.hash(id, seed + 9)
                let joint = abs((Float(y) + off * 3).truncatingRemainder(dividingBy: 256) - 128)
                return c * (edge < 1 || joint < 1 ? 0.25 : (edge < 2 ? 0.7 : 1))
            }
        }
        /// 環境光(映り込み)用の全天球画像
        func sky(_ f: (Float, Float) -> V3) -> PixelMap {
            PixelMap.color(256, 128) { x, y in f(Float(x) / 256, 1 - Float(y) / 128 * 2) }
        }
        func blob(_ u: Float, _ h: Float, _ cu: Float, _ ch: Float, _ r: Float) -> Float {
            var du = abs(u - cu); if du > 0.5 { du = 1 - du }
            let d = ((du * 4) * (du * 4) + (h - ch) * (h - ch)).squareRoot()
            return smooth(r, r * 0.3, d)
        }
        switch v {
        case .bar:
            m["floor"] = wood(Zoo.rgb(0x6A4526), Zoo.rgb(0x2C1A0E), planks: 4, seed: 11)
            m["panel"] = wood(Zoo.rgb(0x5A331A), Zoo.rgb(0x23120A), planks: 2, seed: 31)
            m["brick"] = PixelMap.color(256, 256) { x, y in
                let row = y / 32, sx = x + (row % 2) * 32
                let bx = sx % 64, by = y % 32
                let e = Float(min(bx, 63 - bx, by, 31 - by))
                let id = Noise.hash((sx / 64) % 4, row, 5)
                let n = Noise.fbm(Float(x) / 9, Float(y) / 9, octaves: 3, seed: 6)
                let b = mixv(Zoo.rgb(0x5B2A1D), Zoo.rgb(0x8A4B34), id * 0.6 + n * 0.5)
                return mixv(Zoo.rgb(0x2C2622), b, smooth(1, 3.2, e + n * 1.6)) * (0.65 + n * 0.5)
            }
            m["brickN"] = PixelMap.bump(256, 256, strength: 2.2) { x, y in
                let row = y / 32, sx = x + (row % 2) * 32
                let bx = sx % 64, by = y % 32
                return smooth(0.5, 4, Float(min(bx, 63 - bx, by, 31 - by))) + Noise.value(Float(x) / 3, Float(y) / 3, seed: 2) * 0.4
            }
            m["env"] = sky { u, h in
                var c = mixv(Zoo.rgb(0x140B07), Zoo.rgb(0x3A2414), smooth(-0.8, 0.8, h))
                c += Zoo.rgb(0xFFC67A) * (blob(u, h, 0.5, 0.9, 0.35) + blob(u, h, 0.25, 0.25, 0.10) + blob(u, h, 0.62, 0.3, 0.12) + blob(u, h, 0.85, 0.35, 0.10))
                c += Zoo.rgb(0x6FA8D8) * blob(u, h, 0.05, 0.15, 0.22) * 0.8
                return c
            }
        case .casino:
            m["floor"] = PixelMap.color(256, 256) { x, y in
                let fx = Float(x) / 256 * 2 * .pi, fy = Float(y) / 256 * 2 * .pi
                let a = cos(fx * 2) + cos(fy * 2), b = cos(fx * 4) * cos(fy * 4)
                let n = Noise.hash(x, y, 8) * 0.16 + 0.88
                var c = Zoo.rgb(0x4A0C16)
                if abs(a) < 0.12 { c = Zoo.rgb(0xA9803A) }
                else if a > 1.35 { c = Zoo.rgb(0x8C6526) }
                else if a < -1.2 { c = Zoo.rgb(0x1B1230) }
                else if abs(b) < 0.10 { c = Zoo.rgb(0x6C1A24) }
                return c * n
            }
            m["marble"] = PixelMap.color(256, 256) { x, y in
                let n = Noise.fbm(Float(x) / 42, Float(y) / 42, octaves: 5, period: 6, seed: 12)
                let vein = abs(sin((Float(x) / 256 + Float(y) / 256 + n * 1.4) * .pi * 2))
                return mixv(Zoo.rgb(0xB88A3C), mixv(Zoo.rgb(0x17120F), Zoo.rgb(0x2C2420), n), smooth(0.0, 0.09, vein))
            }
            m["panel"] = wood(Zoo.rgb(0x5A2616), Zoo.rgb(0x2A0E08), planks: 1, seed: 44)
            m["env"] = sky { u, h in
                var c = mixv(Zoo.rgb(0x1A0709), Zoo.rgb(0x4A2A18), smooth(-0.9, 0.7, h))
                let k = blob(u, h, 0.5, 0.95, 0.4) + blob(u, h, 0.15, 0.4, 0.13) + blob(u, h, 0.38, 0.4, 0.10) + blob(u, h, 0.64, 0.4, 0.10) + blob(u, h, 0.86, 0.4, 0.13)
                c += Zoo.rgb(0xFFDDA0) * k
                return c
            }
        case .beach:
            m["sand"] = PixelMap.color(256, 256) { x, y in
                let n = Noise.fbm(Float(x) / 20, Float(y) / 20, octaves: 4, period: 13, seed: 15)
                return mixv(Zoo.rgb(0xD9C09A), Zoo.rgb(0xF6E6C8), n) * (0.86 + 0.2 * Noise.hash(x, y, 4))
            }
            m["sandN"] = PixelMap.bump(256, 256, strength: 5) { x, y in
                let n = Noise.fbm(Float(x) / 16, Float(y) / 16, octaves: 3, period: 16, seed: 25)
                return n + 0.16 * sin((Float(y) / 256 * 14 + n * 1.2) * 2 * .pi)
            }
            m["water"] = PixelMap.bump(256, 256, strength: 6) { x, y in
                Noise.fbm(Float(x) / 32, Float(y) / 11, octaves: 4, period: 8, seed: 35)
            }
            m["deck"] = wood(Zoo.rgb(0xC49A6C), Zoo.rgb(0x7E5A38), planks: 4, seed: 51)
            m["sky"] = PixelMap.color(256, 512) { x, y in
                // 地平線の近くほど細かく刻む(画面に入るのは低い空だけなので)
                let t = 1 - Float(y) / 511 * 2
                return VenuePixels.daySky(Float(x) / 256, t * abs(t))
            }
            // 入道雲の帯
            m["cloud"] = PixelMap(1536, 288) { x, y in
                let up = 1 - Float(y) / 287                          // 0 = 水平線
                func dense(_ x: Float, _ y: Float) -> Float {
                    let n = Noise.fbm(x / 74, y / 46, octaves: 6, period: 1000, seed: 64)
                    let big = Noise.value(x / 210, 3.5, seed: 66)    // 雲の塊ごとの高さ
                    return n + 0.50 * (big - 0.45) - 0.55 * max(0, (1 - y / 287) - 0.16 - big * 0.34)
                }
                let fx = Float(x), fy = Float(y)
                let n = dense(fx, fy)
                let a = smooth(0.50, 0.60, n) * smooth(0.035, 0.10, up) * smooth(1.0, 0.80, up)
                if a <= 0 { return (1, 1, 1, 0) }
                let light = clamp01(0.62 + (n - dense(fx + 9, fy - 13)) * 4.2)
                let c = mixv(Zoo.rgb(0xA6C0DA), Zoo.rgb(0xFFFDF8), light)
                return (c.x, c.y, c.z, a * (0.80 + 0.20 * light))
            }
            m["env"] = sky { u, h in
                mixv(VenuePixels.daySky(u, h), Zoo.rgb(h > 0 ? 0xE4EDF0 : 0xE6D6B4), 0.32) + Zoo.rgb(0xFFF6E0) * blob(u, h, 0.60, 0.72, 0.20)
            }
        }
        return VenuePixels(maps: m)
    }

    /// 真昼の空。h は -1(真下)〜1(真上)
    static func daySky(_ u: Float, _ h: Float) -> V3 {
        let k = clamp01(h)
        var c = mixv(Zoo.rgb(0xCDEBF6), Zoo.rgb(0x86C9EE), smooth(0, 0.07, k))
        c = mixv(c, Zoo.rgb(0x3E97DC), smooth(0.05, 0.22, k))
        c = mixv(c, Zoo.rgb(0x1C63B8), smooth(0.2, 0.8, k))
        if h < 0 { c = mixv(Zoo.rgb(0x9CCFD6), Zoo.rgb(0xB8A88C), smooth(0, -0.4, h)) }
        return c
    }
}

@MainActor
final class VenueSet {
    let root = SCNNode()
    let venue: Venue
    private let px: VenuePixels
    static let floorY: Float = -0.78
    /// 自分の側からの補助光(振り返るときと手札をのぞくときだけ弱める)
    private(set) var fill: SCNNode?
    func dimFill(_ on: Bool) { fill?.light?.intensity = fillPower * (on ? 0.4 : 1) }
    /// 手札をのぞく間は、目の前のカードが白く飛ばない強さまで落とす
    func peekFill(_ on: Bool) { fill?.light?.intensity = on ? min(fillPower, VenueSet.lumens * 1.5) : fillPower }
    private var fillPower: CGFloat = 0

    static func load(_ v: Venue) async -> VenueSet {
        let p = await Task.detached(priority: .userInitiated) { VenuePixels.make(v) }.value
        return VenueSet(v, p)
    }

    init(_ v: Venue, _ p: VenuePixels) {
        venue = v
        px = p
        switch v {
        case .bar: buildBar()
        case .casino: buildCasino()
        case .beach: buildBeach()
        }
    }

    func tex(_ k: String) -> UIImage { Look.pixels("v\(venue.rawValue)\(k)") { px.maps[k] ?? PixelMap(1, 1) { _, _ in (1, 1, 1, 1) } } }

    // MARK: 部品

    @discardableResult
    private func add(_ g: SCNGeometry, _ m: SCNMaterial, _ x: Float, _ y: Float, _ z: Float, to parent: SCNNode? = nil,
                     rot: (Float, Float, Float) = (0, 0, 0), shadow: Bool = false) -> SCNNode {
        g.materials = [m]
        let n = SCNNode(geometry: g)
        n.position = SCNVector3(x, y, z)
        n.eulerAngles = SCNVector3(rot.0, rot.1, rot.2)
        n.castsShadow = shadow
        (parent ?? root).addChildNode(n)
        return n
    }
    private func box(_ w: CGFloat, _ h: CGFloat, _ d: CGFloat, _ c: CGFloat = 0) -> SCNBox {
        SCNBox(width: w, height: h, length: d, chamferRadius: c)
    }

    /// SceneKit の点光源は距離の2乗で弱まり、1000 でも 1m 先はかなり明るい。
    /// そこで「1m 先での明るさ」(白い面がちょうど白く見える = 1)で指定できるようにする。
    static let lumens: CGFloat = 12.6

    @discardableResult
    private func omni(_ hex: Int, _ power: CGFloat, _ x: Float, _ y: Float, _ z: Float, reach: CGFloat) -> SCNNode {
        let l = SCNLight()
        l.type = .omni
        l.color = UIColor(hex: hex)
        l.intensity = power * VenueSet.lumens * (z > 1 ? Tune.fill : Tune.rim)
        l.attenuationStartDistance = 0
        l.attenuationEndDistance = reach
        l.attenuationFalloffExponent = 2
        let n = SCNNode()
        n.light = l
        n.position = SCNVector3(x, y, z)
        root.addChildNode(n)
        if z > 1 && fill == nil { fill = n; fillPower = l.intensity }
        return n
    }

    /// 卓を照らす主照明
    private func keyLight(_ hex: Int, _ power: CGFloat, _ x: Float, _ y: Float, _ z: Float, inner: CGFloat, outer: CGFloat) {
        let l = SCNLight()
        l.type = .spot
        l.color = UIColor(hex: hex)
        l.intensity = power * VenueSet.lumens * Tune.key
        l.spotInnerAngle = inner
        l.spotOuterAngle = outer
        l.attenuationStartDistance = 0
        l.attenuationEndDistance = 7
        l.attenuationFalloffExponent = 1
        l.castsShadow = true
        l.shadowMode = .forward
        l.shadowMapSize = CGSize(width: 2048, height: 2048)
        l.shadowSampleCount = 16
        l.shadowRadius = 6
        l.shadowBias = 1
        l.shadowColor = UIColor(white: 0, alpha: 0.72)
        l.zNear = 0.2
        l.zFar = 8
        let n = SCNNode()
        n.light = l
        n.position = SCNVector3(x, y, z)
        n.look(at: SCNVector3(0, 0, -0.05))
        root.addChildNode(n)
    }

    private func flicker(_ n: SCNNode, _ low: CGFloat) {
        n.runAction(.repeatForever(.sequence([.fadeOpacity(to: low, duration: 0.09), .fadeOpacity(to: 1, duration: 0.14),
                                              .fadeOpacity(to: (low + 1) / 2, duration: 0.2), .fadeOpacity(to: 1, duration: 0.11)])))
    }

    static func softDot() -> UIImage {
        Look.image("dot") {
            Canvas.image(64, 64, opaque: false) { g in
                g.glow(32, 32, 32, [(0, 1), (0.12, 0.80), (0.25, 0.50), (0.4, 0.25), (0.55, 0.11), (0.72, 0.035), (0.88, 0.006), (1, 0)].map { ($0.0, UIColor(white: 1, alpha: $0.1)) })
            }
        }
    }

    private func halo(_ hex: Int, _ size: CGFloat, _ alpha: CGFloat, _ x: Float, _ y: Float, _ z: Float, to parent: SCNNode? = nil) {
        let m = Look.glow(VenueSet.softDot(), 1, add: true)
        m.multiply.contents = UIColor(hex: hex)
        let n = add(SCNPlane(width: size, height: size), m, x, y, z, to: parent)
        n.opacity = alpha
        n.constraints = [SCNBillboardConstraint()]
    }

    private func dust(_ hex: Int, rate: CGFloat, size: CGFloat, life: CGFloat, box b: (CGFloat, CGFloat, CGFloat), at p: SCNVector3,
                      alpha: CGFloat, rise: Float, add: Bool) {
        let s = SCNParticleSystem()
        s.particleImage = VenueSet.softDot()
        s.birthRate = rate
        s.particleLifeSpan = life
        s.particleLifeSpanVariation = life * 0.4
        s.particleSize = size
        s.particleSizeVariation = size * 0.6
        s.particleColor = UIColor(hex: hex, alpha: alpha)
        s.particleVelocity = 0.03
        s.particleVelocityVariation = 0.04
        s.spreadingAngle = 180
        s.acceleration = SCNVector3(0, rise, 0)
        s.emitterShape = SCNBox(width: b.0, height: b.1, length: b.2, chamferRadius: 0)
        s.birthLocation = .volume
        s.blendMode = add ? .additive : .alpha
        s.isLightingEnabled = false
        s.warmupDuration = 8
        let fade = CAKeyframeAnimation()
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.3, 0.7, 1]
        fade.duration = CFTimeInterval(life)
        s.propertyControllers = [.opacity: SCNParticlePropertyController(animation: fade)]
        let n = SCNNode()
        n.position = p
        n.addParticleSystem(s)
        root.addChildNode(n)
    }

    private func bottle(_ i: Int, _ d: inout Dice) -> SCNNode {
        let glass = [0x3B1E08, 0x0F2E16, 0x6A3A0A, 0x8E5A18, 0x20343C, 0x5A0E12, 0xA88E4A][i % 7]
        let r = d.range(0.030, 0.043), h = d.range(0.17, 0.25)
        let prof: [(r: Float, y: Float)] = [(0, 0), (r, 0.002), (r, h * 0.62), (r * 0.86, h * 0.72), (r * 0.36, h * 0.84), (r * 0.32, h * 1.16), (r * 0.40, h * 1.17), (r * 0.40, h * 1.22), (0, h * 1.22)]
        let m = Look.pbr(UIColor(hex: glass), 0.07, emission: UIColor(hex: glass), emit: 0.30)
        let n = SCNNode(geometry: Look.geometry(Shape.lathe(prof, sides: 14), m))
        let label = SCNNode(geometry: SCNCylinder(radius: CGFloat(r * 1.02), height: CGFloat(h * 0.26)))
        label.geometry?.materials = [Look.pbr(UIColor(hex: [0xD9C9A2, 0x1A1512, 0xB99A4A, 0xE6E0D0][i % 4]), 0.8)]
        label.position = SCNVector3(0, h * 0.32, 0)
        n.addChildNode(label)
        n.castsShadow = false
        return n
    }

    /// 布のドレープ
    /// tie を渡すと、房掛けの高さで外側(±1)へ絞った形になる
    private func drape(_ w: Float, _ h: Float, folds: Float, depth: Float, _ m: SCNMaterial, tie: Float = 0) -> SCNNode {
        let mesh = Shape.sheet(nx: Int(folds * 10), nz: tie == 0 ? 6 : 28) { u, v in
            let a = u * folds * 2 * .pi
            let d = (v - 0.60) / (v < 0.60 ? 0.30 : 0.17), pinch = tie == 0 ? 0 : 0.52 * exp(-d * d)
            return V3((u - 0.5) * w * (1 - pinch) + tie * pinch * w * 0.40, (0.5 - v) * h, (sin(a) + 0.3 * sin(a * 2.3 + 1)) * depth * (0.7 + 0.3 * v))
        }
        m.isDoubleSided = true
        return SCNNode(geometry: Look.geometry(mesh, m))
    }

    private func picture(_ i: Int, _ w: CGFloat, _ h: CGFloat) -> SCNNode {
        let img = Look.image("pic\(i)") {
            Canvas.image(256, 256) { g in
                let sets: [(Int, Int, Int)] = [(0x3B4A3A, 0xC79A54, 0x1E1712), (0x5B3A2A, 0xD8B98A, 0x20140F), (0x22344A, 0xB0C4CC, 0x141A22)]
                let s = sets[i % 3]
                g.vertical(0, 0, 256, 256, [(0, UIColor(hex: s.1)), (0.55, UIColor(hex: s.0)), (1, UIColor(hex: s.2))])
                g.disc(176, 78, 24, UIColor(hex: 0xF1DDB0, alpha: 0.85))
                g.poly([(0, 180), (60, 110), (110, 168), (160, 120), (256, 190), (256, 256), (0, 256)], UIColor(hex: s.2))
            }
        }
        let n = SCNNode()
        let f = SCNNode(geometry: box(w, h, 0.05, 0.012))
        f.geometry?.materials = [Look.pbr(UIColor(hex: 0x8C6A2C), 0.38, metal: 0.85)]
        let p = SCNNode(geometry: SCNPlane(width: w - 0.10, height: h - 0.10))
        p.geometry?.materials = [Look.pbr(img, 0.5)]
        p.position = SCNVector3(0, 0, 0.027)
        n.addChildNode(f)
        n.addChildNode(p)
        return n
    }

    // MARK: 古びたバー

    private func buildBar() {
        let y0 = VenueSet.floorY
        let brick = Look.pbr(tex("brick"), 0.9, normal: tex("brickN"), bump: 1, tile: (4, 2))
        let panel = Look.pbr(tex("panel"), 0.42, tile: (8, 1))
        let dark = Look.pbr(tex("panel"), 0.35, tile: (3, 1))
        add(SCNPlane(width: 12, height: 10), Look.pbr(tex("floor"), 0.48, tile: (6, 5)), 0, y0, 0, rot: (-.pi / 2, 0, 0))
        // 正面: カウンターとボトル棚
        add(SCNPlane(width: 10, height: 3.6), brick, 0, y0 + 1.8, -3.55)
        add(box(4.6, 1.02, 0.55, 0.02), panel, 0, y0 + 0.51, -2.50)
        add(box(4.9, 0.07, 0.75, 0.03), Look.pbr(tex("panel"), 0.12, tile: (5, 1)), 0, y0 + 1.05, -2.47)
        add(SCNCylinder(radius: 0.022, height: 4.6), Look.pbr(UIColor(hex: 0xB98A3A), 0.2, metal: 1), 0, y0 + 0.22, -2.12, rot: (0, 0, .pi / 2))
        add(box(4.3, 2.2, 0.06), Look.pbr(UIColor(hex: 0x3A2A1C), 0.42, metal: 0.7), 0, y0 + 1.95, -3.50)
        var d = Dice(5)
        for s in 0..<3 {
            let y = y0 + 1.22 + Float(s) * 0.44
            add(box(4.3, 0.035, 0.24, 0.006), dark, 0, y, -3.36)
            add(box(4.2, 0.012, 0.02), Look.glow(UIColor(hex: 0xFFA550), 0.75), 0, y + 0.024, -3.46)
            var x: Float = -2.02
            while x < 2.02 {
                if d.next() > 0.12 {
                    let b = bottle(Int(d.next() * 28), &d)
                    b.position = SCNVector3(x, y + 0.018, -3.34 + d.range(-0.03, 0.03))
                    root.addChildNode(b)
                }
                x += d.range(0.10, 0.155)
            }
        }
        for x in [Float(-2.25), 2.25] { add(box(0.16, 2.6, 0.32, 0.015), dark, x, y0 + 1.5, -3.38) }
        add(box(4.8, 0.22, 0.40, 0.03), dark, 0, y0 + 2.70, -3.36)
        // スツール
        for k in 0..<4 {
            let x = -1.6 + Float(k) * 1.05
            add(SCNCylinder(radius: 0.17, height: 0.07), Look.pbr(UIColor(hex: 0x5A1A16), 0.45), x, y0 + 0.74, -1.98)
            add(SCNCylinder(radius: 0.022, height: 0.7), Look.pbr(UIColor(hex: 0x8A6A34), 0.3, metal: 0.9), x, y0 + 0.36, -1.98)
        }
        // 左右の壁
        for s in [Float(-1), 1] {
            add(SCNPlane(width: 10, height: 3.6), brick, s * 3.3, y0 + 1.8, 0, rot: (0, -s * .pi / 2, 0))
            add(box(0.05, 0.95, 10), panel, s * 3.27, y0 + 0.47, 0)
            add(box(0.10, 0.06, 10, 0.01), dark, s * 3.25, y0 + 0.97, 0)
        }
        // 自分の背後の壁(振り返ったときに見える)
        add(SCNPlane(width: 10, height: 3.6), brick, 0, y0 + 1.8, 4.3, rot: (0, .pi, 0))
        add(box(10, 0.95, 0.05), panel, 0, y0 + 0.47, 4.27)
        add(box(10, 0.06, 0.10, 0.01), dark, 0, y0 + 0.97, 4.25)
        add(box(1.15, 2.25, 0.08, 0.01), dark, -1.1, y0 + 1.12, 4.24)
        add(box(0.92, 2.05, 0.05, 0.01), panel, -1.1, y0 + 1.05, 4.20)
        add(SCNPlane(width: 0.56, height: 0.62), Look.glow(UIColor(hex: 0x2C4A66), 0.8), -1.1, y0 + 1.60, 4.17, rot: (0, .pi, 0))
        add(SCNSphere(radius: 0.03), Look.pbr(UIColor(hex: 0xB98A3A), 0.25, metal: 1), -0.74, y0 + 1.0, 4.15)
        for x in [Float(-2.3), 0.35, 2.0] {
            add(SCNSphere(radius: 0.06), Look.glow(UIColor(hex: 0xFFA850), 1.3), x, y0 + 1.75, 4.15)
            halo(0xFF9434, 1.7, 0.36, x, y0 + 1.75, 4.10)
        }
        // ネオンサイン
        let neon = Look.image("neon") {
            Canvas.image(512, 256, opaque: false) { g in
                for (w, a) in [(30, 0.10), (18, 0.18), (10, 0.35)] as [(CGFloat, CGFloat)] {
                    g.line(UIBezierPath(roundedRect: CGRect(x: 30, y: 30, width: 452, height: 196), cornerRadius: 50), w, UIColor(hex: 0xFF3A5E, alpha: a))
                }
                g.line(UIBezierPath(roundedRect: CGRect(x: 30, y: 30, width: 452, height: 196), cornerRadius: 50), 6, UIColor(hex: 0xFFB0BE))
                let f = Look.serif(118, .black)
                for k in 1...4 { g.text("BAR", 256 + CGFloat(k), 128, f, UIColor(hex: 0x3AC8FF, alpha: 0.22)); g.text("BAR", 256 - CGFloat(k), 128, f, UIColor(hex: 0x3AC8FF, alpha: 0.22)) }
                g.text("BAR", 256, 128, f, UIColor(hex: 0xC8F2FF))
            }
        }
        let sign = add(SCNPlane(width: 1.15, height: 0.575), Look.glow(neon, 1.15, add: true), -2.99, y0 + 1.66, -2.62, rot: (0, .pi / 2 - 0.45, 0))
        flicker(sign, 0.75)
        halo(0xFF3A6A, 2.4, 0.20, -2.95, y0 + 1.66, -2.62)
        for (i, z) in [Float(-1.35), 0.2].enumerated() {
            let p = picture(i, 0.62, 0.5)
            p.position = SCNVector3(-3.24, y0 + 1.75, z)
            p.eulerAngles = SCNVector3(0, Float.pi / 2, 0)
            root.addChildNode(p)
        }
        // 右: 雨の夜の窓
        let win = Look.image("rain") {
            Canvas.image(256, 256) { g in
                g.vertical(0, 0, 256, 256, [(0, UIColor(hex: 0x0E1B2E)), (0.7, UIColor(hex: 0x1D3A56)), (1, UIColor(hex: 0x0B1622))])
                var q = Dice(9)
                for _ in 0..<16 {
                    let c = [0xFFB45A, 0x6FC3FF, 0xFF6A6A, 0xFFE2A8][Int(q.next() * 4)]
                    let r = CGFloat(q.range(10, 30)), x = CGFloat(q.range(0, 256)), y = CGFloat(q.range(110, 230))
                    g.glow(x, y, r, [(0, UIColor(hex: c, alpha: 0.75)), (0.7, UIColor(hex: c, alpha: 0.45)), (1, UIColor(hex: c, alpha: 0))])
                }
                for _ in 0..<110 {
                    let x = CGFloat(q.range(0, 256)), y = CGFloat(q.range(0, 256)), l = CGFloat(q.range(3, 18))
                    g.stroke([(x, y), (x, y + l)], 1.2, UIColor(white: 1, alpha: CGFloat(q.range(0.10, 0.35))))
                }
            }
        }
        for z in [Float(-2.35), -0.95] {
            add(SCNPlane(width: 1.15, height: 1.3), Look.glow(win, 0.55), 3.27, y0 + 1.85, z, rot: (0, -.pi / 2, 0))
            for k in [Float(-0.6), 0, 0.6] { add(box(0.06, 1.4, 0.05), dark, 3.25, y0 + 1.85, z + k) }
            for k in [Float(-0.68), 0, 0.68] { add(box(0.06, 0.05, 1.25), dark, 3.25, y0 + 1.85 + k, z) }
        }
        // 天井の梁と電球
        add(SCNPlane(width: 12, height: 10), Look.pbr(tex("panel"), 0.9, tile: (6, 3)), 0, y0 + 3.3, 0, rot: (.pi / 2, 0, 0))
        for z in [Float(-2.6), -1.3, 0.2] { add(box(7, 0.20, 0.16, 0.01), dark, 0, y0 + 3.1, z) }
        for (x, y, z) in [(-1.95, 1.00, -2.1), (-0.72, 1.13, -2.3), (0.62, 1.08, -2.3), (1.80, 0.98, -2.1), (-2.5, 1.35, -0.9), (2.5, 1.4, -0.9)] as [(Float, Float, Float)] {
            add(SCNCylinder(radius: 0.004, height: CGFloat(2.4 - y)), Look.pbr(UIColor(hex: 0x0A0908), 0.8), x, y + (2.4 - y) / 2 + 0.05, z)
            add(SCNCylinder(radius: 0.017, height: 0.05), Look.pbr(UIColor(hex: 0x9A7432), 0.3, metal: 1), x, y + 0.055, z)
            add(SCNSphere(radius: 0.036), Look.glow(UIColor(hex: 0xFFB45E), 1.5), x, y, z)
            halo(0xFF9434, 0.62, 0.34, x, y, z)
        }
        // 卓上のランプ
        let shade: [(r: Float, y: Float)] = [(0.30, 0), (0.29, 0.05), (0.18, 0.16), (0.05, 0.22), (0.035, 0.30)]
        let sm = Look.pbr(UIColor(hex: 0x12382A), 0.25)
        sm.isDoubleSided = true
        add(Look.geometry(Shape.lathe(shade, sides: 32), sm), sm, 0, 1.42, 0)

        keyLight(0xFFCE98, 2.7, 0, 1.85, 0.05, inner: 30, outer: 88)
        omni(0xFFC288, 2.4, 0, 1.6, 2.3, reach: 8)
        omni(0xFF9640, 0.55, -0.9, 1.15, -1.85, reach: 6)
        omni(0xFF9640, 0.55, 0.9, 1.15, -1.85, reach: 6)
        omni(0xFF2F60, 1.0, -2.35, 0.9, -1.9, reach: 6)
        omni(0x4A98FF, 0.85, 2.3, 1.1, -1.4, reach: 6)
        dust(0xBFA58A, rate: 5, size: 0.55, life: 12, box: (4.5, 1.2, 3), at: SCNVector3(0, 0.7, -1.4), alpha: 0.045, rise: 0.003, add: false)
        dust(0xFFDCA8, rate: 16, size: 0.006, life: 9, box: (2.2, 1.3, 2), at: SCNVector3(0, 0.7, 0), alpha: 0.6, rise: 0.001, add: true)
    }

    // MARK: カジノVIPルーム

    private func buildCasino() {
        let y0 = VenueSet.floorY
        let gold = Look.pbr(UIColor(hex: 0xD9A84A), 0.22, metal: 1)
        let frameGold = Look.pbr(UIColor(hex: 0x8A6428), 0.45, metal: 0.8)
        let velvet = { Look.pbr(UIColor(hex: 0x6A0A18), 0.78) }
        let panel = Look.pbr(tex("panel"), 0.22, tile: (4, 1))
        let marble = Look.pbr(tex("marble"), 0.24, tile: (1, 2))
        add(SCNPlane(width: 12, height: 10), Look.pbr(tex("floor"), 0.92, tile: (9, 7.5)), 0, y0, 0, rot: (-.pi / 2, 0, 0))
        // 正面: 夜景の大窓
        let city = Look.image("city") {
            Canvas.image(2048, 1024) { g in
                g.vertical(0, 0, 2048, 1024, [(0, UIColor(hex: 0x04060F)), (0.45, UIColor(hex: 0x101632)), (0.72, UIColor(hex: 0x3B2A4C)), (0.9, UIColor(hex: 0x7A4A4E)), (1, UIColor(hex: 0x4A2E3A))])
                var q = Dice(21)
                // 奥ほど小さく、もやに溶ける4層のビル群
                for layer in 0..<4 {
                    let near = CGFloat(layer) / 3
                    let tone = [0x33294A, 0x201F3C, 0x12142A, 0x080A17][layer]
                    let ww = 3 + 3.5 * near, wh = 3.5 + 4.5 * near, gx = ww * 1.9, gy = wh * 2.0
                    var x: CGFloat = -30
                    while x < 2070 {
                        let w = CGFloat(q.range(46, 96)) * (1 + near * 0.9), h = CGFloat(q.range(210, 620)) * (1 - near * 0.22), top = 1024 - h
                        g.vertical(x, top, w, h, [(0, UIColor(hex: tone)), (1, UIColor(hex: [0x6A4452, 0x40304A, 0x1E1C34, 0x0C0E1C][layer]))])
                        let crown = q.next()
                        if crown > 0.80 { g.rect(x + w * 0.22, top - 26, w * 0.56, 26, UIColor(hex: tone)); g.rect(x + w / 2 - 1.5, top - 74, 3, 50, UIColor(hex: tone)); g.glow(x + w / 2, top - 74, 9, [(0, UIColor(hex: 0xFF5A4A)), (1, UIColor(hex: 0xFF3A2A, alpha: 0))]) }
                        else if crown > 0.62 { g.rect(x, top, w, 3, UIColor(hex: [0x6FD0FF, 0xFFC86A, 0xFF7AB0][Int(crown * 100) % 3], alpha: 0.9)) }
                        let warm = q.next() > 0.35, busy = q.range(0.25, 0.68)
                        var wy = top + 10
                        while wy < 1018 {
                            var wx = x + 6
                            let floorOn = q.next() < 0.12     // 階ごと灯っているフロア
                            while wx < x + w - ww - 4 {
                                if floorOn || q.next() < busy {
                                    let c = warm ? [0xFFD08A, 0xFFBE6A, 0xFFE6BC][Int(q.next() * 3)] : [0xDCE8FF, 0xB8D4FF, 0xFFF0D8][Int(q.next() * 3)]
                                    g.rect(wx, wy, ww, wh, UIColor(hex: c, alpha: CGFloat(q.next() * q.next()) * 0.85 + 0.08))
                                }
                                wx += gx
                            }
                            wy += gy
                        }
                        x += w + CGFloat(q.range(-14, 26)) * (1 + near)
                    }
                    if layer < 3 { g.vertical(0, 620, 2048, 404, [(0, UIColor(hex: 0x8A5560, alpha: 0)), (1, UIColor(hex: 0x9A6260, alpha: 0.30))]) }
                }
                // 街路の光だまり
                for _ in 0..<34 {
                    let c = [0xFFB45A, 0xFFD89A, 0xFF7A5A, 0x9AC8FF][Int(q.next() * 4)]
                    g.glow(CGFloat(q.range(0, 2048)), CGFloat(q.range(940, 1020)), CGFloat(q.range(14, 46)), [(0, UIColor(hex: c, alpha: 0.6)), (1, UIColor(hex: c, alpha: 0))])
                }
            }
        }
        add(SCNPlane(width: 5.0, height: 2.5), Look.glow(city, 1.1), 0, y0 + 1.80, -3.9)
        for k in 0..<4 { add(box(0.045, 2.7, 0.06), frameGold, -2.1 + Float(k) * 1.4, y0 + 1.75, -3.55) }
        add(box(5.4, 0.06, 0.08), frameGold, 0, y0 + 0.62, -3.55)
        add(box(5.4, 0.62, 0.20, 0.01), panel, 0, y0 + 0.31, -3.55)
        for s in [Float(-1), 1] {
            let c = drape(1.30, 3.1, folds: 9, depth: 0.075, velvet(), tie: s)
            c.position = SCNVector3(s * 2.05, y0 + 1.6, -3.32)
            root.addChildNode(c)
            let tie = add(SCNTorus(ringRadius: 0.30, pipeRadius: 0.03), gold, s * 2.32, y0 + 1.29, -3.30, rot: (0.12, 0, s * 0.22))
            tie.scale = SCNVector3(0.92, 1.3, 0.42)
            // 大理石の柱
            for z in [Float(-3.05), -0.9] {
                add(SCNCylinder(radius: 0.19, height: 3.2), marble, s * 3.0, y0 + 1.6, z)
                add(SCNCylinder(radius: 0.25, height: 0.14), gold, s * 3.0, y0 + 0.07, z)
                add(SCNTorus(ringRadius: 0.20, pipeRadius: 0.035), gold, s * 3.0, y0 + 2.75, z)
                add(SCNTorus(ringRadius: 0.20, pipeRadius: 0.028), gold, s * 3.0, y0 + 0.20, z)
            }
            // 側壁
            add(SCNPlane(width: 10, height: 3.6), panel, s * 3.5, y0 + 1.8, 0, rot: (0, -s * .pi / 2, 0))
            for z in [Float(-2.0), 0.2] {
                let c2 = drape(1.5, 2.9, folds: 8, depth: 0.06, velvet())
                c2.position = SCNVector3(s * 3.36, y0 + 1.6, z)
                c2.eulerAngles = SCNVector3(0, -s * .pi / 2, 0)
                root.addChildNode(c2)
            }
            let p = picture(s < 0 ? 1 : 2, 0.8, 0.62)
            p.position = SCNVector3(s * 3.22, y0 + 1.85, -2.0)
            p.eulerAngles = SCNVector3(0, -s * .pi / 2, 0)
            root.addChildNode(p)
            // 壁付けの灯り
            for z in [Float(-2.72), -1.28] {
                add(SCNCylinder(radius: 0.045, height: 0.20), Look.glow(UIColor(hex: 0xFFDFA8), 1.9), s * 3.15, y0 + 1.95, z)
                add(SCNCylinder(radius: 0.055, height: 0.03), gold, s * 3.15, y0 + 1.84, z)
                halo(0xFFB860, 0.9, 0.45, s * 3.1, y0 + 1.95, z)
            }
        }
        add(SCNPlane(width: 12, height: 10), Look.pbr(UIColor(hex: 0x1E1210), 0.6), 0, y0 + 3.3, 0, rot: (.pi / 2, 0, 0))
        // 自分の背後の壁と両開きの扉
        add(SCNPlane(width: 10, height: 3.6), panel, 0, y0 + 1.8, 4.3, rot: (0, .pi, 0))
        add(box(2.0, 2.5, 0.06, 0.01), gold, 0, y0 + 1.25, 4.26)
        for s in [Float(-1), 1] {
            add(box(0.92, 2.38, 0.06, 0.02), Look.pbr(tex("panel"), 0.3), s * 0.475, y0 + 1.19, 4.22)
            add(SCNCylinder(radius: 0.016, height: 0.5), gold, s * 0.10, y0 + 1.15, 4.15)
            let c3 = drape(1.5, 3.0, folds: 8, depth: 0.06, velvet())
            c3.position = SCNVector3(s * 2.0, y0 + 1.6, 4.15)
            root.addChildNode(c3)
            add(SCNCylinder(radius: 0.045, height: 0.20), Look.glow(UIColor(hex: 0xFFDFA8), 1.5), s * 1.17, y0 + 1.95, 4.15)
            halo(0xFFB860, 1.6, 0.42, s * 1.17, y0 + 1.95, 4.08)
        }
        // シャンデリア
        for (cx, cz, sc) in [(-1.35, -2.4, 0.8), (1.35, -2.4, 0.8), (0, 0.05, 1.15)] as [(Float, Float, Float)] {
            let ch = SCNNode()
            ch.position = SCNVector3(cx, sc > 1 ? 1.62 : 1.00, cz)
            ch.scale = SCNVector3(sc, sc, sc)
            root.addChildNode(ch)
            let crystal = Look.pbr(UIColor(hex: 0xFFF4DC), 0.04, metal: 0.2, emission: UIColor(hex: 0xFFD79A), emit: 0.9)
            for (r, y, n) in [(0.34, 0.0, 16), (0.24, 0.14, 12), (0.13, 0.26, 8)] as [(Float, Float, Int)] {
                add(SCNTorus(ringRadius: CGFloat(r), pipeRadius: 0.011), gold, 0, y, 0, to: ch)
                for k in 0..<n {
                    let a = Float(k) / Float(n) * 2 * .pi
                    add(SCNSphere(radius: 0.016), crystal, cos(a) * r, y - 0.045, sin(a) * r, to: ch)
                    add(SCNSphere(radius: 0.011), crystal, cos(a) * r, y - 0.082, sin(a) * r, to: ch)
                    if k % 2 == 0 { add(SCNCapsule(capRadius: 0.011, height: 0.06), Look.glow(UIColor(hex: 0xFFE2AE), 2.4), cos(a) * r, y + 0.045, sin(a) * r, to: ch) }
                }
            }
            add(SCNCylinder(radius: 0.012, height: 1.6), gold, 0, 0.90, 0, to: ch)
            halo(0xFFC878, 1.9 * CGFloat(sc), 0.42, cx, sc > 1 ? 1.7 : 1.08, cz)
        }
        // 奥のルーレット卓
        add(SCNCylinder(radius: 0.42, height: 0.10), panel, -1.55, 0.02, -2.75)
        add(SCNCylinder(radius: 0.34, height: 0.03), gold, -1.55, 0.09, -2.75)
        add(SCNCylinder(radius: 0.16, height: 0.80), panel, -1.55, -0.40, -2.75)

        keyLight(0xFFE8CA, 2.7, 0, 1.95, 0.15, inner: 50, outer: 110)
        omni(0xFFE2C0, 5.0, 0, 1.6, 2.3, reach: 8)
        omni(0xFFB45C, 2.2, -1.9, 1.25, -1.8, reach: 6)
        omni(0xFFB45C, 2.2, 1.9, 1.25, -1.8, reach: 6)
        omni(0x8A94FF, 0.9, 0, 1.5, -2.2, reach: 6)
        dust(0xFFE2B0, rate: 9, size: 0.005, life: 9, box: (2.4, 1.3, 2), at: SCNVector3(0, 0.8, 0), alpha: 0.5, rise: 0.001, add: true)
    }

    // MARK: リゾート地の海辺

    private func scroll(_ p: SCNMaterialProperty, _ sx: Float, _ sy: Float, dx: Float, dy: Float, _ sec: Double) {
        let a = SCNMatrix4MakeScale(sx, sy, 1)
        var b = a
        b.m41 = dx
        b.m42 = dy
        let anim = CABasicAnimation(keyPath: "contentsTransform")
        anim.fromValue = NSValue(scnMatrix4: a)
        anim.toValue = NSValue(scnMatrix4: b)
        anim.duration = sec
        anim.repeatCount = .infinity
        p.addAnimation(anim, forKey: "scroll")
    }

    private func palm(_ x: Float, _ z: Float, _ h: Float, lean: Float, seed: Int) {
        var d = Dice(seed)
        let y0 = VenueSet.floorY
        let trunk = Look.pbr(UIColor(hex: 0x8C7355), 0.95)
        let pts = (0...16).map { i -> V3 in
            let t = Float(i) / 16
            return V3(x + lean * t * t, y0 - 0.1 + h * t, z + lean * 0.2 * t)
        }
        let mesh = Shape.tube(pts, radius: { (0.10 - 0.045 * $0) * (1 + 0.10 * abs(sin($0 * 60))) }, sides: 10)
        add(Look.geometry(mesh, trunk), trunk, 0, 0, 0)
        let leafImg = Look.image("frond") {
            Canvas.image(512, 128, opaque: false) { g in
                for k in 0..<62 {
                    let u = CGFloat(k) / 62, x = 14 + u * 480, len = 58 * sin(.pi * min(1, u * 0.86 + 0.14)) + 5
                    for s in [CGFloat(-1), 1] {
                        g.poly([(x - 4, 64), (x + 5, 64), (x + 34, 64 + s * len)], UIColor(hex: k % 2 == 0 ? 0x3C7429 : 0x5C9A38))
                    }
                }
                g.stroke([(4, 64), (504, 64)], 5, UIColor(hex: 0xA3B455))
            }
        }
        let lm = Look.pbr(leafImg, 0.6)
        lm.isDoubleSided = true
        lm.blendMode = .alpha
        let top = pts[16]
        for k in 0..<13 {
            let a = Float(k) / 13 * 2 * .pi + d.range(-0.2, 0.2), len = d.range(1.0, 1.4), up = d.range(0.05, 0.6), droop = d.range(0.9, 1.35)
            let leaf = Shape.sheet(nx: 12, nz: 2) { u, v in
                let w = (v - 0.5) * 0.44, r = u * len
                return V3(r, up * u * 1.2 - droop * u * u - abs(v - 0.5) * 0.18, w)
            }
            let n = add(Look.geometry(leaf, lm), lm, top.x, top.y, top.z, rot: (0, a, 0))
            n.runAction(.repeatForever(.sequence([.rotateBy(x: 0, y: 0, z: 0.05, duration: 2.2), .rotateBy(x: 0, y: 0, z: -0.05, duration: 2.6)])))
        }
    }

    private func buildBeach() {
        let y0 = VenueSet.floorY
        // 空のドーム
        let dome = Shape.sheet(nx: 32, nz: 48) { u, v in
            let a = (u - 0.5) * 2 * Float.pi, t = 1 - v * 2, e = asin(t * abs(t)) * 0.998
            return V3(sin(a) * cos(e), sin(e), -cos(a) * cos(e)) * 60
        }
        let sm = Look.glow(tex("sky"), 1, twoSided: true)
        sm.writesToDepthBuffer = false
        add(Look.geometry(dome, sm), sm, 0, 0, 0).renderingOrder = -100
        // 雲。ごくゆっくり流れる
        let band = Shape.sheet(nx: 48, nz: 6) { u, v in
            let a = (u - 0.5) * 2.9, e = (1 - v) * 0.255 - 0.006
            return V3(sin(a) * cos(e), sin(e), -cos(a) * cos(e)) * 80
        }
        let cm = Look.glow(tex("cloud"), 1, twoSided: true)
        cm.blendMode = .alpha
        cm.writesToDepthBuffer = false
        let clouds = add(Look.geometry(band, cm), cm, 0, 0, 0)
        clouds.renderingOrder = -90
        clouds.runAction(.repeatForever(.sequence([.rotateBy(x: 0, y: 0.05, z: 0, duration: 90), .rotateBy(x: 0, y: -0.05, z: 0, duration: 90)])))
        // 島影。遠いほど青くかすむ
        let hill = Look.image("hill") {
            Canvas.image(64, 128) { g in
                g.vertical(0, 0, 64, 128, [(0, UIColor(hex: 0x4E8F72)), (0.6, UIColor(hex: 0x74AE98)), (1, UIColor(hex: 0xA9D3D0))])
            }
        }
        for (x, w, h) in [(-22, 15, 2.6), (-31, 12, 3.6), (27, 18, 2.2)] as [(Float, Float, Float)] {
            let m = Shape.sheet(nx: 40, nz: 1) { u, v in
                V3((u - 0.5) * w, (1 - v) * h * sin(.pi * u) * (0.62 + 0.5 * Noise.value(u * 7, x, seed: 3) + 0.10 * Noise.value(u * 31, x, seed: 5)), 0)
            }
            let im = Look.glow(hill, 0.9, twoSided: true)
            add(Look.geometry(m, im), im, x, y0 - 0.1, -52)
        }
        // 海。沖の藍から波打ち際の碧へ
        let sea = Look.image("sea") {
            Canvas.image(512, 1024) { g in
                g.vertical(0, 0, 512, 1024, [(0, UIColor(hex: 0x0F5C9E)), (0.55, UIColor(hex: 0x1277B4)), (0.78, UIColor(hex: 0x189CC0)), (0.90, UIColor(hex: 0x35C0C6)), (0.97, UIColor(hex: 0x7FE0D2)), (1, UIColor(hex: 0xC4F2E4))])
                var q = Dice(17)
                // 浅瀬に透ける岩場と砂地
                for _ in 0..<46 {
                    let y = CGFloat(q.range(640, 985)), r = CGFloat(q.range(10, 34)), dark = q.next() > 0.45
                    g.glow(CGFloat(q.range(0, 512)), y, r, [(0, UIColor(hex: dark ? 0x0B5F86 : 0x9BEFE0, alpha: 0.34)), (1, UIColor(hex: dark ? 0x0B5F86 : 0x9BEFE0, alpha: 0))])
                }
            }
        }
        let water = Look.pbr(sea, 0.16, normal: tex("water"), bump: 0.5, normalTile: (34, 26))
        add(SCNPlane(width: 120, height: 56), water, 0, y0 - 0.06, -31.4, rot: (-.pi / 2, 0, 0))
        scroll(water.normal, 34, 26, dx: 0.4, dy: 1, 14)
        // 水面のきらめき
        let glint = Look.image("glint") {
            Canvas.image(512, 512, opaque: false) { g in
                var q = Dice(33)
                for _ in 0..<1500 {
                    let y = CGFloat(q.next()) * 512, x = 256 + CGFloat(q.range(-1, 1) * q.range(0.3, 1)) * 240
                    let w = CGFloat(q.range(2, 7)) * (0.5 + y / 512)
                    g.shape(UIBezierPath(ovalIn: CGRect(x: x - w / 2, y: y, width: w, height: 0.9 + y / 420)), UIColor(hex: 0xFFFFFF, alpha: max(0.04, 0.75 * (1 - abs(x - 256) / 250))))
                }
            }
        }
        let gn = add(SCNPlane(width: 34, height: 50), Look.glow(glint, 0.8, add: true), 6, y0 - 0.05, -29.8, rot: (-.pi / 2, 0, 0))
        gn.runAction(.repeatForever(.sequence([.fadeOpacity(to: 0.55, duration: 1.1), .fadeOpacity(to: 1, duration: 1.3)])))
        // 沖のヨット
        for (x, z, k, yaw) in [(6.6, -27, 1.0, 0.5), (-5.6, -41, 0.9, -0.4)] as [(Float, Float, Float, Float)] {
            let b = SCNNode()
            b.position = SCNVector3(x, y0 - 0.02, z)
            b.scale = SCNVector3(k, k, k)
            b.eulerAngles = SCNVector3(0, yaw, 0)
            root.addChildNode(b)
            let hull = Look.pbr(UIColor(hex: 0xF4F6F6), 0.4), cloth = Look.pbr(UIColor(hex: 0xFFFFFF), 0.9)
            cloth.isDoubleSided = true
            add(SCNSphere(radius: 1), hull, 0, 0.05, 0, to: b).scale = SCNVector3(0.95, 0.16, 0.26)
            add(SCNCylinder(radius: 0.018, height: 2.3), hull, 0, 1.25, 0, to: b)
            for (w, h) in [(0.78, 1.95), (-0.62, 1.60)] as [(Float, Float)] {
                let sail = Shape.sheet(nx: 8, nz: 8) { u, v in V3((0.03 + u * v * abs(w)) * (w < 0 ? -1 : 1), 0.28 + (1 - v) * h, 0.12 * sin(.pi * u) * v) }
                add(Look.geometry(sail, cloth), cloth, 0, 0, 0, to: b)
            }
            b.runAction(.repeatForever(.sequence([.moveBy(x: 0.9, y: 0.02, z: 0, duration: 22), .moveBy(x: -0.9, y: -0.02, z: 0, duration: 22)])))
        }
        // 砂浜(手前へゆるく上る)
        let sand = Shape.sheet(nx: 40, nz: 28, uvScale: 1) { u, v in
            let x = (u - 0.5) * 26, z = -5.2 + v * 13
            let wet = smooth(-5.2, -2.6, z)
            return V3(x, y0 - 0.16 + wet * 0.13 + (Noise.value(x * 0.8 + 50, z * 0.8 + 50, seed: 4) - 0.5) * 0.09 * wet * smooth(0.9, 2.2, abs(x) + abs(z) * 0.4), z)
        }
        let sandM = Look.pbr(tex("sand"), 0.95, normal: tex("sandN"), bump: 0.8, tile: (13, 7))
        sandM.diffuse.intensity = 0.66      // 日なたで白く飛ばさない
        add(Look.geometry(sand, sandM), sandM, 0, 0, 0)
        // 波打ち際
        let foam = Look.image("foam") {
            Canvas.image(1024, 128, opaque: false) { g in
                var q = Dice(41)
                for _ in 0..<1500 {
                    let x = CGFloat(q.next()) * 1024
                    let line = 88 + 16 * sin(x / 1024 * 6 * .pi) + 9 * sin(x / 1024 * 22 * .pi)
                    let back = CGFloat(q.next() * q.next())
                    let r = CGFloat(q.range(1.5, 6)) * (1 - back * 0.6)
                    g.disc(x, line - back * 78, r, UIColor(hex: 0xFFFFFF, alpha: 0.62 * (1 - back)))
                }
            }
        }
        for (k, z) in [Float(-3.95), -4.7, -6.3].enumerated() {
            let fm = Look.pbr(foam, 0.7)
            fm.blendMode = .alpha
            fm.writesToDepthBuffer = false
            let n = add(SCNPlane(width: 26, height: 1.5), fm, Float(k) * 1.3 - 1, y0 - 0.045 + Float(k) * 0.006, z, rot: (-.pi / 2 + 0.03, 0, 0))
            let t = 3.4 + Double(k) * 0.7
            let go = SCNAction.moveBy(x: 0.1, y: 0.015, z: 0.55, duration: t), back = SCNAction.moveBy(x: -0.1, y: -0.015, z: -0.55, duration: t * 1.2)
            go.timingMode = .easeInEaseOut
            back.timingMode = .easeInEaseOut
            n.runAction(.repeatForever(.sequence([.group([go, .fadeOpacity(to: 1, duration: t)]), .group([back, .fadeOpacity(to: 0.45, duration: t * 1.2)])])))
        }
        // 円形デッキ
        add(SCNCylinder(radius: 2.05, height: 0.10), Look.pbr(tex("deck"), 0.7, tile: (3, 3)), 0, y0 - 0.02, 0.1)
        // ヤシの木
        palm(-3.7, -2.3, 2.75, lean: 0.7, seed: 3)
        palm(4.1, -2.7, 2.85, lean: -0.7, seed: 5)
        palm(5.6, -4.0, 3.2, lean: 0.5, seed: 12)
        // 左奥の岬
        for (x, z, w, h) in [(-9.6, -11.0, 4.6, 0.55), (-12.5, -12.5, 5.0, 0.8)] as [(Float, Float, Float, Float)] {
            let spit = add(SCNSphere(radius: 1), Look.pbr(tex("sand"), 0.95, tile: (6, 3)), x, y0 - 0.08, z)
            spit.scale = SCNVector3(w, h, 1.7)
        }
        palm(-8.2, -11.0, 3.3, lean: 0.9, seed: 8)
        palm(-9.6, -11.4, 3.9, lean: -0.5, seed: 21)
        palm(-11.0, -11.2, 3.2, lean: -1.0, seed: 34)
        // 支柱と電球の飾り
        let post = Look.pbr(UIColor(hex: 0x8A6A48), 0.85)
        let posts = [V3(-2.1, 1.28, -1.55), V3(2.1, 1.28, -1.55), V3(2.3, 1.34, 1.5), V3(-2.3, 1.34, 1.5)]
        for p in posts { add(SCNCylinder(radius: 0.032, height: CGFloat(p.y - y0)), post, p.x, (p.y + y0) / 2, p.z) }
        for (a, b) in [(posts[0], posts[1]), (posts[0], posts[3]), (posts[1], posts[2])] {
            let pts = (0...22).map { i -> V3 in
                let t = Float(i) / 22
                return mixv(a, b, t) + V3(0, -0.24 * 4 * t * (1 - t), 0)
            }
            let wire = Look.pbr(UIColor(hex: 0x14100C), 0.8)
            add(Look.geometry(Shape.tube(pts, radius: { _ in 0.005 }, sides: 5), wire), wire, 0, 0, 0)
            for i in stride(from: 1, to: 22, by: 2) {
                // 昼なので灯っていないガラス球
                add(SCNSphere(radius: 0.027), Look.pbr(UIColor(hex: 0xF6EBD2), 0.12), pts[i].x, pts[i].y - 0.04, pts[i].z)
            }
        }
        // 奥のパラソルとデッキチェア
        for (x, c) in [(-3.1, 0xE9E0CC), (3.0, 0xE05A48)] as [(Float, Int)] {
            add(SCNCylinder(radius: 0.022, height: 1.9), post, x, y0 + 0.95, -1.2)
            let um = Look.pbr(UIColor(hex: c), 0.85)
            um.isDoubleSided = true
            add(Look.geometry(Shape.lathe([(0.95, 0), (0.55, 0.20), (0, 0.32)], sides: 8), um), um, x, y0 + 1.65, -1.2)
            add(box(0.55, 0.06, 1.2, 0.02), Look.pbr(UIColor(hex: 0xEDE4D2), 0.9), x + 0.1, y0 + 0.28, -1.1, rot: (0, 0.3, 0))
        }

        // 高い位置の太陽(向こう側から射して輪郭と砂浜を照らす)
        // 平行光は強さの単位が違うので、遠くに置いた点光源を太陽にする
        let l = SCNLight()
        l.type = .omni
        l.color = UIColor(hex: 0xFFF4DE)
        l.intensity = 0.7 * 40 * 40 * VenueSet.lumens * Tune.rim
        l.attenuationStartDistance = 0
        l.attenuationEndDistance = 4000
        l.attenuationFalloffExponent = 2
        let ln = SCNNode()
        ln.light = l
        ln.position = SCNVector3(13.4, 31, -21.7)       // 約40m先
        root.addChildNode(ln)
        // 頭上の布ごしのやわらかい光と、砂からの照り返し
        keyLight(0xFFF6E6, 0.9, 0.3, 1.95, 0.7, inner: 60, outer: 125)
        omni(0xFFF3E2, 3.0, 0, 1.6, 2.3, reach: 8)
    }
}

// MARK: - 9. 対戦データ(端末間でやりとりする形)

nonisolated struct PlayerInfo: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var name: String
    var animal: Animal
    var isCPU = false
    var connected = true
}

nonisolated struct RoomRules: Codable, Equatable, Sendable {
    var startChips = 2000
    var venue: Venue = .bar
    var level: CPULevel = .normal
    var blindUpEvery = 10       // 0 = 上げない
    var turnSeconds = 30        // 0 = 無制限

    static let chipRange = 500...10000

    func blinds(hand: Int) -> (small: Int, big: Int) {
        let base = max(10, startChips / 50 / 10 * 10)
        let steps = [1.0, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 96, 128]
        let lv = blindUpEvery > 0 ? min(steps.count - 1, (hand - 1) / blindUpEvery) : 0
        let big = max(10, Int(Double(base) * steps[lv]) / 10 * 10)
        return (big / 2, big)
    }
}

nonisolated enum ActKind: String, Codable, Sendable {
    case fold = "フォールド", check = "チェック", call = "コール", bet = "ベット", raise = "レイズ", allIn = "オールイン"
}

nonisolated enum TableEvent: Codable, Equatable, Sendable {
    case sync
    case deal
    case turn
    case action(seat: Int, kind: ActKind, amount: Int)
    case collect
    case street
    case reveal
    case award([PotShare])
    case handEnd
    case gameOver
}

nonisolated struct SeatView: Codable, Equatable, Identifiable, Sendable {
    var id: Int                 // 席番号
    var player: PlayerInfo
    var chips: Int
    var bet: Int
    var hasCards: Bool
    var folded: Bool
    var allIn: Bool
    var out: Bool
    var last: ActKind?
    var revealed: [Card] = []   // ショーダウンで公開された手札だけが入る
    var handName: String?
}

/// 1人分の視点で切り出した卓の状態。他人の手札は決して含めない。
nonisolated struct Snapshot: Codable, Equatable, Sendable {
    var seq = 0
    var event: TableEvent = .sync
    var hand = 0
    var small = 0
    var big = 0
    var street: Street = .preflop
    var dealer = 0
    var toAct: Int?
    var secondsLeft: Double?
    var board: [Card] = []
    var pot = 0
    var seats: [SeatView] = []
    var mySeat = 0
    var myHole: [Card] = []
    var legal: LegalActions?
    var ranking: [String] = []  // 1位から
    var rules = RoomRules()

    var me: SeatView? { seats.indices.contains(mySeat) ? seats[mySeat] : nil }
}

nonisolated enum UpMessage: Codable, Sendable {
    case hello(version: Int, token: String, name: String, animal: Animal)
    case profile(name: String, animal: Animal)
    case act(turn: Int, action: PlayerAction)
    case emote(target: Int)
    case ping
    case bye
}

nonisolated enum DownMessage: Codable, Sendable {
    case lobby(players: [PlayerInfo], rules: RoomRules, you: String)
    case table(Snapshot)
    case emote(from: Int, to: Int)     // 首のばし。見た目だけで、手札の情報は含まない
    case refused(String)
    case closed
}

// MARK: - 10. 通信(同じWi-Fi / テザリング内で直接つなぐ)

/// 部屋コード = ホストのIPアドレス+ポート番号を7文字に変換したもの
nonisolated enum RoomCode {
    static let version = 1
    private static let abc = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    private static let basePort: UInt16 = 47810
    private static let mask: UInt64 = 0x2D5A6B3C9

    static func port(_ i: Int) -> UInt16 { basePort + UInt16(i & 7) }

    static func encode(ip: String, portIndex: Int) -> String? {
        let p = ip.split(separator: ".").compactMap { UInt64($0) }
        guard p.count == 4, p.allSatisfy({ $0 < 256 }) else { return nil }
        var v = ((p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]) << 3 | UInt64(portIndex & 7)) ^ mask
        var s: [Character] = []
        for _ in 0..<7 { s.append(abc[Int(v & 31)]); v >>= 5 }
        return String(s)
    }

    static func decode(_ code: String) -> (ip: String, port: UInt16)? {
        let c = code.uppercased().filter { abc.contains($0) }
        guard c.count == 7 else { return nil }
        var v: UInt64 = 0
        for ch in c.reversed() { v = v << 5 | UInt64(abc.firstIndex(of: ch) ?? 0) }
        v ^= mask
        let ip = v >> 3
        return ("\(ip >> 24 & 255).\(ip >> 16 & 255).\(ip >> 8 & 255).\(ip & 255)", port(Int(v & 7)))
    }

    static func localIP() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        var cur = list
        while let p = cur {
            defer { cur = p.pointee.ifa_next }
            guard let sa = p.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: p.pointee.ifa_name)
            var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN)) != nil else { continue }
            let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            found[name] = String(decoding: bytes, as: UTF8.self)
        }
        // Wi-Fi → テザリングの親機 の順
        return found["en0"] ?? found["bridge100"] ?? found.first { $0.key.hasPrefix("bridge") }?.value
    }
}

/// 長さ付きJSONを送受信する1本の接続
@MainActor
final class Link {
    let connection: NWConnection
    var onData: ((Data) -> Void)?
    var onReady: (() -> Void)?
    var onWaiting: (() -> Void)?
    var onClose: (() -> Void)?
    var lastHeard = Date()
    private var buffer = Data()
    private var closed = false

    init(_ c: NWConnection) { connection = c }

    static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        return NWParameters(tls: nil, tcp: tcp)
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch state {
                case .ready: self.lastHeard = Date(); self.onReady?(); self.receive()
                case .waiting: self.onWaiting?()
                case .failed, .cancelled: self.finish()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data { self.lastHeard = Date(); self.buffer.append(data); self.drain() }
                if done || error != nil { self.finish() } else if !self.closed { self.receive() }
            }
        }
    }

    private func drain() {
        while buffer.count >= 4 {
            let n = buffer.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            guard n > 0, n < 262_144 else { finish(); return }
            guard buffer.count >= 4 + n else { return }
            let body = Data(buffer.dropFirst(4).prefix(n))
            buffer = Data(buffer.dropFirst(4 + n))
            onData?(body)
        }
    }

    func send<T: Encodable>(_ v: T, then: (@Sendable () -> Void)? = nil) {
        guard !closed, let body = try? JSONEncoder().encode(v) else { return }
        let n = UInt32(body.count)
        var d = Data([UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)])
        d.append(body)
        connection.send(content: d, completion: .contentProcessed { _ in then?() })
    }

    /// 最後のメッセージを送り切ってから閉じる
    func sendAndClose<T: Encodable>(_ v: T) {
        let c = connection
        send(v) { c.cancel() }
    }

    func finish() {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose?()
        onData = nil; onReady = nil; onClose = nil; onWaiting = nil
    }
}

// MARK: - 11. 進行役(ホスト)と参加者

@MainActor
final class GameHub: ObservableObject {
    enum Screen { case title, join, lobby, table }
    enum Role { case solo, host, guest }

    @Published var screen: Screen = .title
    @Published var role: Role = .solo
    @Published var myName: String { didSet { UserDefaults.standard.set(myName, forKey: "name"); profileChanged() } }
    @Published var myAnimal: Animal { didSet { UserDefaults.standard.set(myAnimal.rawValue, forKey: "animal"); profileChanged() } }
    @Published var players: [PlayerInfo] = []
    @Published var rules = RoomRules() { didSet { if role != .guest { saveRules(); broadcastLobby() } } }
    @Published var roomCode: String?
    @Published var notice: String?
    @Published var connecting = false
    @Published var reconnecting = false
    @Published var snapshot: Snapshot?
    @Published var deadline: Date?

    static let maxPlayers = 6
    /// 卓の演出担当へ渡す
    var onSnapshot: ((Snapshot) -> Void)?
    var onEmote: ((Int, Int) -> Void)?
    @Published var emoteReady = true
    private var emoteSide = false
    private var emotedAt: [Int: Date] = [:]

    private(set) var myID = UUID().uuidString
    private let token: String

    // ホスト用
    private var listener: NWListener?
    private var portIndex = 0
    private var links: [String: Link] = [:]         // playerID → 接続
    private var tokens: [String: String] = [:]      // token → playerID
    private var lobbyLinks: [ObjectIdentifier: Link] = [:]
    private var gameTask: Task<Void, Never>?
    private var pending: (turn: Int, action: PlayerAction)?
    private var turnID = 0
    private var seq = 0
    private var last: [Int: ActKind] = [:]
    private var collected = false
    private var revealed = false
    private var ranking: [String] = []
    private var handNo = 0
    private var engine: HoldemEngine?
    private var currentDeadline: Date?
    private var gamePlayers: [PlayerInfo] = []
    // 参加者用
    private var uplink: Link?
    private var hostAddress: (ip: String, port: UInt16)?
    private var retryTask: Task<Void, Never>?
    private var pulse: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        if let t = d.string(forKey: "token") { token = t } else {
            token = UUID().uuidString
            d.set(token, forKey: "token")
        }
        myAnimal = Animal(rawValue: d.object(forKey: "animal") as? Int ?? 1) ?? .fox
        myName = d.string(forKey: "name") ?? "プレイヤー"
        if let data = d.data(forKey: "rules"), let r = try? JSONDecoder().decode(RoomRules.self, from: data) { rules = r }
        startPulse()
    }

    private func saveRules() {
        if let d = try? JSONEncoder().encode(rules) { UserDefaults.standard.set(d, forKey: "rules") }
    }

    static func clean(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }
        return t.isEmpty ? "プレイヤー" : String(t.prefix(10))
    }

    private func meInfo() -> PlayerInfo { PlayerInfo(id: myID, name: GameHub.clean(myName), animal: myAnimal) }

    // MARK: 部屋

    func openSolo() {
        role = .solo
        players = [meInfo()]
        for _ in 0..<3 { addCPU() }
        roomCode = nil
        screen = .lobby
    }

    func openRoom() {
        role = .host
        players = [meInfo()]
        screen = .lobby
        startListening()
    }

    func addCPU() {
        guard role != .guest, players.count < GameHub.maxPlayers else { return }
        let used = Set(players.map(\.animal))
        let a = Animal.allCases.filter { !used.contains($0) }.randomElement() ?? .bear
        players.append(PlayerInfo(id: UUID().uuidString, name: a.nickname, animal: a, isCPU: true))
        broadcastLobby()
    }

    func remove(_ id: String) {
        guard role != .guest, id != myID else { return }
        links[id]?.sendAndClose(DownMessage.refused("ホストによって退室になりました"))
        links[id] = nil
        tokens = tokens.filter { $0.value != id }
        players.removeAll { $0.id == id }
        broadcastLobby()
    }

    private func profileChanged() {
        if let i = players.firstIndex(where: { $0.id == myID }), screen == .lobby {
            players[i].name = GameHub.clean(myName)
            players[i].animal = myAnimal
        }
        guard screen == .lobby else { return }
        if role == .guest { uplink?.send(UpMessage.profile(name: GameHub.clean(myName), animal: myAnimal)) }
        else { avoidTwins(); broadcastLobby() }
    }

    /// 人間と同じ動物のCPUは別の動物に着替える
    private func avoidTwins() {
        let human = Set(players.filter { !$0.isCPU }.map(\.animal))
        for i in players.indices where players[i].isCPU && human.contains(players[i].animal) {
            let used = Set(players.map(\.animal))
            if let a = Animal.allCases.first(where: { !used.contains($0) }) {
                players[i].animal = a
                players[i].name = a.nickname
            }
        }
    }

    private func broadcastLobby() {
        guard role == .host, screen == .lobby else { return }
        for (id, l) in links { l.send(DownMessage.lobby(players: players, rules: rules, you: id)) }
    }

    func leave() {
        gameTask?.cancel(); gameTask = nil
        retryTask?.cancel(); retryTask = nil
        for l in links.values { l.sendAndClose(DownMessage.closed) }
        links = [:]; tokens = [:]; lobbyLinks = [:]
        listener?.cancel(); listener = nil
        if let u = uplink { u.onClose = nil; u.sendAndClose(UpMessage.bye) }
        uplink = nil
        hostAddress = nil
        snapshot = nil; deadline = nil; roomCode = nil
        reconnecting = false; connecting = false
        engine = nil
        players = []
        role = .solo
        myID = UUID().uuidString
        screen = .title
    }

    // MARK: ホスト: 待ち受け

    private func startListening() {
        listener?.cancel()
        roomCode = nil
        guard let ip = RoomCode.localIP() else {
            notice = "Wi-Fi につながっていないため、部屋コードを作れません。Wi-Fi かインターネット共有をオンにしてから、部屋を作り直してください。"
            return
        }
        listen(ip: ip, index: portIndex, tries: 0)
    }

    private func listen(ip: String, index: Int, tries: Int) {
        guard tries < 8, let port = NWEndpoint.Port(rawValue: RoomCode.port(index)) else {
            notice = "部屋を開けませんでした。アプリを再起動してもう一度お試しください。"
            return
        }
        let p = Link.parameters()
        p.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: p, on: port) else {
            listen(ip: ip, index: (index + 1) % 8, tries: tries + 1)
            return
        }
        listener = l
        l.stateUpdateHandler = { [weak self] st in
            MainActor.assumeIsolated {
                guard let self, self.listener === l else { return }
                switch st {
                case .ready:
                    self.portIndex = index
                    self.roomCode = RoomCode.encode(ip: ip, portIndex: index)
                case .failed:
                    l.cancel()
                    self.listen(ip: ip, index: (index + 1) % 8, tries: tries + 1)
                default: break
                }
            }
        }
        l.newConnectionHandler = { [weak self] c in
            MainActor.assumeIsolated { self?.accept(c) }
        }
        l.start(queue: .main)
    }

    private func accept(_ c: NWConnection) {
        guard lobbyLinks.count < 12 else { c.cancel(); return }
        let link = Link(c)
        let key = ObjectIdentifier(link)
        lobbyLinks[key] = link
        link.onData = { [weak self, weak link] d in
            guard let self, let link, let m = try? JSONDecoder().decode(UpMessage.self, from: d) else { return }
            self.handle(m, from: link)
        }
        link.onClose = { [weak self, weak link] in
            guard let self, let link else { return }
            self.lobbyLinks[key] = nil
            if let id = self.links.first(where: { $0.value === link })?.key { self.dropped(id) }
        }
        link.start()
    }

    private func handle(_ m: UpMessage, from link: Link) {
        let id = links.first { $0.value === link }?.key
        switch m {
        case .hello(let v, let tok, let name, let animal):
            guard id == nil else { return }
            guard v == RoomCode.version else { link.sendAndClose(DownMessage.refused("アプリのバージョンが違います。全員同じ版にそろえてください。")); return }
            if let old = tokens[tok], players.contains(where: { $0.id == old }) {
                // 復帰
                if let prev = links[old] { links[old] = nil; prev.onClose = nil; prev.finish() }
                links[old] = link
                setConnected(old, true)
                if screen == .table { sendTable(to: old, event: .sync) } else { broadcastLobby() }
                return
            }
            guard screen == .lobby else { link.sendAndClose(DownMessage.refused("ゲームはもう始まっています。")); return }
            if players.count >= GameHub.maxPlayers {
                link.sendAndClose(DownMessage.refused("満席です(最大6人)。"))
                return
            }
            let new = UUID().uuidString
            tokens[tok] = new
            links[new] = link
            players.append(PlayerInfo(id: new, name: GameHub.clean(name), animal: animal))
            avoidTwins()
            broadcastLobby()
            Sound.shared.play(.join)
        case .profile(let name, let animal):
            guard let id, screen == .lobby, let i = players.firstIndex(where: { $0.id == id }) else { return }
            players[i].name = GameHub.clean(name)
            players[i].animal = animal
            avoidTwins()
            broadcastLobby()
        case .act(let turn, let action):
            guard let id, let e = engine, let t = e.toAct, gamePlayers.indices.contains(t), gamePlayers[t].id == id, turn == turnID else { return }
            pending = (turn, action)
        case .emote(let target):
            guard let id, let i = gamePlayers.firstIndex(where: { $0.id == id }) else { return }
            relayEmote(from: i, to: target)
        case .ping: break
        case .bye:
            if let id { links[id] = nil; dropped(id) }
            link.finish()
        }
    }

    private func dropped(_ id: String) {
        links[id] = nil
        if screen == .table { setConnected(id, false) } else {
            players.removeAll { $0.id == id }
            tokens = tokens.filter { $0.value != id }
            broadcastLobby()
        }
    }

    private func setConnected(_ id: String, _ on: Bool) {
        if let i = players.firstIndex(where: { $0.id == id }) { players[i].connected = on }
        if let i = gamePlayers.firstIndex(where: { $0.id == id }) { gamePlayers[i].connected = on }
        if let i = players.firstIndex(where: { $0.id == id }), screen == .table {
            notice = on ? "\(players[i].name) が復帰しました" : "\(players[i].name) の接続が切れました。戻るまでCPUが代わりに打ちます"
        }
    }

    /// 生存確認
    private func startPulse() {
        pulse = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard let self else { return }
                if self.role == .guest { self.uplink?.send(UpMessage.ping) }
                if self.role == .host {
                    for l in Array(self.links.values) where Date().timeIntervalSince(l.lastHeard) > 16 { l.finish() }
                }
            }
        }
    }

    /// アプリが前面に戻ったとき
    func resumed() {
        if role == .host, let l = listener {
            switch l.state {
            case .failed, .cancelled: startListening()
            default: break
            }
        }
        if role == .guest, screen == .table || screen == .lobby, uplink == nil { lost() }
    }

    // MARK: 参加者

    func join(code: String) {
        guard let a = RoomCode.decode(code) else { notice = "コードは7文字です。もう一度確認してください。"; return }
        role = .guest
        hostAddress = a
        connecting = true
        connect()
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self, self.connecting else { return }
            self.cancelJoin()
            self.notice = "部屋が見つかりません。\n・全員が同じ Wi-Fi(またはテザリング)につながっているか\n・設定アプリ →「プライバシーとセキュリティ」→「ローカルネットワーク」でこのアプリがオンか\nを確認してください。"
        }
    }

    func cancelJoin() {
        connecting = false
        retryTask?.cancel()
        uplink?.onClose = nil
        uplink?.finish()
        uplink = nil
        if screen != .table { role = .solo }
    }

    private func connect() {
        guard let a = hostAddress, let port = NWEndpoint.Port(rawValue: a.port) else { return }
        let l = Link(NWConnection(host: NWEndpoint.Host(a.ip), port: port, using: Link.parameters()))
        uplink = l
        l.onReady = { [weak self, weak l] in
            guard let self else { return }
            l?.send(UpMessage.hello(version: RoomCode.version, token: self.token, name: GameHub.clean(self.myName), animal: self.myAnimal))
        }
        l.onWaiting = { [weak l] in
            // 許可ダイアログの直後などは少し待って再試行
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                l?.connection.restart()
            }
        }
        l.onData = { [weak self] d in
            guard let self, let m = try? JSONDecoder().decode(DownMessage.self, from: d) else { return }
            self.received(m)
        }
        l.onClose = { [weak self, weak l] in
            guard let self, self.uplink === l else { return }
            self.uplink = nil
            self.lost()
        }
        l.start()
    }

    private func received(_ m: DownMessage) {
        switch m {
        case .lobby(let p, let r, let you):
            connecting = false; reconnecting = false
            retryTask?.cancel()
            myID = you
            players = p
            rules = r
            snapshot = nil
            screen = .lobby
        case .table(let s):
            connecting = false; reconnecting = false
            retryTask?.cancel()
            rules = s.rules
            show(s)
        case .emote(let a, let b): showEmote(a, b)
        case .refused(let why):
            let u = uplink
            uplink = nil
            u?.onClose = nil
            u?.finish()
            leave()
            screen = .title
            notice = why
        case .closed:
            let u = uplink
            uplink = nil
            u?.onClose = nil
            u?.finish()
            leave()
            notice = "ホストが部屋を閉じました。"
        }
    }

    private func lost() {
        guard role == .guest, hostAddress != nil else { return }
        if connecting { // 参加操作中: 少し待って再挑戦
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let self, self.connecting, self.uplink == nil else { return }
                self.connect()
            }
            return
        }
        guard !reconnecting else { return }
        reconnecting = true
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            for _ in 0..<20 {
                guard let self, !Task.isCancelled, self.reconnecting else { return }
                if self.uplink == nil { self.connect() }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
            guard let self, !Task.isCancelled, self.reconnecting else { return }
            self.leave()
            self.notice = "ホストとの接続が切れました。"
        }
    }

    // MARK: 自分の操作

    func act(_ a: PlayerAction) {
        guard let s = snapshot, s.legal != nil else { return }
        if role == .guest { uplink?.send(UpMessage.act(turn: s.seq, action: a)) } else { pending = (turnID, a) }
        snapshot?.legal = nil       // 二重押し防止
        deadline = nil
    }

    // MARK: 首のばしエモート

    func emote() {
        guard emoteReady, let s = snapshot, let me = s.me, !me.out else { return }
        let n = s.seats.count
        emoteSide.toggle()
        let order = (1..<n).map { emoteSide ? (s.mySeat + $0) % n : (s.mySeat - $0 + n) % n }
        guard let t = order.first(where: { s.seats[$0].hasCards }) ?? order.first(where: { !s.seats[$0].out }) else { return }
        emoteReady = false
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            self?.emoteReady = true
        }
        if role == .guest { uplink?.send(UpMessage.emote(target: t)) } else { relayEmote(from: s.mySeat, to: t) }
    }

    private func relayEmote(from a: Int, to b: Int) {
        guard screen == .table, let e = engine, e.seats.indices.contains(a), e.seats.indices.contains(b), a != b, !e.seats[a].out, !e.seats[b].out,
              Date().timeIntervalSince(emotedAt[a] ?? .distantPast) > 6 else { return }
        emotedAt[a] = Date()
        for l in links.values { l.send(DownMessage.emote(from: a, to: b)) }
        showEmote(a, b)
    }

    private func showEmote(_ a: Int, _ b: Int) {
        guard let s = snapshot, s.seats.indices.contains(a), s.seats.indices.contains(b), a != b else { return }
        let me = s.mySeat
        notice = a == me ? "\(s.seats[b].player.name) はサッと手札を隠した!"
            : "\(s.seats[a].player.name) が\(b == me ? "あなた" : " \(s.seats[b].player.name) ")の手札をのぞこうとしている!"
        onEmote?(a, b)
    }

    private func show(_ s: Snapshot) {
        snapshot = s
        deadline = s.secondsLeft.map { Date().addingTimeInterval($0) }
        if screen != .table { screen = .table }
        onSnapshot?(s)
    }

    // MARK: ホスト: ゲーム進行

    func startGame() {
        guard role != .guest, players.count >= 2 else { return }
        gamePlayers = players
        engine = nil
        ranking = []
        emotedAt = [:]
        handNo = 0
        gameTask?.cancel()
        gameTask = Task { [weak self] in await self?.runGame() }
    }

    func backToLobby() {
        guard role != .guest else { return }
        gameTask?.cancel(); gameTask = nil
        let gone = players.filter { !$0.connected }.map(\.id)
        players.removeAll { gone.contains($0.id) }
        tokens = tokens.filter { !gone.contains($0.value) }
        snapshot = nil
        screen = .lobby
        broadcastLobby()
    }

    private func pause(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }

    private func runGame() async {
        var e = HoldemEngine(chips: Array(repeating: rules.startChips, count: gamePlayers.count),
                             firstDealer: Int.random(in: 0..<gamePlayers.count))
        engine = e
        screen = .table
        publish(.sync)
        await pause(2.2)

        while !Task.isCancelled && e.aliveSeats.count > 1 {
            handNo += 1
            let b = rules.blinds(hand: handNo)
            var rng = SystemRandomNumberGenerator()
            e.startHand(small: b.small, big: b.big, deck: Card.fullDeck.shuffled(using: &rng), moveButton: handNo > 1)
            last = [:]; collected = false; revealed = false
            engine = e
            publish(.deal)
            await pause(1.0 + 0.13 * Double(e.aliveSeats.count * 2))

            while !Task.isCancelled {
                while let t = e.toAct {
                    turnID = seq + 1
                    let human = !gamePlayers[t].isCPU && gamePlayers[t].connected
                    currentDeadline = human && rules.turnSeconds > 0 ? Date().addingTimeInterval(Double(rules.turnSeconds)) : nil
                    publish(.turn)
                    let choice = await decide(e, t)
                    if Task.isCancelled { return }
                    let before = e.currentBet
                    let done = e.apply(choice)
                    currentDeadline = nil
                    var kind: ActKind
                    switch done {
                    case .fold: kind = .fold
                    case .check: kind = .check
                    case .call: kind = .call
                    case .raise: kind = before == 0 ? .bet : .raise
                    }
                    if e.seats[t].allIn { kind = .allIn }
                    last[t] = kind
                    engine = e
                    publish(.action(seat: t, kind: kind, amount: e.seats[t].bet))
                    await pause(kind == .allIn ? 1.9 : 0.8)
                }
                if Task.isCancelled { return }
                if e.seats.contains(where: { $0.bet > 0 }) {
                    collected = true
                    publish(.collect)
                    await pause(0.75)
                }
                if e.isHandDecided || e.street == .river { break }
                let runout = e.seats.filter(\.canAct).count <= 1
                if runout && !revealed {
                    revealed = true
                    publish(.reveal)
                    await pause(2.2)
                }
                _ = e.advanceStreet()
                collected = false
                last = last.filter { $0.value == .fold || $0.value == .allIn }
                engine = e
                publish(.street)
                await pause(runout ? 2.4 : (e.street == .flop ? 1.5 : 1.1))
            }
            if Task.isCancelled { return }
            if !e.isHandDecided && !revealed {
                revealed = true
                publish(.reveal)
                await pause(2.4)
            }
            let shares = e.settle()
            engine = e
            publish(.award(shares))
            await pause(revealed ? 4.2 : 2.4)
            for i in e.markBusted() { ranking.insert(gamePlayers[i].name, at: 0) }
            engine = e
            publish(.handEnd)
            await pause(0.9)
        }
        if Task.isCancelled { return }
        if let w = e.aliveSeats.first { ranking.insert(gamePlayers[w].name, at: 0) }
        publish(.gameOver)
    }

    private func decide(_ e: HoldemEngine, _ t: Int) async -> PlayerAction {
        pending = nil
        let started = Date()
        let limit = rules.turnSeconds > 0 ? Double(rules.turnSeconds) + 1.5 : .infinity
        while !gamePlayers[t].isCPU && gamePlayers[t].connected && !Task.isCancelled {
            if let p = pending, p.turn == turnID { pending = nil; return p.action }
            #if DEBUG
            if Demo.autoPlay && t == 0 { await pause(1.2); break }
            #endif
            if Date().timeIntervalSince(started) > limit { return e.legal(for: t).canCheck ? .check : .fold }
            await pause(0.05)
        }
        if Task.isCancelled { return .fold }
        let s = e.seats[t]
        let l = e.legal(for: t)
        let action = await CPUBrain.decide(BrainInput(
            hole: s.hole, board: e.board, pot: e.potTotal, legal: l, myBet: s.bet, myChips: s.chips, bigBlind: e.bigBlind,
            opponents: max(1, e.contenders.count - 1), street: e.street, level: rules.level, person: gamePlayers[t].animal.person))
        // 迷う局面ほど長く考える
        let heavy = Double(l.toCall) / Double(max(1, s.chips + l.toCall))
        await pause(Double.random(in: 0.6...1.3) + min(1.4, heavy * 2.4))
        return action
    }

    private func publish(_ ev: TableEvent) {
        seq += 1
        guard engine != nil else { return }
        for (id, _) in links { sendTable(to: id, event: ev) }
        if let i = gamePlayers.firstIndex(where: { $0.id == myID }), let s = view(for: i, ev) { show(s) }
    }

    private func sendTable(to id: String, event: TableEvent) {
        guard let i = gamePlayers.firstIndex(where: { $0.id == id }), let s = view(for: i, event) else { return }
        links[id]?.send(DownMessage.table(s))
    }

    private func view(for me: Int, _ ev: TableEvent) -> Snapshot? {
        guard let e = engine else { return nil }
        var s = Snapshot()
        s.seq = seq
        s.event = ev
        s.hand = handNo
        s.small = e.smallBlind; s.big = e.bigBlind
        s.street = e.street
        s.dealer = e.dealer
        s.toAct = e.toAct
        if e.toAct != nil, let d = currentDeadline { s.secondsLeft = max(0, d.timeIntervalSinceNow) }
        s.board = e.board
        let onTable = collected ? 0 : e.seats.reduce(0) { $0 + $1.bet }
        s.pot = e.potTotal - onTable
        s.mySeat = me
        s.rules = rules
        s.ranking = ranking
        s.seats = e.seats.indices.map { i in
            let q = e.seats[i]
            var v = SeatView(id: i, player: gamePlayers[i], chips: q.chips, bet: collected ? 0 : q.bet,
                             hasCards: q.inHand, folded: q.folded, allIn: q.allIn, out: q.out, last: last[i])
            if revealed && q.inHand {
                v.revealed = q.hole
                v.handName = HandRank.name(HandRank.score(q.hole + e.board))
            }
            return v
        }
        s.myHole = e.seats[me].hole
        if ev == .turn || ev == .sync, e.toAct == me { s.legal = e.legal(for: me) }
        return s
    }
}

#if DEBUG
/// 開発時の自動デモ(起動引数 -demo bar|casino|beach)
nonisolated enum Demo {
    static let args = ProcessInfo.processInfo.arguments
    static var venue: Venue? {
        guard let i = args.firstIndex(of: "-demo"), i + 1 < args.count else { return nil }
        return ["bar": .bar, "casino": .casino, "beach": .beach][args[i + 1]]
    }
    static var autoPlay: Bool { args.contains("-auto") }
    static var peek: Bool { args.contains("-peek") }
    /// 描画の遅い撮影環境向けに解像度を下げる
    static var tiny: Bool { args.contains("-tiny") }
    /// 撮影スクリプトに「準備ができた」ことを知らせる
    static func mark(_ name: String) {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        try? Data().write(to: dir.appendingPathComponent("demo-" + name))
    }
    static var screen: String? {
        guard let i = args.firstIndex(of: "-screen"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}
#endif

// MARK: - 12. 音(すべて波形合成)

nonisolated enum Synth {
    static let rate: Float = 22050

    static func tone(_ dur: Float, _ f: (Float, inout Dice) -> Float) -> [Float] {
        var d = Dice(3)
        return (0..<Int(dur * rate)).map { f(Float($0) / rate, &d) }
    }

    static func chip(_ count: Int) -> [Float] {
        let n = Int((0.22 + Float(count) * 0.055) * rate)
        var out = [Float](repeating: 0, count: n)
        var d = Dice(count * 31)
        for c in 0..<count {
            let start = Int((Float(c) * 0.05 + d.range(0, 0.018)) * rate)
            let base = d.range(2600, 3900), amp = d.range(0.16, 0.30)
            for i in 0..<Int(0.16 * rate) where start + i < n {
                let t = Float(i) / rate
                let e = exp(-t * 42)
                let s = sin(2 * .pi * base * t) + 0.6 * sin(2 * .pi * base * 1.52 * t) + 0.35 * sin(2 * .pi * base * 2.31 * t)
                out[start + i] += s * e * amp * 0.6
            }
        }
        return out
    }

    static func card() -> [Float] {
        var lp: Float = 0, lp2: Float = 0
        return tone(0.17) { t, d in
            let n = d.range(-1, 1)
            lp += (n - lp) * 0.55
            lp2 += (lp - lp2) * 0.12
            let e = min(1, t * 60) * exp(-t * 24)
            return (lp - lp2) * e * 0.55
        }
    }

    static func knock() -> [Float] {
        tone(0.42) { t, d in
            func hit(_ s: Float) -> Float {
                let u = t - s
                if u < 0 { return 0 }
                return (sin(2 * .pi * 170 * u) * exp(-u * 40) + d.range(-1, 1) * 0.25 * exp(-u * 160)) * 0.6
            }
            return hit(0) + hit(0.15)
        }
    }

    static func bell(_ notes: [Float], gap: Float, decay: Float, amp: Float) -> [Float] {
        let dur = Float(notes.count) * gap + 1.4
        return tone(dur) { t, _ in
            var s: Float = 0
            for (i, f) in notes.enumerated() {
                let u = t - Float(i) * gap
                if u > 0 { s += (sin(2 * .pi * f * u) + 0.35 * sin(2 * .pi * f * 2 * u) + 0.12 * sin(2 * .pi * f * 3.01 * u)) * exp(-u * decay) * min(1, u * 200) }
            }
            return s * amp
        }
    }

    static func thump() -> [Float] {
        tone(0.9) { t, _ in sin(2 * .pi * (48 + 60 * exp(-t * 18)) * t) * exp(-t * 5) * 0.8 }
    }

    /// 首が伸びる「にゅーん」
    static func stretch() -> [Float] {
        var ph: Float = 0
        return tone(1.25) { t, _ in
            let f = 150 + 330 * smooth(0, 1, t / 1.1) + 14 * sin(t * 38)
            ph += 2 * .pi * f / rate
            return (sin(ph) + 0.4 * sin(ph * 2) + 0.15 * sin(ph * 3)) * min(1, t * 25) * smooth(1.25, 1.0, t) * 0.20
        }
    }
    /// 縮んで戻る「ぽよん」
    static func snapBack() -> [Float] {
        var ph: Float = 0
        return tone(0.6) { t, _ in
            ph += 2 * .pi * (460 * exp(-t * 9) + 110 + 40 * sin(t * 60) * exp(-t * 6)) / rate
            return sin(ph) * min(1, t * 100) * exp(-t * 6) * 0.32
        }
    }

    /// 会場の環境音+生演奏風のBGM(ループ)
    static func ambience(_ v: Venue) -> [Float] {
        let beat: Float = v == .casino ? 0.54 : (v == .bar ? 0.72 : 0.62)
        let bars = 8
        let n = Int(beat * 4 * Float(bars) * rate)
        var out = [Float](repeating: 0, count: n)
        func midi(_ m: Int) -> Float { 440 * pow(2, Float(m - 69) / 12) }
        func note(_ start: Float, _ m: Int, _ len: Float, _ amp: Float, _ kind: Int) {
            let f = midi(m), s0 = Int(start * rate), c = Int((len + 0.5) * rate)
            for i in 0..<c {
                let t = Float(i) / rate
                var e = min(1, t * 90)
                if t > len { e *= max(0, 1 - (t - len) / 0.5) }
                var s: Float
                switch kind {
                case 0: // エレピ
                    s = sin(2 * .pi * f * t + 0.9 * sin(2 * .pi * f * 2 * t) * exp(-t * 5)) * exp(-t * 1.5)
                case 1: // ウッドベース
                    s = (sin(2 * .pi * f * t) + 0.35 * sin(2 * .pi * f * 2 * t) * exp(-t * 6)) * exp(-t * 2.6)
                default: // ナイロンギター
                    s = (sin(2 * .pi * f * t) + 0.45 * sin(4 * .pi * f * t) * exp(-t * 5) + 0.2 * sin(6 * .pi * f * t) * exp(-t * 9)) * exp(-t * 3.2)
                }
                s *= e * amp
                out[(s0 + i) % n] += s
            }
        }
        var d = Dice(v.rawValue * 13 + 5)
        // コード進行(ルート, 構成音)
        let prog: [(Int, [Int])]
        switch v {
        case .bar: prog = [(38, [60, 64, 65, 69]), (43, [59, 64, 65, 69]), (36, [59, 62, 64, 67]), (45, [61, 64, 67, 70])]
        case .casino: prog = [(41, [63, 67, 68, 72]), (46, [62, 67, 68, 72]), (39, [62, 65, 67, 70]), (36, [58, 64, 67, 73])]
        case .beach: prog = [(36, [60, 64, 67, 71]), (45, [60, 64, 67, 69]), (38, [60, 62, 65, 69]), (43, [59, 62, 65, 69])]
        }
        for b in 0..<bars {
            let (root, ch) = prog[b % 4]
            let t0 = Float(b) * beat * 4
            switch v {
            case .bar, .casino:
                for (k, st) in [(0, 0), (1, 7), (2, 12), (3, 10)] { note(t0 + Float(k) * beat, root + st - (st > 9 ? 0 : 0), beat * 0.9, 0.17, 1) }
                for m in ch { note(t0 + beat * 0.0, m, beat * 1.4, 0.045, 0); note(t0 + beat * 2.5, m, beat * 0.9, 0.036, 0) }
                for q in 0..<4 where d.next() > 0.45 { note(t0 + (Float(q) + (d.next() > 0.5 ? 0.66 : 0)) * beat, ch[Int(d.next() * 4)] + 12, beat * 0.7, 0.05, 0) }
            case .beach:
                note(t0, root, beat * 1.6, 0.13, 1); note(t0 + beat * 2.5, root + 7, beat, 0.11, 1)
                for (k, i) in [0, 2, 1, 3, 2, 1, 3, 2].enumerated() { note(t0 + Float(k) * beat * 0.5, ch[i] + (k % 3 == 0 ? 12 : 0), beat * 0.8, 0.055, 2) }
            }
        }
        // 環境ノイズ
        var a: Float = 0, b: Float = 0, c: Float = 0
        for i in 0..<n {
            let t = Float(i) / Float(n)
            let w = d.range(-1, 1)
            a += (w - a) * 0.03
            b += (w - b) * 0.25
            c += (a - c) * 0.04
            switch v {
            case .bar: // 雨とざわめき
                out[i] += (b - a) * 0.030 + c * 0.35
            case .casino:
                out[i] += (a - c) * 0.06 + (d.next() > 0.99985 ? 0.05 : 0)
            case .beach: // 寄せては返す波
                let s = 0.5 - 0.5 * cos(t * 2 * .pi * 3)
                out[i] += (b * 0.10 + a * 0.5) * (0.12 + 0.88 * s * s) * 0.55
            }
            // ブラシのハイハット
            if v != .beach {
                let q = (Float(i) / rate / beat).truncatingRemainder(dividingBy: 2)
                let u = min(abs(q - 1), q >= 1.66 ? q - 1.66 : 9) * beat
                if q >= 1 { out[i] += (w - b) * exp(-u * 26) * 0.028 }
            }
        }
        return out.map { max(-1, min(1, $0)) }
    }
}

@MainActor
final class Sound {
    enum Effect: CaseIterable { case chips, manyChips, card, knock, turn, win, lose, allIn, join, tick, stretch, snapBack }

    static let shared = Sound()
    private let engine = AVAudioEngine()
    private let music = AVAudioPlayerNode()
    private var pool: [AVAudioPlayerNode] = []
    private var nextNode = 0
    private var buffers: [Effect: AVAudioPCMBuffer] = [:]
    private var loops: [Venue: AVAudioPCMBuffer] = [:]
    private var current: Venue?
    private var preparing = false
    private var ready = false       // ノードの接続が終わるまで再生してはいけない
    private let format = AVAudioFormat(standardFormatWithSampleRate: Double(Synth.rate), channels: 1)

    var effectsOn = true
    var musicOn = true { didSet { music.volume = musicOn ? 0.55 : 0 } }

    func prepare() async {
        guard !preparing, let format else { return }
        preparing = true
        try? AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
        try? AVAudioSession.sharedInstance().setActive(true)
        let raw = await Task.detached(priority: .userInitiated) { () -> [[Float]] in
            [Synth.chip(3), Synth.chip(9), Synth.card(), Synth.knock(), Synth.bell([880, 1318], gap: 0.11, decay: 6, amp: 0.16),
             Synth.bell([523, 659, 784, 1046, 1318], gap: 0.10, decay: 3.2, amp: 0.15), Synth.bell([392, 311], gap: 0.22, decay: 3.5, amp: 0.13),
             Synth.thump(), Synth.bell([659, 880], gap: 0.09, decay: 6, amp: 0.13), Synth.bell([1500], gap: 0.1, decay: 40, amp: 0.10),
             Synth.stretch(), Synth.snapBack()]
        }.value
        for (k, r) in zip(Effect.allCases, raw) { buffers[k] = buffer(r, format) }
        engine.attach(music)
        engine.connect(music, to: engine.mainMixerNode, format: format)
        for _ in 0..<8 {
            let n = AVAudioPlayerNode()
            engine.attach(n)
            engine.connect(n, to: engine.mainMixerNode, format: format)
            pool.append(n)
        }
        ready = true
        try? engine.start()
        if let v = current { current = nil; ambience(v) }
    }

    private func buffer(_ s: [Float], _ f: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(s.count)), let ch = b.floatChannelData else { return nil }
        b.frameLength = AVAudioFrameCount(s.count)
        for (i, v) in s.enumerated() { ch[0][i] = v }
        return b
    }

    private func alive() -> Bool {
        guard ready else { return false }
        if !engine.isRunning { try? engine.start() }
        return engine.isRunning
    }

    func play(_ e: Effect, volume: Float = 1) {
        guard effectsOn, !pool.isEmpty, let b = buffers[e], alive() else { return }
        let n = pool[nextNode]
        nextNode = (nextNode + 1) % pool.count
        n.stop()
        n.volume = volume
        n.scheduleBuffer(b, at: nil, options: [], completionHandler: nil)
        n.play()
    }

    func play(_ e: Effect, after s: Double, volume: Float = 1) {
        Task { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)); play(e, volume: volume) }
    }

    func ambience(_ v: Venue) {
        guard current != v else { return }
        current = v
        guard let format, ready else { return }
        Task {
            if loops[v] == nil {
                let raw = await Task.detached(priority: .utility) { Synth.ambience(v) }.value
                loops[v] = buffer(raw, format)
            }
            guard current == v, let b = loops[v], alive() else { return }
            music.stop()
            music.volume = musicOn ? 0.55 : 0
            music.scheduleBuffer(b, at: nil, options: [.loops], completionHandler: nil)
            music.play()
        }
    }

    func resume() { if ready, alive(), let v = current { if !music.isPlaying { current = nil; ambience(v) } } }
}

@MainActor
enum Haptic {
    static func tap(_ s: UIImpactFeedbackGenerator.FeedbackStyle = .light) { UIImpactFeedbackGenerator(style: s).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

// MARK: - 13. 卓の舞台(3D演出)

nonisolated enum Quality: Int, CaseIterable, Sendable {
    case light = 0, high
    var title: String { ["軽め", "高画質"][rawValue] }
}

@MainActor
final class CardNode {
    let root = SCNNode()        // 位置と向き
    let flip = SCNNode()        // 裏返し
    private let front = SCNPlane(width: CardNode.w, height: CardNode.h)
    static let w: CGFloat = 0.094, h: CGFloat = 0.132
    static let down: Float = .pi / 2, up: Float = -.pi / 2
    private static let backMaterial = Look.pbr(Look.back(), 0.42)
    private static let blank = Look.pbr(UIColor(hex: 0xF3EDDF), 0.5)

    init(face: Card? = nil) {
        front.cornerRadius = 0.007
        front.cornerSegmentCount = 5
        front.materials = [CardNode.blank]
        let f = SCNNode(geometry: front)
        f.position = SCNVector3(0, 0, 0.0008)
        let bp = SCNPlane(width: CardNode.w, height: CardNode.h)
        bp.cornerRadius = 0.007
        bp.cornerSegmentCount = 5
        bp.materials = [CardNode.backMaterial]
        let b = SCNNode(geometry: bp)
        b.position = SCNVector3(0, 0, -0.0008)
        b.eulerAngles = SCNVector3(0, Float.pi, 0)
        flip.addChildNode(f)
        flip.addChildNode(b)
        flip.eulerAngles = SCNVector3(CardNode.down, 0, 0)
        root.addChildNode(flip)
        if let c = face { set(c) }
    }

    func set(_ c: Card) {
        let m = Look.pbr(Look.face(c), 0.42)
        m.diffuse.mipFilter = .linear
        m.diffuse.intensity = 0.78      // 真下の照明で白飛びさせない
        front.materials = [m]
    }

    /// 顔の近くで見るとき用: 照明に左右されない一定の明るさにして、必ず読めるようにする
    func showFlat(_ v: Venue) {
        guard let m = front.materials.first else { return }
        m.lightingModel = .constant
        m.diffuse.intensity = v.peekCard
        m.multiply.contents = UIColor(hex: v.peekTint)
    }

    func highlight(_ on: Bool) {
        guard let m = front.materials.first else { return }
        m.emission.contents = on ? UIColor(hex: 0x6A5522) : UIColor.black
        m.multiply.contents = on ? UIColor.white : UIColor(white: 0.45, alpha: 1)
    }
}

@MainActor
final class Stage: ObservableObject {
    let scene = SCNScene()
    let view = SCNView(frame: .zero)

    @Published var tags: [Int: CGPoint] = [:]
    @Published var loading = true
    @Published var peeking = false

    private let camBase = SCNNode(), camSway = SCNNode(), camNode = SCNNode()
    private let camera = SCNCamera()
    private let peekRig = SCNNode()
    private var peekCards: [CardNode] = []
    private var peekHands: [SCNNode] = []
    private let table = SCNNode()
    private let props = SCNNode()       // カードとチップ
    private var venueSet: VenueSet?
    private var wantedVenue: Venue?
    private var chairs = SCNNode()

    private struct Slot {
        var node: SCNNode
        var angle: Float
        var rig: CharacterRig?
        var animal: Animal
        var head: V3
    }
    private var slots: [Slot] = []
    private var mySeat = 0
    private var layoutKey = ""

    private var hole: [Int: [CardNode]] = [:]
    private var board: [CardNode] = []
    private var bets: [Int: SCNNode] = [:]
    private var stacks: [Int: SCNNode] = [:]
    private var stackAmount: [Int: Int] = [:]
    private var potNode: SCNNode?
    private let dealerButton = SCNNode()
    private var last: Snapshot?
    private var lookYaw: Float = 0, lookPitch: Float = 0
    private var aimYaw: Float = 0, aimPitch: Float = 0
    private var portraitMode = false
    private var generation = 0
    /// 自分が首をのばしている間(名札を隠す)
    @Published private(set) var emoting = false
    private var selfRig: SCNNode?

    static let feltR: Float = 0.74, seatR: Float = 0.98
    static let eye = V3(0, 0.78, 1.50)
    static let basePitch: Float = -0.30
    static let baseFov: CGFloat = 50

    var quality: Quality = .high { didSet { applyQuality() } }
    var brightness: Float = 0 { didSet { applyExposure() } }

    init() {
        view.scene = scene
        view.backgroundColor = .black
        view.isPlaying = true
        view.rendersContinuously = true
        view.isUserInteractionEnabled = false
        view.preferredFramesPerSecond = 60
        scene.background.contents = UIColor.black

        camera.fieldOfView = Stage.baseFov
        camera.projectionDirection = .vertical
        camera.zNear = 0.04
        camera.zFar = 140
        camera.wantsHDR = true
        camera.wantsExposureAdaptation = false
        applyExposure()
        camera.whitePoint = Tune.white
        camera.bloomIntensity = 0.45
        camera.bloomThreshold = 0.95
        camera.bloomBlurRadius = 12
        camera.vignettingIntensity = 0.30
        camera.vignettingPower = 0.5
        camera.contrast = 0.12
        camera.saturation = 1.06
        camera.grainIntensity = 0.06
        camera.grainScale = 1.0
        camera.grainIsColored = false
        camera.colorFringeStrength = 0.12
        camNode.camera = camera
        camSway.addChildNode(camNode)
        camBase.addChildNode(camSway)
        camBase.position = SCNVector3(Stage.eye.x, Stage.eye.y, Stage.eye.z)
        camBase.eulerAngles = SCNVector3(Stage.basePitch, 0, 0)
        scene.rootNode.addChildNode(camBase)
        view.pointOfView = camNode
        camNode.addChildNode(peekRig)
        // 手持ちカメラのような、ごくわずかな揺れ
        let a = SCNAction.group([.rotateTo(x: 0.0035, y: 0.005, z: 0.0015, duration: 3.1), .move(to: SCNVector3(0.004, 0.003, 0), duration: 3.1)])
        let b = SCNAction.group([.rotateTo(x: -0.003, y: -0.0045, z: -0.0015, duration: 3.7), .move(to: SCNVector3(-0.004, -0.002, 0), duration: 3.7)])
        a.timingMode = .easeInEaseOut
        b.timingMode = .easeInEaseOut
        camSway.runAction(.repeatForever(.sequence([a, b])))

        scene.rootNode.addChildNode(table)
        scene.rootNode.addChildNode(chairs)
        scene.rootNode.addChildNode(props)
        applyQuality()
        trackTags()
    }

    private func applyExposure() {
        let base = Tune.exposure < 90 ? Tune.exposure : (wantedVenue ?? .bar).exposure
        camera.exposureOffset = base + CGFloat(brightness)
    }

    private func applyQuality() {
        let hi = quality == .high
        view.antialiasingMode = hi ? .multisampling4X : .multisampling2X
        view.contentScaleFactor = hi ? min(UIScreen.main.scale, 2.5) : 1.5
        #if DEBUG
        if Demo.tiny { view.contentScaleFactor = 1.2; view.antialiasingMode = .none }
        #endif
        camera.wantsDepthOfField = hi
        camera.fStop = 1.1
        camera.apertureBladeCount = 7
        camera.focalBlurSampleCount = 22
        camera.focusDistance = 1.7
        camera.screenSpaceAmbientOcclusionIntensity = hi ? 1.1 : 0
        camera.screenSpaceAmbientOcclusionRadius = 0.06
        camera.screenSpaceAmbientOcclusionBias = 0.01
        camera.motionBlurIntensity = 0
        CharacterRig.rich = hi
        CharacterRig.thin(scene.rootNode)
    }

    // MARK: 読み込み

    func prepare(animals: [Animal], venue: Venue) async {
        if Look.kit == nil || venueSet == nil { loading = true }
        await Vault.shared.prepare(animals)
        if table.childNodes.isEmpty { buildTable() }
        await setVenue(venue)
        loading = false
    }

    func setVenue(_ v: Venue) async {
        wantedVenue = v
        guard venueSet?.venue != v else { return }
        let set = await VenueSet.load(v)
        guard wantedVenue == v, venueSet?.venue != v else { return }
        venueSet?.root.removeFromParentNode()
        venueSet = set
        applyExposure()
        scene.rootNode.addChildNode(set.root)
        scene.lightingEnvironment.contents = set.tex("env")
        scene.lightingEnvironment.intensity = [0.75, 0.85, 0.95][v.rawValue] * Tune.env
        layoutKey = ""      // 椅子と小物を会場に合わせて作り直す
        Sound.shared.ambience(v)
    }

    // MARK: 卓

    private func buildTable() {
        guard let kit = Look.kit else { return }
        let felt = Look.image("felt") {
            Canvas.image(1024, 1024) { g in
                g.fill(UIColor(hex: 0x0E4630))
                g.glow(512, 512, 512, [(0, UIColor(hex: 0x1B6B49)), (0.65, UIColor(hex: 0x115239)), (1, UIColor(hex: 0x0A3423))])
                let gold = UIColor(hex: 0xD6B25E, alpha: 0.75)
                g.ring(512, 512, 372, 4, gold)
                g.ring(512, 512, 362, 1.5, gold)
                g.line(UIBezierPath(roundedRect: CGRect(x: 322, y: 512, width: 380, height: 128), cornerRadius: 18), 2.5, UIColor(hex: 0xD6B25E, alpha: 0.35))
                g.text("ANIMAL Hold'em", 512, 690, Look.serif(38, .semibold), UIColor(hex: 0xD6B25E, alpha: 0.55))
                g.shape(UIBezierPath(ovalIn: CGRect(x: 484, y: 316, width: 56, height: 44)), UIColor(hex: 0xD6B25E, alpha: 0.35))
                for (x, y) in [(476, 304), (500, 286), (524, 286), (548, 304)] as [(CGFloat, CGFloat)] {
                    g.shape(UIBezierPath(ovalIn: CGRect(x: x - 10, y: y - 13, width: 20, height: 26)), UIColor(hex: 0xD6B25E, alpha: 0.35))
                }
            }
        }
        let R = Stage.feltR
        let fm = Look.pbr(felt, 0.96, normal: Look.pixels("feltN") { kit.feltBump }, bump: 0.55, normalTile: (14, 14))
        // 上面だけUVを貼る円盤
        var disc = MeshData()
        let c0 = disc.add(v3(0, 0, 0), v3(0, 1, 0), 0.5, 0.5)
        for i in 0...96 {
            let a = Float(i) / 96 * 2 * .pi
            disc.add(v3(cos(a) * R, 0, sin(a) * R), v3(0, 1, 0), 0.5 + cos(a) * 0.5, 0.5 + sin(a) * 0.5)
        }
        for i in 1...UInt32(96) { disc.idx += [c0, i + 1, i] }
        let top = SCNNode(geometry: Look.geometry(disc, fm))
        table.addChildNode(top)
        let gold = Look.pbr(UIColor(hex: 0xC99B45), 0.24, metal: 1)
        let ring = SCNNode(geometry: SCNTorus(ringRadius: CGFloat(R), pipeRadius: 0.006))
        ring.geometry?.materials = [gold]
        table.addChildNode(ring)
        // 革張りのレール
        let rail: [(r: Float, y: Float)] = (0...14).map { i in
            let a = Float.pi * (1 - Float(i) / 14)
            return (r: R + 0.062 + cos(a) * 0.060, y: 0.004 + sin(a) * 0.036)
        }.reversed()
        let leather = Look.pbr(UIColor(hex: 0x2A1610), 0.40, normal: Look.pixels("leather") { kit.leatherBump }, bump: 0.55, normalTile: (30, 2))
        table.addChildNode(SCNNode(geometry: Look.geometry(Shape.lathe(rail, sides: 96), leather)))
        let woodM = Look.pbr(UIColor(hex: 0x3A1D10), 0.22)
        let skirt: [(r: Float, y: Float)] = [(0.30, -0.16), (0.70, -0.13), (0.85, -0.10), (0.872, -0.04), (0.866, 0.004)]
        table.addChildNode(SCNNode(geometry: Look.geometry(Shape.lathe(skirt, sides: 72), woodM)))
        let leg: [(r: Float, y: Float)] = [(0.42, -0.78), (0.40, -0.72), (0.16, -0.66), (0.10, -0.45), (0.14, -0.22), (0.32, -0.15)]
        table.addChildNode(SCNNode(geometry: Look.geometry(Shape.lathe(leg, sides: 36), woodM)))

        // ディーラーボタン
        let db = SCNCylinder(radius: 0.030, height: 0.009)
        let face = Look.image("dealer") {
            Canvas.image(128, 128) { g in
                g.fill(UIColor(hex: 0xF6F0E2))
                g.ring(64, 64, 56, 5, UIColor(hex: 0x1A1A1E))
                g.text("D", 64, 64, Look.serif(74, .black), UIColor(hex: 0x1A1A1E))
            }
        }
        db.materials = [Look.pbr(UIColor(hex: 0xF6F0E2), 0.3), Look.pbr(face, 0.3), Look.pbr(UIColor(hex: 0xF6F0E2), 0.3)]
        dealerButton.geometry = db
        dealerButton.isHidden = true
        props.addChildNode(dealerButton)
    }

    // MARK: 席

    /// 相手の並び方。自分から見て時計回りに左→右
    static func angles(_ n: Int) -> [Float] {
        let deg: [Float]
        switch n {
        case ...1: deg = []
        case 2: deg = [180]
        case 3: deg = [143, 217]
        case 4: deg = [120, 180, 240]
        case 5: deg = [97, 152, 208, 263]
        case 6: deg = [87, 133.5, 180, 226.5, 273]
        default: deg = [92, 127, 162, 198, 233, 268]    // ロビーの集合写真用
        }
        return [0] + deg.map { $0 * .pi / 180 }
    }

    private func ground(_ seat: Int, _ r: Float, side: Float = 0) -> V3 {
        guard slots.indices.contains(seat) else { return V3(0, 0, r) }
        let a = slots[seat].angle
        let out = V3(-sin(a), 0, cos(a)), right = V3(cos(a), 0, sin(a))
        return out * r + right * side
    }
    private func cardPos(_ s: Int, _ i: Int) -> V3 {
        let me = s == mySeat
        return ground(s, me ? 0.485 : 0.56, side: (Float(i) - 0.5) * (me ? 0.10 : 0.062)) + V3(0, 0.0025 + Float(i) * 0.002, 0)
    }
    private func betPos(_ s: Int) -> V3 { ground(s, s == mySeat ? 0.335 : 0.405, side: s == mySeat ? 0 : 0.02) }
    private func stackPos(_ s: Int) -> V3 { ground(s, s == mySeat ? 0.47 : 0.60, side: s == mySeat ? 0.235 : 0.165) }
    private func buttonPos(_ s: Int) -> V3 { ground(s, s == mySeat ? 0.42 : 0.50, side: s == mySeat ? -0.18 : -0.125) + V3(0, 0.0045, 0) }
    private static let potPos = V3(0, 0, -0.175)
    private func boardPos(_ i: Int) -> V3 { V3((Float(i) - 2) * 0.106, 0.003, 0.085) }

    func configure(players: [PlayerInfo], mySeat me: Int) {
        let key = players.map { "\($0.id)\($0.animal.rawValue)" }.joined() + "#\(me)#\(venueSet?.venue.rawValue ?? -1)"
        guard key != layoutKey, !players.isEmpty, Look.kit != nil else { return }
        layoutKey = key
        generation += 1
        emoting = false
        venueSet?.dimFill(false)
        selfRig?.removeFromParentNode()
        selfRig = nil
        mySeat = me
        for s in slots { s.node.removeFromParentNode() }
        chairs.childNodes.forEach { $0.removeFromParentNode() }
        clearTable()
        let ang = Stage.angles(players.count)
        slots = players.enumerated().map { i, p in
            let rel = (i - me + players.count) % players.count
            let a = ang[rel]
            let n = SCNNode()
            n.position = SCNVector3(-sin(a) * Stage.seatR, 0, cos(a) * Stage.seatR)
            n.eulerAngles = SCNVector3(0, Float.pi - a, 0)
            var rig: CharacterRig?
            if rel != 0 {
                rig = CharacterRig(p.animal, order: max(1, 6 - abs(rel * 2 - players.count)))
                if let r = rig { n.addChildNode(r.root) }
                n.addChildNode(chair())
                if let g = drink(i) { chairs.addChildNode(g); g.position = vec(V3(-sin(a), 0, cos(a)) * 0.63 + V3(cos(a), 0, sin(a)) * -0.20) }
            }
            scene.rootNode.addChildNode(n)
            let h = V3(-sin(a) * Stage.seatR, 0.36, cos(a) * Stage.seatR)
            return Slot(node: n, angle: a, rig: rig, animal: p.animal, head: h)
        }
        buildPeek(players[me].animal)
        if last != nil { last = nil }
        lookAtCenter(0.01)
    }

    private func vec(_ p: V3) -> SCNVector3 { SCNVector3(p.x, p.y, p.z) }

    /// 背もたれ。バーとカジノはボタン留めの革張り/ベルベット、海辺は籐編み
    private func chair() -> SCNNode {
        let n = SCNNode()
        let v = venueSet?.venue ?? .bar
        let w: Float = 0.52, h: Float = 0.68
        let arch: Float = [0.03, 0.12, 0.17][v.rawValue]
        // 縁の曲線。u は左→右、上辺は中央が高い
        func edge(_ u: Float) -> Float { h / 2 - arch * pow(abs(2 * u - 1), 2.4) }
        let quilted = v != .beach
        let mesh = Shape.sheet(nx: quilted ? 48 : 16, nz: quilted ? 60 : 16) { u, t in
            let top = edge(u), y = top + (-h / 2 - top) * t
            let puff = (1 - pow(abs(2 * u - 1), 5)) * (1 - pow(abs(2 * t - 1), 6))
            var z = (quilted ? 0.040 : 0.012) * puff
            if quilted {
                let a = u * 4, b = t * 5
                z += 0.020 * puff * (abs(sin(.pi * (a + b) / 1)) * abs(sin(.pi * (a - b) / 1))).squareRoot()
            }
            return V3((u - 0.5) * w, y, z)
        }
        let pad: SCNMaterial, frame: SCNMaterial
        switch v {
        case .bar: pad = Look.pbr(UIColor(hex: 0x4E2015), 0.40); frame = Look.pbr(UIColor(hex: 0x2A150B), 0.30)
        case .casino: pad = Look.pbr(UIColor(hex: 0x660C1E), 0.62); frame = Look.pbr(UIColor(hex: 0xC2933C), 0.30, metal: 1)
        case .beach:
            let weave = Look.image("rattan") {
                Canvas.image(256, 256, opaque: true) { g in
                    g.fill(UIColor(hex: 0x3A2415))
                    for r in 0..<16 { for c in 0..<16 {
                        let x = CGFloat(c) * 16, y = CGFloat(r) * 16, over = (r + c) % 2 == 0
                        let box = over ? CGRect(x: x - 2, y: y + 2.5, width: 20, height: 11) : CGRect(x: x + 2.5, y: y - 2, width: 11, height: 20)
                        g.shape(UIBezierPath(roundedRect: box, cornerRadius: 5), UIColor(hex: (r * 7 + c * 3) % 5 == 0 ? 0xA9794A : 0xBE8F5C))
                        let hi = over ? CGRect(x: x + 1, y: y + 4.5, width: 14, height: 3) : CGRect(x: x + 4.5, y: y + 1, width: 3, height: 14)
                        g.shape(UIBezierPath(roundedRect: hi, cornerRadius: 1.5), UIColor(hex: 0xE2BC88, alpha: 0.7))
                    } }
                }
            }
            pad = Look.pbr(weave, 0.7, tile: (2.4, 3)); frame = Look.pbr(UIColor(hex: 0x8A5C34), 0.6)
        }
        pad.isDoubleSided = true
        if quilted, let k = Look.kit { pad.normal.contents = Look.pixels("leather") { k.leatherBump }; pad.normal.intensity = v == .bar ? 0.4 : 0.12; Look.setTile(pad.normal, (4, 5)) }
        let back = SCNNode()
        back.position = SCNVector3(0, -0.10, -0.345)
        back.eulerAngles = SCNVector3(-0.10, 0, 0)
        back.addChildNode(SCNNode(geometry: Look.geometry(mesh, pad)))
        // 裏板と枠
        let rear = Shape.sheet(nx: 16, nz: 6) { u, t in
            let top = edge(1 - u), y = top + (-h / 2 - top) * t
            return V3((0.5 - u) * w, y, -0.014)
        }
        frame.isDoubleSided = true
        back.addChildNode(SCNNode(geometry: Look.geometry(rear, frame)))
        var line = [V3(-w / 2, -h / 2, 0)]
        line += (0...24).map { k in let u = Float(k) / 24; return V3((u - 0.5) * w, edge(u), 0) }
        line.append(V3(w / 2, -h / 2, 0))
        back.addChildNode(SCNNode(geometry: Look.geometry(Shape.tube(line, radius: { _ in v == .beach ? 0.017 : 0.014 }, sides: 10), frame)))
        if quilted {
            var dots = MeshData()
            for a in 1..<8 { for b in 1..<10 where (a + b) % 2 == 0 {
                let u = Float(a) / 8, t = Float(b) / 10, top = edge(u)
                let puff = (1 - pow(abs(2 * u - 1), 5)) * (1 - pow(abs(2 * t - 1), 6))
                dots.append(Shape.ball(V3((u - 0.5) * w, top + (-h / 2 - top) * t, 0.040 * puff + 0.001), V3(0.0085, 0.0085, 0.005), seg: 8))
            } }
            back.addChildNode(SCNNode(geometry: Look.geometry(dots, v == .casino ? frame : pad)))
        }
        n.addChildNode(back)
        return n
    }

    private func drink(_ i: Int) -> SCNNode? {
        guard let v = venueSet?.venue else { return nil }
        let n = SCNNode()
        let glass = Look.pbr(UIColor(white: 0.92, alpha: 0.24), 0.03, metal: 0.1)
        glass.blendMode = .alpha
        glass.isDoubleSided = true
        glass.writesToDepthBuffer = false
        func lathe(_ p: [(r: Float, y: Float)], _ m: SCNMaterial, order: Int = 0) {
            let k = SCNNode(geometry: Look.geometry(Shape.lathe(p, sides: 22), m))
            k.renderingOrder = order
            n.addChildNode(k)
        }
        switch v {
        case .bar:
            lathe([(0, 0.008), (0.026, 0.008), (0.028, 0.034), (0, 0.034)], Look.pbr(UIColor(hex: 0xB4600F), 0.05, emission: UIColor(hex: 0x8A3E05), emit: 0.45))
            lathe([(0, 0), (0.030, 0), (0.033, 0.074), (0.030, 0.074), (0.027, 0.008), (0, 0.008)], glass, order: 300)
        case .casino:
            lathe([(0, 0.075), (0.010, 0.080), (0.020, 0.110), (0.021, 0.138), (0, 0.138)], Look.pbr(UIColor(hex: 0xE8C060), 0.05, emission: UIColor(hex: 0xA87820), emit: 0.4))
            lathe([(0.030, 0), (0.028, 0.003), (0.004, 0.007), (0.0035, 0.066), (0.012, 0.078), (0.022, 0.110), (0.022, 0.160)], glass, order: 300)
        case .beach:
            lathe([(0, 0.006), (0.022, 0.006), (0.030, 0.06), (0.031, 0.092), (0, 0.092)], Look.pbr(UIColor(hex: i % 2 == 0 ? 0xE8622A : 0x2AA6B8), 0.08, emission: UIColor(hex: i % 2 == 0 ? 0xB43A10 : 0x0E6A80), emit: 0.4))
            lathe([(0, 0), (0.026, 0), (0.034, 0.06), (0.035, 0.108)], glass, order: 300)
            let s = SCNNode(geometry: SCNCylinder(radius: 0.0028, height: 0.15))
            s.geometry?.materials = [Look.pbr(UIColor(hex: 0xF4F0E6), 0.6)]
            s.position = SCNVector3(0.010, 0.085, 0)
            s.eulerAngles = SCNVector3(0, 0, -0.25)
            n.addChildNode(s)
            let u = SCNNode(geometry: SCNCone(topRadius: 0, bottomRadius: 0.032, height: 0.014))
            u.geometry?.materials = [Look.pbr(UIColor(hex: 0xE84A6A), 0.8)]
            u.position = SCNVector3(-0.022, 0.128, 0)
            u.eulerAngles = SCNVector3(0, 0, 0.4)
            n.addChildNode(u)
        }
        return n
    }

    // MARK: 自分の手札(ホールド中だけ)

    private func buildPeek(_ a: Animal) {
        peekRig.childNodes.forEach { $0.removeFromParentNode() }
        peekCards = []
        for i in 0..<2 {
            let c = CardNode()
            c.flip.eulerAngles = SCNVector3(0, 0, 0)
            let s = Float(i) * 2 - 1
            c.root.position = SCNVector3(s * 0.037, 0, Float(i) * 0.003)
            c.root.eulerAngles = SCNVector3(-0.10, 0, -s * 0.11)
            peekRig.addChildNode(c.root)
            peekCards.append(c)
        }
        if let p = Vault.shared.get(a) {
            for s in [Float(1), Float(-1)] {
                let hold = SCNNode()
                hold.scale = SCNVector3(s * 0.95, 0.95, 0.95)
                let paw = CharacterRig.pawNode(p, order: 30)
                // 前足を手前から差し込む
                paw.position = SCNVector3(-0.15, -0.03, -0.27)
                hold.addChildNode(paw)
                hold.position = SCNVector3(s * 0.083, -0.062, 0.022)
                hold.eulerAngles = SCNVector3(0, s * 0.35 + Float.pi, 0)
                // 内向きにひねってから手前へ起こす(1つの角度指定だと掛かる順番が逆になり、前足がカードを隠す)
                let tilt = SCNNode()
                tilt.position = hold.position
                hold.position = SCNVector3(0, 0, 0)
                tilt.eulerAngles = SCNVector3(1.15, 0, 0)
                tilt.addChildNode(hold)
                peekRig.addChildNode(tilt)
            }
        }
        peekRig.position = SCNVector3(0, -0.42, -0.33)
        peekRig.isHidden = true
        // カードと手元を照らす小さな灯り
        let l = SCNLight()
        l.type = .omni
        l.intensity = VenueSet.lumens * 0.06
        l.color = UIColor(hex: 0xFFE8CC)
        l.attenuationStartDistance = 0
        l.attenuationEndDistance = 3
        l.attenuationFalloffExponent = 2
        let n = SCNNode()
        n.light = l
        n.position = SCNVector3(0, 0.18, 0.28)
        peekRig.addChildNode(n)
    }

    func peek(_ on: Bool) {
        let s = last
        let can = on && (s?.myHole.count ?? 0) == 2 && !(s?.me?.folded ?? true) && (s?.me?.hasCards ?? false)
        guard can != peeking else { return }
        peeking = can
        if can, let h = s?.myHole {
            peekCards[0].set(h[0]); peekCards[1].set(h[1])
            peekCards.forEach { $0.showFlat(wantedVenue ?? .bar) }
            peekRig.isHidden = false
            Sound.shared.play(.card, volume: 0.6)
            Haptic.tap()
        }
        for c in hole[mySeat] ?? [] { c.root.isHidden = can }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = can ? 0.26 : 0.18
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: can ? .easeOut : .easeIn)
        venueSet?.peekFill(can)
        peekRig.position = SCNVector3(0, can ? -0.062 : -0.42, can ? -0.33 : -0.33)
        if quality == .high {
            camera.focusDistance = can ? 0.34 : 1.7
            camera.fStop = can ? 5 : 1.1
        }
        SCNTransaction.commit()
        if !can {
            Task { try? await Task.sleep(nanoseconds: 200_000_000); if !peeking { peekRig.isHidden = true } }
        }
    }

    // MARK: 首のばしエモート(見た目だけ。相手のカードは裏のまま)

    func neckEmote(from a: Int, to b: Int) {
        guard slots.indices.contains(a), slots.indices.contains(b), a != b else { return }
        let cards = ground(b, b == mySeat ? 0.485 : 0.56)
        let dir = vnorm(ground(a, Stage.seatR) - cards)
        // 自分のときは相手の正面に回り込み、隠した手札とにらむ顔の両方が見えるようにする
        let out = vnorm(cards)
        let headAt = a == mySeat ? out * 0.15 + dir * 0.10 + V3(0, 0.33, 0) : cards + dir * 0.20 + V3(0, 0.30, 0)
        let gen = generation
        func later(_ t: Double, _ f: @escaping @MainActor () -> Void) {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(t * 1_000_000_000))
                if let self, self.generation == gen { f() }
            }
        }
        Sound.shared.play(.stretch)
        Sound.shared.play(.snapBack, after: a == mySeat ? 3.75 : 2.8)
        for (i, s) in slots.enumerated() where i != a && i != b { s.rig?.gaze(at: vec(headAt), in: scene.rootNode) }
        later(0.75) {
            self.slots[b].rig?.act(.cover)
            self.slots[b].rig?.gaze(at: self.vec(headAt), in: self.scene.rootNode, duration: 0.2)
        }
        later(3.4) { self.lookAll(at: V3(0, 0, 0)) }
        guard a == mySeat else {
            slots[a].rig?.stretch(headAt: headAt, cards: cards, in: scene.rootNode)
            if b == mySeat {
                Haptic.tap(.medium)
                lookToward(headAt, amount: 0.5, zoom: Stage.baseFov, 0.8)
                later(3.3) { self.lookAtCenter() }
            }
            return
        }
        // 自分: 1人称のまま、頭(カメラ)だけが隣へ伸びていく
        peek(false)
        emoting = true
        Haptic.tap(.medium)
        let eye = headAt + V3(0, 0.05, 0)
        func turn(to p: V3, from e: V3) -> V3 {
            let d = p - e
            return V3(atan2(d.y, (d.x * d.x + d.z * d.z).squareRoot()), atan2(-d.x, -d.z), 0)
        }
        func fly(_ p: V3, _ r: V3, _ focus: CGFloat, _ t: Double, _ curve: CAMediaTimingFunctionName) {
            SCNTransaction.begin()
            SCNTransaction.animationDuration = t
            SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: curve)
            camBase.position = vec(p)
            camBase.eulerAngles = vec(r)
            camera.fieldOfView = Stage.baseFov + 8
            if quality == .high { camera.focusDistance = focus }
            SCNTransaction.commit()
        }
        let atCards = turn(to: out * 0.76 + V3(0, 0.215, 0), from: eye)
        fly(eye, atCards, 0.60, 1.1, .easeInEaseOut)
        // 振り返ると、席に残った自分の体と長い首が見える
        let mine = ground(a, Stage.seatR)
        later(1.75) {
            guard let rig = CharacterRig(self.slots[a].animal, order: 7), let tube = CharacterRig.neckNodes(self.slots[a].animal, order: 7) else { return }
            rig.hideHead()
            let n = SCNNode()
            n.position = self.vec(mine)
            n.eulerAngles = SCNVector3(0, Float.pi - self.slots[a].angle, 0)
            n.addChildNode(rig.root)
            let holder = SCNNode()
            holder.addChildNode(n)
            holder.addChildNode(tube.node)
            let from = mine + V3(0, 0.21, 0.075), to = eye + vnorm(mine - eye) * 0.10 - V3(0, 0.115, 0)
            tube.update(from, (from + to) * 0.5 + V3(0, 0.22, 0), to)
            self.scene.rootNode.addChildNode(holder)
            self.selfRig = holder
            self.venueSet?.dimFill(true)
        }
        later(1.95) {
            var back = turn(to: mine + V3(0, 0.20, 0), from: eye)
            while back.y - atCards.y > .pi { back.y -= 2 * .pi }
            while back.y - atCards.y < -.pi { back.y += 2 * .pi }
            fly(eye, back, 0.85, 0.6, .easeInEaseOut)
        }
        later(3.75) {
            fly(Stage.eye, V3(Stage.basePitch, 0, 0), 1.7, 0.42, .easeIn)
        }
        later(3.95) {
            self.selfRig?.removeFromParentNode()
            self.selfRig = nil
            self.venueSet?.dimFill(false)
        }
        later(4.25) {
            self.emoting = false
            self.lookAtCenter(0.4)
        }
    }

    // MARK: カメラ

    private func aim(yaw: Float, pitch: Float, fov: CGFloat, focus: CGFloat, _ t: TimeInterval) {
        aimYaw = yaw; aimPitch = pitch
        guard !emoting else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = t
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        camBase.eulerAngles = SCNVector3(Stage.basePitch + pitch + lookPitch, yaw + lookYaw, 0)
        camera.fieldOfView = fov
        if quality == .high && !peeking { camera.focusDistance = focus }
        SCNTransaction.commit()
    }

    func lookAtCenter(_ t: TimeInterval = 0.9) { aim(yaw: 0, pitch: 0, fov: Stage.baseFov, focus: 1.7, t) }

    /// 相手や場札の方へ視線を寄せる(席は動かない=1人称のまま)
    private func lookToward(_ p: V3, amount: Float, zoom: CGFloat, _ t: TimeInterval) {
        let d = p - Stage.eye
        let yaw = atan2(-d.x, -d.z), flat = (d.x * d.x + d.z * d.z).squareRoot()
        let pitch = atan2(d.y, flat) - Stage.basePitch
        aim(yaw: yaw * amount, pitch: pitch * amount, fov: zoom, focus: CGFloat(vlen(d)), t)
    }

    func lookAround(_ dx: CGFloat, _ dy: CGFloat, ended: Bool) {
        lookYaw = ended ? 0 : max(-0.7, min(0.7, Float(dx) * 0.0024))
        lookPitch = ended ? 0 : max(-0.25, min(0.32, Float(dy) * 0.0018))
        guard !emoting else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = ended ? 0.7 : 0.08
        camBase.eulerAngles = SCNVector3(Stage.basePitch + aimPitch + lookPitch, aimYaw + lookYaw, 0)
        SCNTransaction.commit()
    }

    /// タイトルやロビーでの構図
    func titleShot() {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 1.6
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        camBase.position = SCNVector3(-0.25, 0.60, 1.52)
        camBase.eulerAngles = SCNVector3(-0.17, 0.17, 0)
        camera.fieldOfView = 44
        SCNTransaction.commit()
    }
    func playShot() {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = 1.8
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        camBase.position = vec(Stage.eye)
        camBase.eulerAngles = SCNVector3(Stage.basePitch, 0, 0)
        camera.fieldOfView = Stage.baseFov
        SCNTransaction.commit()
    }

    private func trackTags() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 33_000_000)
                guard let self else { return }
                self.updateTags()
            }
        }
    }

    private func updateTags() {
        guard view.bounds.width > 10 else { return }
        var out: [Int: CGPoint] = [:]
        for (i, s) in slots.enumerated() where i != mySeat {
            let up = s.rig?.headHeight ?? 0.5
            let q = view.projectPoint(SCNVector3(s.head.x, up, s.head.z))
            out[i] = CGPoint(x: CGFloat(q.x), y: CGFloat(q.y))
        }
        let moved = out.count != tags.count || out.contains { k, v in
            guard let o = tags[k] else { return true }
            return abs(o.x - v.x) > 0.7 || abs(o.y - v.y) > 0.7
        }
        if moved { tags = out }
    }

    // MARK: チップ

    private static var chipGeo: [String: SCNCylinder] = [:]
    static let chipH: Float = 0.0066, chipR: CGFloat = 0.0225

    static func chipStack(_ kind: Int, _ n: Int) -> SCNNode {
        let key = "\(kind)-\(n)"
        if let g = chipGeo[key] { return SCNNode(geometry: g) }
        let g = SCNCylinder(radius: chipR, height: CGFloat(Float(n) * chipH))
        g.radialSegmentCount = 28
        let top = Look.pbr(Look.chipTop(kind), 0.42)
        g.materials = [Look.pbr(Look.chipSide(kind), 0.45, tile: (1, Float(n))), top, top]
        chipGeo[key] = g
        return SCNNode(geometry: g)
    }

    /// 金額をチップの山にする
    static func pile(_ amount: Int, maxPiles: Int, seed: Int) -> SCNNode {
        let out = SCNNode()
        var rest = amount
        var piles: [(kind: Int, n: Int)] = []
        for (k, c) in Look.chipColors.enumerated() {
            var n = rest / c.value
            // 大きい額面を少し崩して見栄えを出す
            if n > 1, k + 1 < Look.chipColors.count, piles.count < maxPiles - 1 { n -= 1 }
            rest -= n * c.value
            while n > 0 && piles.count < maxPiles { let m = min(n, 12); piles.append((k, m)); n -= m }
        }
        if piles.isEmpty && amount > 0 { piles = [(Look.chipColors.count - 1, 1)] }
        var d = Dice(seed + amount)
        let spots: [(Float, Float)] = [(0, 0), (0.050, 0.004), (0.025, -0.044), (-0.025, -0.043), (-0.050, 0.004), (0.074, -0.042), (0.0, 0.048)]
        for (i, p) in piles.enumerated() where i < spots.count {
            let n = chipStack(p.kind, p.n)
            n.position = SCNVector3(spots[i].0 + d.range(-0.002, 0.002), Float(p.n) * chipH / 2 + 0.001, spots[i].1 + d.range(-0.002, 0.002))
            n.eulerAngles = SCNVector3(0, d.range(0, 6), 0)
            out.addChildNode(n)
        }
        return out
    }

    private func setStack(_ s: Int, _ amount: Int) {
        guard stackAmount[s] != amount else { return }
        stackAmount[s] = amount
        stacks[s]?.removeFromParentNode()
        stacks[s] = nil
        guard amount > 0 else { return }
        let n = Stage.pile(amount, maxPiles: 6, seed: s)
        n.position = vec(stackPos(s))
        n.eulerAngles = SCNVector3(0, -slots[s].angle, 0)
        props.addChildNode(n)
        stacks[s] = n
    }

    private func setBet(_ s: Int, _ amount: Int, animated: Bool) {
        let old = bets[s]
        bets[s] = nil
        guard amount > 0, slots.indices.contains(s) else { old?.removeFromParentNode(); return }
        let n = Stage.pile(amount, maxPiles: 4, seed: s + 9)
        props.addChildNode(n)
        bets[s] = n
        if animated {
            n.position = vec(stackPos(s) + V3(0, 0.01, 0))
            let go = SCNAction.move(to: vec(betPos(s)), duration: 0.38)
            go.timingMode = .easeOut
            n.runAction(go)
            old?.runAction(.sequence([.wait(duration: 0.34), .removeFromParentNode()]))
        } else {
            n.position = vec(betPos(s))
            old?.removeFromParentNode()
        }
    }

    private func setPot(_ amount: Int) {
        potNode?.removeFromParentNode()
        potNode = nil
        guard amount > 0 else { return }
        let n = Stage.pile(amount, maxPiles: 7, seed: 77)
        n.position = vec(Stage.potPos)
        props.addChildNode(n)
        potNode = n
    }

    // MARK: 状態の反映

    private func clearTable() {
        for c in hole.values.flatMap({ $0 }) + board { c.root.removeFromParentNode() }
        for n in Array(bets.values) + Array(stacks.values) { n.removeFromParentNode() }
        hole = [:]; board = []; bets = [:]; stacks = [:]; stackAmount = [:]
        potNode?.removeFromParentNode()
        potNode = nil
        dealerButton.isHidden = true
    }

    private func clearCards() {
        for c in hole.values.flatMap({ $0 }) + board { c.root.removeFromParentNode() }
        hole = [:]; board = []
    }

    private func deckPos() -> V3 { V3(0.40, 0.02, -0.12) }

    private func makeHole(_ s: Int, _ i: Int) -> CardNode {
        let c = CardNode()
        c.root.eulerAngles = SCNVector3(0, -slots[s].angle + (Float(i) - 0.5) * -0.12, 0)
        c.root.position = vec(cardPos(s, i))
        props.addChildNode(c.root)
        hole[s, default: []].append(c)
        return c
    }

    private func lookAll(at p: V3, except: Int? = nil) {
        for (i, s) in slots.enumerated() where i != except { s.rig?.gaze(at: vec(p + V3(0, 0, 0)), in: scene.rootNode, duration: Double.random(in: 0.35...0.7)) }
    }

    func apply(_ s: Snapshot) {
        configure(players: s.seats.map(\.player), mySeat: s.mySeat)
        guard slots.count == s.seats.count else { return }
        let old = last
        last = s
        if old == nil || s.event == .sync || s.hand != old?.hand && s.event != .deal { syncAll(s); return }
        let gen = generation
        func later(_ t: Double, _ f: @escaping @MainActor () -> Void) {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(t * 1_000_000_000))
                guard let self, self.generation == gen, self.last?.hand == s.hand else { return }
                f()
            }
        }

        switch s.event {
        case .sync: break
        case .deal:
            peek(false)
            clearCards()
            for i in slots.indices { bets[i]?.removeFromParentNode() }
            bets = [:]
            setPot(0)
            placeButton(s.dealer, animated: true)
            lookAtCenter()
            lookAll(at: V3(0, 0, 0))
            let n = s.seats.count
            var k = 0
            for r in 0..<2 {
                for j in 1...n {
                    let t = (s.dealer + j) % n
                    guard s.seats[t].hasCards else { continue }
                    let c = makeHole(t, r)
                    let end = c.root.position, rot = c.root.eulerAngles.y
                    c.root.position = vec(deckPos())
                    c.root.opacity = 0
                    let d = 0.25 + Double(k) * 0.13
                    let mv = SCNAction.move(to: end, duration: 0.34)
                    mv.timingMode = .easeOut
                    c.root.runAction(.sequence([.wait(duration: d), .fadeOpacity(to: 1, duration: 0.02),
                                                .group([mv, .rotateTo(x: 0, y: CGFloat(rot) + 6.283, z: 0, duration: 0.34)])]))
                    Sound.shared.play(.card, after: d, volume: 0.55)
                    k += 1
                }
            }
            for v in s.seats { setStack(v.id, v.chips); if v.bet > 0 { setBet(v.id, v.bet, animated: true) } }
            Sound.shared.play(.chips, volume: 0.6)
            let done = 0.6 + Double(k) * 0.13
            for (i, slot) in slots.enumerated() where i != mySeat && s.seats[i].hasCards {
                later(done + Double.random(in: 0...0.7)) { slot.rig?.act(.peek) }
            }

        case .turn:
            guard let t = s.toAct else { return }
            if t == mySeat {
                lookAtCenter(0.7)
                lookAll(at: Stage.eye)
                Sound.shared.play(.turn, volume: 0.8)
                Haptic.tap(.medium)
            } else {
                lookToward(slots[t].head, amount: 0.24, zoom: 45, 0.9)
                lookAll(at: slots[t].head, except: t)
                slots[t].rig?.gaze(at: vec(V3(0, 0, 0.05)), in: scene.rootNode)
                slots[t].rig?.act(.think)
            }

        case .action(let t, let kind, _):
            let rig = slots[t].rig
            switch kind {
            case .fold:
                rig?.act(.fold)
                Sound.shared.play(.card)
                if t == mySeat { peek(false) }
                for (i, c) in (hole[t] ?? []).enumerated() {
                    c.root.isHidden = false
                    let mv = SCNAction.move(to: vec(V3(-0.30 + Float(i) * 0.03, 0.006 + Float(t) * 0.002, -0.20)), duration: 0.45)
                    mv.timingMode = .easeOut
                    c.root.runAction(.sequence([.group([mv, .rotateBy(x: 0, y: 2.4, z: 0, duration: 0.45)]), .fadeOpacity(to: 0, duration: 0.3), .removeFromParentNode()]))
                }
                hole[t] = nil
            case .check:
                rig?.act(.check)
                Sound.shared.play(.knock)
            case .call, .bet, .raise:
                rig?.act(kind == .call ? .call : .bet)
                Sound.shared.play(kind == .call ? .chips : .manyChips)
                setBet(t, s.seats[t].bet, animated: true)
                setStack(t, s.seats[t].chips)
                if kind != .call { lookAll(at: slots[t].head, except: t) }
            case .allIn:
                rig?.act(.allIn)
                Sound.shared.play(.allIn)
                Sound.shared.play(.manyChips, after: 0.1)
                Haptic.tap(.heavy)
                setBet(t, s.seats[t].bet, animated: true)
                setStack(t, s.seats[t].chips)
                lookAll(at: slots[t].head, except: t)
                if t != mySeat {
                    lookToward(slots[t].head + V3(0, 0.02, 0), amount: 0.86, zoom: 25, 0.55)
                    later(1.5) { self.lookAtCenter(0.7) }
                }
            }

        case .collect:
            for (_, n) in bets {
                let mv = SCNAction.move(to: vec(Stage.potPos), duration: 0.42)
                mv.timingMode = .easeInEaseOut
                n.runAction(.sequence([mv, .removeFromParentNode()]))
            }
            bets = [:]
            Sound.shared.play(.manyChips, after: 0.25, volume: 0.7)
            later(0.40) { self.setPot(s.pot) }

        case .street:
            let from = board.count
            lookToward(V3(0, 0, 0.05), amount: 0.55, zoom: s.board.count == 3 ? 41 : 36, 0.6)
            lookAll(at: V3(0, 0, 0.08))
            for i in from..<max(from, s.board.count) {
                let c = CardNode(face: s.board[i])
                c.root.position = vec(deckPos())
                props.addChildNode(c.root)
                board.append(c)
                let d = 0.10 + Double(i - from) * 0.16
                let mv = SCNAction.move(to: vec(boardPos(i)), duration: 0.32)
                mv.timingMode = .easeOut
                c.root.runAction(.sequence([.wait(duration: d), mv]))
                let turnUp = SCNAction.rotateTo(x: CGFloat(CardNode.up), y: 0, z: 0, duration: 0.30)
                turnUp.timingMode = .easeInEaseOut
                c.flip.runAction(.sequence([.wait(duration: d + 0.32), .group([turnUp, .sequence([.moveBy(x: 0, y: 0.07, z: 0, duration: 0.15), .moveBy(x: 0, y: -0.07, z: 0, duration: 0.15)])])]))
                Sound.shared.play(.card, after: d)
                Sound.shared.play(.card, after: d + 0.34, volume: 0.6)
            }

        case .reveal:
            peek(false)
            reveal(s, animated: true)
            lookAtCenter(0.8)
            lookAll(at: V3(0, 0, 0))

        case .award(let shares):
            let real = shares.filter { !$0.isRefund }
            let winners = Set(real.flatMap(\.winners))
            if s.seats.contains(where: { !$0.revealed.isEmpty }), let w = real.first?.winners.first {
                let best = Set(HandRank.bestFive(s.seats[w].revealed + s.board))
                for (i, c) in board.enumerated() where i < s.board.count {
                    c.highlight(best.contains(s.board[i]))
                    if best.contains(s.board[i]) { c.root.runAction(.moveBy(x: 0, y: 0.012, z: 0.014, duration: 0.4)) }
                }
                for (seat, cs) in hole { for (i, c) in cs.enumerated() where i < s.seats[seat].revealed.count {
                    c.highlight(winners.contains(seat) && (seat != w || best.contains(s.seats[seat].revealed[i])))
                } }
            }
            potNode?.removeFromParentNode()
            potNode = nil
            for p in shares {
                for (w, a) in zip(p.winners, p.shares) {
                    let n = Stage.pile(a, maxPiles: 6, seed: w + 40)
                    n.position = vec(Stage.potPos)
                    props.addChildNode(n)
                    let mv = SCNAction.move(to: vec(stackPos(w)), duration: 0.7)
                    mv.timingMode = .easeInEaseOut
                    n.runAction(.sequence([.wait(duration: 0.5), mv, .removeFromParentNode()]))
                }
            }
            Sound.shared.play(.manyChips, after: 0.9)
            later(1.2) { for v in s.seats { self.setStack(v.id, v.chips) } }
            if winners.contains(mySeat) { Sound.shared.play(.win, after: 0.3); Haptic.success(); sparkle(V3(0, 0.1, 0.45)) }
            else if s.me?.hasCards == true { Sound.shared.play(.lose, after: 0.4, volume: 0.8) }
            for (i, slot) in slots.enumerated() where i != mySeat {
                if winners.contains(i) { slot.rig?.act(.win); sparkle(slot.head * 0.75) }
                else if s.seats[i].hasCards { slot.rig?.act(.lose) }
            }
            if let w = winners.first(where: { $0 != mySeat }), !winners.contains(mySeat) {
                lookToward(slots[w].head, amount: 0.45, zoom: 38, 0.9)
                lookAll(at: slots[w].head, except: w)
            }

        case .handEnd:
            clearCards()
            for v in s.seats { setStack(v.id, v.chips); if v.out { leaveSeat(v.id) } }
            lookAtCenter(0.8)
            lookAll(at: V3(0, 0, 0))

        case .gameOver:
            if let w = s.seats.first(where: { !$0.out })?.id, w != mySeat {
                lookToward(slots[w].head, amount: 0.8, zoom: 32, 1.6)
                slots[w].rig?.act(.win)
            } else {
                Sound.shared.play(.win)
            }
        }
    }

    /// 脱落した人は席を立つ
    private func leaveSeat(_ i: Int) {
        guard let r = slots[i].rig, !r.root.isHidden else { return }
        let a = SCNAction.group([.moveBy(x: 0, y: -0.05, z: -0.7, duration: 1.2), .fadeOpacity(to: 0, duration: 1.1)])
        a.timingMode = .easeIn
        r.root.runAction(.sequence([a, .hide()]))
    }

    private func reveal(_ s: Snapshot, animated: Bool) {
        for v in s.seats where v.revealed.count == 2 {
            guard let cs = hole[v.id], cs.count == 2 else { continue }
            let me = v.id == mySeat
            for (i, c) in cs.enumerated() {
                c.root.isHidden = false
                c.set(v.revealed[i])
                // 自分から読みやすいよう、カードを起こしてこちらへ向ける
                let base = ground(v.id, me ? 0.47 : 0.50)
                let to = base + V3((Float(i) - 0.5) * 0.102, me ? 0.004 : 0.040, 0)
                let tilt: Float = me ? 0.12 : 0.85
                let face = -slots[v.id].angle
                _ = face
                if animated {
                    let mv = SCNAction.move(to: vec(to), duration: 0.45)
                    mv.timingMode = .easeInEaseOut
                    let r = SCNAction.rotateTo(x: CGFloat(CardNode.up + tilt), y: 0, z: 0, duration: 0.45)
                    r.timingMode = .easeInEaseOut
                    let d = 0.15 * Double(i)
                    c.root.runAction(.sequence([.wait(duration: d), .group([mv, .rotateTo(x: 0, y: CGFloat(-to.x * 0.35), z: 0, duration: 0.45, usesShortestUnitArc: true)])]))
                    c.flip.runAction(.sequence([.wait(duration: d), r]))
                } else {
                    c.root.position = vec(to)
                    c.root.eulerAngles = SCNVector3(0, -to.x * 0.35, 0)
                    c.flip.eulerAngles = SCNVector3(CardNode.up + tilt, 0, 0)
                }
            }
        }
        if animated { Sound.shared.play(.card); Sound.shared.play(.card, after: 0.18) }
    }

    private func placeButton(_ s: Int, animated: Bool) {
        let p = vec(buttonPos(s))
        if dealerButton.isHidden || !animated {
            dealerButton.isHidden = false
            dealerButton.position = p
        } else {
            let mv = SCNAction.move(to: p, duration: 0.6)
            mv.timingMode = .easeInEaseOut
            dealerButton.runAction(mv)
        }
    }

    /// 途中参加・復帰時などに、演出なしで現在の状態へ合わせる
    private func syncAll(_ s: Snapshot) {
        clearTable()
        for v in s.seats {
            setStack(v.id, v.chips)
            setBet(v.id, v.bet, animated: false)
            if v.hasCards { _ = makeHole(v.id, 0); _ = makeHole(v.id, 1) }
            if v.out, let r = slots[v.id].rig { r.root.isHidden = true }
        }
        for (i, c) in s.board.enumerated() {
            let n = CardNode(face: c)
            n.root.position = vec(boardPos(i))
            n.flip.eulerAngles = SCNVector3(CardNode.up, 0, 0)
            props.addChildNode(n.root)
            board.append(n)
        }
        setPot(s.pot)
        if s.hand > 0 { placeButton(s.dealer, animated: false) }
        reveal(s, animated: false)
        lookAll(at: V3(0, 0, 0))
        playShot()
    }

    func reset() {
        last = nil
        peek(false)
        layoutKey = ""
    }

    private func sparkle(_ p: V3) {
        let s = SCNParticleSystem()
        s.particleImage = VenueSet.softDot()
        s.birthRate = 260
        s.emissionDuration = 0.35
        s.loops = false
        s.particleLifeSpan = 1.5
        s.particleLifeSpanVariation = 0.7
        s.particleSize = 0.006
        s.particleSizeVariation = 0.004
        s.particleColor = UIColor(hex: 0xFFD070)
        s.particleVelocity = 0.55
        s.particleVelocityVariation = 0.35
        s.emittingDirection = SCNVector3(0, 1, 0)
        s.spreadingAngle = 42
        s.acceleration = SCNVector3(0, -0.45, 0)
        s.blendMode = .additive
        s.isLightingEnabled = false
        s.emitterShape = SCNSphere(radius: 0.09)
        let n = SCNNode()
        n.position = vec(V3(p.x, 0.10, p.z))
        n.addParticleSystem(s)
        scene.rootNode.addChildNode(n)
        n.runAction(.sequence([.wait(duration: 3.2), .removeFromParentNode()]))
    }
}

struct StageView: UIViewRepresentable {
    let stage: Stage
    func makeUIView(context: Context) -> SCNView { stage.view }
    func updateUIView(_ uiView: SCNView, context: Context) {}
}

// MARK: - 14. 画面

enum Theme {
    static let gold = Color(red: 0.88, green: 0.72, blue: 0.40)
    static let paleGold = Color(red: 0.97, green: 0.89, blue: 0.70)
    static let wine = Color(red: 0.55, green: 0.09, blue: 0.14)
    static let panel = Color.black.opacity(0.58)
    static func serif(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: s, weight: w, design: .serif) }
}

struct GoldButton: ButtonStyle {
    var filled = true
    var tint: Color = Theme.gold
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(filled ? Color.black : Theme.paleGold)
            .padding(.vertical, 11)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(filled ? AnyShapeStyle(LinearGradient(colors: [Theme.paleGold, tint], startPoint: .top, endPoint: .bottom))
                                 : AnyShapeStyle(Color.black.opacity(0.5)))
            )
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(filled ? 0.9 : 0.55), lineWidth: 1))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
    }
}

struct PanelBack: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.gold.opacity(0.28), lineWidth: 1))
    }
}

extension View {
    func panel() -> some View { modifier(PanelBack()) }
}

struct RootScreen: View {
    @StateObject private var hub = GameHub()
    @StateObject private var stage = Stage()
    @AppStorage("bgm") private var bgm = true
    @AppStorage("sfx") private var sfx = true
    @AppStorage("bright") private var bright = 0.0
    @AppStorage("quality") private var quality = Quality.high.rawValue
    @State private var showSettings = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            StageView(stage: stage).ignoresSafeArea()
            shade.ignoresSafeArea().allowsHitTesting(false)
            content
            if stage.loading { LoadingView().transition(.opacity) }
            if hub.reconnecting { waitCover("ホストに再接続しています…") }
        }
        .animation(.easeInOut(duration: 0.5), value: stage.loading)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) {
            SettingsView(bgm: $bgm, sfx: $sfx, bright: $bright, quality: $quality)
        }
        .alert("お知らせ", isPresented: Binding(get: { hub.notice != nil && hub.screen != .table }, set: { if !$0 { hub.notice = nil } })) {
            Button("OK") { hub.notice = nil }
        } message: { Text(hub.notice ?? "") }
        .task {
            applySettings()
            hub.onSnapshot = { [weak stage] s in stage?.apply(s) }
            hub.onEmote = { [weak stage] a, b in stage?.neckEmote(from: a, to: b) }
            Task { await Sound.shared.prepare() }
            #if DEBUG
            await startDemo()
            #endif
        }
        .task(id: sceneKey) { await dress() }
        .onReceive(settingsKey) { _ in applySettings() }
        .task(id: "\(bgm)\(sfx)\(bright)\(quality)") { applySettings() }
        .task(id: phase) {
            if phase == .active {
                UIApplication.shared.isIdleTimerDisabled = true
                Sound.shared.resume()
                hub.resumed()
            } else { stage.peek(false) }
        }
    }

    private var settingsKey: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
    }

    @ViewBuilder private var content: some View {
        switch hub.screen {
        case .title: TitleView(hub: hub, openSettings: { showSettings = true })
        case .join: JoinView(hub: hub)
        case .lobby: LobbyView(hub: hub)
        case .table: TableView(hub: hub, stage: stage, openSettings: { showSettings = true })
        }
    }

    private var shade: some View {
        ZStack {
            if hub.screen != .table {
                LinearGradient(colors: [.black.opacity(0.80), .black.opacity(0.25), .black.opacity(hub.screen == .lobby ? 0.6 : 0.1)],
                               startPoint: .leading, endPoint: .trailing)
            } else {
                LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func waitCover(_ s: String) -> some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().tint(Theme.gold)
                Text(s).foregroundStyle(.white)
                Button("やめる") { hub.leave() }.buttonStyle(GoldButton(filled: false))
            }
        }
    }

    // MARK: 舞台の準備

    /// 見た目に影響する要素だけを並べたキー
    private var sceneKey: String {
        let cast = hub.players.map { "\($0.id):\($0.animal.rawValue)" }.joined(separator: ",")
        return "\(hub.screen == .table)|\(hub.rules.venue.rawValue)|\(cast)|\(hub.players.isEmpty ? hub.myAnimal.rawValue : 0)"
    }

    private func dress() async {
        if hub.screen == .table {
            let s = hub.snapshot
            await stage.prepare(animals: s?.seats.map(\.player.animal) ?? [], venue: hub.rules.venue)
            if let s = hub.snapshot { stage.reset(); stage.apply(s) }
            #if DEBUG
            Demo.mark("ready")
            #endif
            return
        }
        var cast = hub.players
        if cast.isEmpty {
            let show: [Animal] = [.lion, .fox, .bear, .panther, .wolf]
            cast = [PlayerInfo(id: "me", name: "", animal: hub.myAnimal)] + show.map { PlayerInfo(id: "\($0)", name: "", animal: $0) }
        }
        await stage.prepare(animals: cast.map(\.animal), venue: hub.rules.venue)
        guard !Task.isCancelled, hub.screen != .table else { return }
        stage.reset()
        // ロビーでは自分のキャラクターも見えるよう、カメラを客席側に置く
        let me = hub.players.isEmpty ? 0 : (cast.firstIndex { $0.id == hub.myID } ?? 0)
        if hub.players.isEmpty { stage.configure(players: cast, mySeat: 0) } else {
            let viewer = PlayerInfo(id: "viewer", name: "", animal: hub.myAnimal)
            var list = [viewer]
            list += Array(cast[me...]) + Array(cast[..<me])
            stage.configure(players: Array(list.prefix(7)), mySeat: 0)
        }
        stage.titleShot()
        #if DEBUG
        Demo.mark("ready")
        #endif
    }

    private func applySettings() {
        Sound.shared.effectsOn = sfx
        Sound.shared.musicOn = bgm
        stage.brightness = Float(bright)
        let q = Quality(rawValue: quality) ?? .high
        if stage.quality != q { stage.quality = q }
    }

    #if DEBUG
    private func startDemo() async {
        if let v = Demo.venue {
            hub.rules.venue = v
            hub.rules.blindUpEvery = 0
            hub.openSolo()
            hub.addCPU(); hub.addCPU()
            if Demo.screen != "lobby" { hub.startGame() }
            if Demo.args.contains("-emote") {
                while stage.loading || hub.snapshot == nil { try? await Task.sleep(nanoseconds: 500_000_000) }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                while true {
                    Demo.mark("emote")
                    hub.emote()
                    try? await Task.sleep(nanoseconds: 9_000_000_000)
                    stage.neckEmote(from: 2, to: 3)
                    try? await Task.sleep(nanoseconds: 9_000_000_000)
                }
            }
            if Demo.peek {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                while true { stage.peek(true); try? await Task.sleep(nanoseconds: 300_000_000) }
            }
        } else if Demo.screen == "join" { hub.screen = .join }
    }
    #endif
}

struct LoadingView: View {
    @State private var spin = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 18) {
                HStack(spacing: 16) {
                    ForEach(Array(["♠", "♥", "♣", "♦"].enumerated()), id: \.offset) { i, s in
                        Text(s).font(.system(size: 30))
                            .foregroundStyle(i % 2 == 0 ? Color.white : Color.red)
                            .opacity(spin ? 1 : 0.2)
                            .animation(.easeInOut(duration: 0.6).repeatForever().delay(Double(i) * 0.15), value: spin)
                    }
                }
                Text("会場を準備しています").font(Theme.serif(16)).foregroundStyle(Theme.paleGold)
            }
        }
        .onAppear { spin = true }
    }
}

// MARK: タイトル

struct TitleView: View {
    @ObservedObject var hub: GameHub
    var openSettings: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("ANIMAL").font(Theme.serif(20, .semibold)).kerning(10).foregroundStyle(Theme.gold)
                Text("Hold'em").font(Theme.serif(50, .black)).foregroundStyle(Theme.paleGold)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text("けものたちのテキサスホールデム").font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
                    .padding(.bottom, 8)
                Button { hub.openSolo() } label: { wide("CPUと遊ぶ", "cpu") }.buttonStyle(GoldButton())
                Button { hub.openRoom() } label: { wide("部屋を作る", "person.3.fill") }.buttonStyle(GoldButton(filled: false))
                Button { hub.screen = .join } label: { wide("部屋に入る", "number") }.buttonStyle(GoldButton(filled: false))
                Button { openSettings() } label: { Label("設定", systemImage: "gearshape").font(.system(size: 14)).foregroundStyle(.white.opacity(0.8)).frame(minHeight: 36) }
            }
            .frame(width: 270)
            Spacer()
        }
        .padding(.leading, 28)
        .padding(.vertical, 10)
    }

    private func wide(_ s: String, _ icon: String) -> some View {
        HStack { Image(systemName: icon).frame(width: 26); Text(s); Spacer() }.frame(width: 220)
    }
}

// MARK: 部屋に入る

struct JoinView: View {
    @ObservedObject var hub: GameHub
    @State private var code = ""
    @FocusState private var typing: Bool

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Button { hub.cancelJoin(); hub.screen = .title } label: { Image(systemName: "chevron.left").frame(width: 20) }
                        .buttonStyle(GoldButton(filled: false))
                        .accessibilityLabel("戻る")
                    Text("部屋に入る").font(Theme.serif(24)).foregroundStyle(Theme.paleGold)
                }
                TextField("7文字のコード", text: $code)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .keyboardType(.asciiCapable)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.6)))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.gold.opacity(0.6)))
                    .focused($typing)
                    .submitLabel(.join)
                    .onSubmit { go() }
                HStack {
                    TextField("名前", text: $hub.myName).textFieldStyle(.roundedBorder).frame(width: 150)
                    Button(hub.connecting ? "接続中…" : "入る") { go() }.buttonStyle(GoldButton()).disabled(hub.connecting)
                    if hub.connecting { ProgressView().tint(Theme.gold) }
                }
                Text("ホストと同じ Wi-Fi(またはテザリング)につないでから、ホストの画面に出ているコードを入れてください。")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.75)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
            .frame(width: 370)
            .panel()
            Spacer()
        }
        .padding(.leading, 20)
        .padding(.top, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .onAppear { typing = true }
    }

    private func go() { typing = false; hub.join(code: code) }
}

// MARK: ロビー

struct LobbyView: View {
    @ObservedObject var hub: GameHub
    private var host: Bool { hub.role != .guest }

    var body: some View {
        VStack(spacing: 8) {
            header
            HStack(alignment: .top, spacing: 12) {
                ScrollView(showsIndicators: false) { seats }.frame(maxWidth: .infinity)
                ScrollView(showsIndicators: false) { settings }.frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button { hub.leave() } label: { Image(systemName: "chevron.left").frame(width: 20) }
                .buttonStyle(GoldButton(filled: false))
                .accessibilityLabel("部屋を出る")
            if hub.role == .host {
                VStack(alignment: .leading, spacing: 0) {
                    Text("部屋コード(友達に伝える)").font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                    Text(hub.roomCode ?? "準備中…").font(.system(size: 26, weight: .heavy, design: .monospaced)).foregroundStyle(Theme.paleGold)
                        .textSelection(.enabled)
                }
                if let c = hub.roomCode {
                    ShareLink(item: "ANIMAL Hold'em の部屋コード: \(c)") { Image(systemName: "square.and.arrow.up") }
                        .foregroundStyle(Theme.gold).frame(width: 44, height: 44)
                }
            } else {
                Text(hub.role == .guest ? "ホストの開始を待っています" : "CPUと遊ぶ").font(Theme.serif(22)).foregroundStyle(Theme.paleGold)
            }
            Spacer()
            if host {
                Button { hub.startGame() } label: { Label("ゲーム開始", systemImage: "play.fill") }
                    .buttonStyle(GoldButton())
                    .disabled(hub.players.count < 2)
                    .opacity(hub.players.count < 2 ? 0.5 : 1)
            } else { ProgressView().tint(Theme.gold) }
        }
    }

    private var seats: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("プレイヤー \(hub.players.count) / \(GameHub.maxPlayers)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.gold)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 8) {
                ForEach(hub.players) { p in seat(p) }
                if host && hub.players.count < GameHub.maxPlayers {
                    Button { hub.addCPU() } label: {
                        Label("CPUを追加", systemImage: "plus").font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Theme.gold)
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.gold.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                            .contentShape(Rectangle())
                    }
                }
            }
            Divider().overlay(Theme.gold.opacity(0.3))
            HStack {
                Text("あなた").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.gold)
                TextField("名前", text: $hub.myName).textFieldStyle(.roundedBorder).submitLabel(.done)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(Animal.allCases) { a in animal(a) }
            }
            Text("\(hub.myAnimal.species)\(hub.myAnimal.sex) — \(hub.myAnimal.tagline)").font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
        }
        .padding(12)
        .panel()
    }

    private func seat(_ p: PlayerInfo) -> some View {
        HStack(spacing: 8) {
            Text(p.animal.emoji).font(.system(size: 26))
            VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.system(size: 14, weight: .bold)).foregroundStyle(.white).lineLimit(1)
                Text(p.id == hub.myID ? "あなた" : (p.isCPU ? "CPU" : "友達")).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
            }
            Spacer(minLength: 0)
            if host && p.id != hub.myID {
                Button { hub.remove(p.id) } label: { Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.7)).frame(width: 36, height: 44).contentShape(Rectangle()) }
                    .accessibilityLabel("\(p.name)を外す")
            }
        }
        .padding(.leading, 8)
        .frame(minHeight: 50)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(p.id == hub.myID ? 0.16 : 0.08)))
    }

    private func animal(_ a: Animal) -> some View {
        let on = hub.myAnimal == a
        return Button { hub.myAnimal = a } label: {
            VStack(spacing: 0) {
                Text(a.emoji).font(.system(size: 24))
                Text(a.species).font(.system(size: 10)).foregroundStyle(.white.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 9).fill(on ? Theme.gold.opacity(0.35) : Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(on ? Theme.gold : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(a.species)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(host ? "ゲーム設定" : "ゲーム設定(ホストが決めます)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.gold)
            HStack(spacing: 8) { ForEach(Venue.allCases) { v in venue(v) } }
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("スタート時のチップ").font(.system(size: 13)).foregroundStyle(.white)
                    Spacer()
                    Text("\(hub.rules.startChips)").font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(Theme.paleGold)
                }
                Slider(value: Binding(get: { Double(hub.rules.startChips) }, set: { hub.rules.startChips = Int($0) }), in: 500...10000, step: 500)
                    .tint(Theme.gold)
                let b = hub.rules.blinds(hand: 1)
                Text("ブラインド \(b.small) / \(b.big) から").font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
            }
            row("ブラインドアップ") {
                Picker("", selection: $hub.rules.blindUpEvery) {
                    Text("なし").tag(0); Text("5回ごと").tag(5); Text("10回ごと").tag(10)
                }
            }
            row("持ち時間") {
                Picker("", selection: $hub.rules.turnSeconds) {
                    Text("15秒").tag(15); Text("30秒").tag(30); Text("60秒").tag(60); Text("無制限").tag(0)
                }
            }
            row("CPUの強さ") {
                Picker("", selection: $hub.rules.level) { ForEach(CPULevel.allCases, id: \.self) { Text($0.title).tag($0) } }
            }
        }
        .padding(12)
        .panel()
        .disabled(!host)
    }

    private func row<P: View>(_ t: String, @ViewBuilder _ p: () -> P) -> some View {
        HStack {
            Text(t).font(.system(size: 13)).foregroundStyle(.white).frame(width: 112, alignment: .leading)
            p().pickerStyle(.segmented)
        }
    }

    private func venue(_ v: Venue) -> some View {
        let on = hub.rules.venue == v
        return Button { hub.rules.venue = v } label: {
            VStack(spacing: 4) {
                Image(systemName: v.icon).font(.system(size: 20)).foregroundStyle(on ? Theme.paleGold : .white.opacity(0.7))
                Text(v.title).font(.system(size: 11, weight: .bold)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.center).minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 64)
            .background(RoundedRectangle(cornerRadius: 10).fill(on ? Theme.wine.opacity(0.75) : Color.white.opacity(0.07)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(on ? Theme.gold : .clear, lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: 対戦画面

struct MiniCard: View {
    let card: Card
    var width: CGFloat = 30
    var body: some View {
        VStack(spacing: -2) {
            Text(card.rankLabel).font(.system(size: width * 0.62, weight: .heavy, design: .serif))
            Text(card.suit.symbol).font(.system(size: width * 0.52))
        }
        .foregroundStyle(card.suit.isRed ? Color(red: 0.75, green: 0.05, blue: 0.10) : Color(red: 0.08, green: 0.08, blue: 0.12))
        .frame(width: width, height: width * 1.36)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color(red: 0.98, green: 0.96, blue: 0.91)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(card.suit.symbol)\(card.rankLabel)")
    }
}

struct TableView: View {
    @ObservedObject var hub: GameHub
    @ObservedObject var stage: Stage
    var openSettings: () -> Void
    @State private var raising = false
    @State private var raiseTo = 0.0
    @State private var askLeave = false
    @State private var toast: String?
    @GestureState private var holding = false

    var body: some View {
        GeometryReader { geo in
            if let s = hub.snapshot {
                ZStack {
                    lookPad
                    ForEach(s.seats.filter { $0.id != s.mySeat }) { v in tag(v, s, geo) }
                        .opacity(stage.emoting ? 0 : 1)
                        .animation(.easeInOut(duration: 0.25), value: stage.emoting)
                    VStack(spacing: 6) {
                        topBar(s)
                        if let t = toast { Text(t).font(.system(size: 12)).foregroundStyle(.white).padding(8).panel() }
                        Spacer()
                    }
                    // 公開された手札(名札)に重ならない、卓の手前側に出す
                    if let r = result(s) { banner(r).position(x: geo.size.width / 2, y: geo.size.height * 0.70).allowsHitTesting(false) }
                    VStack { Spacer(); bottom(s, geo.size) }
                    if s.event == .gameOver { GameOverView(hub: hub, snapshot: s) }
                }
            }
        }
        .task(id: holding) { stage.peek(holding) }
        .task(id: hub.snapshot?.seq) { raising = false }
        .task(id: hub.notice) {
            guard let n = hub.notice else { return }
            toast = n
            hub.notice = nil
        }
        .task(id: toast) {
            guard toast != nil else { return }
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled { toast = nil }
        }
        .confirmationDialog(hub.role == .guest ? "退室しますか?" : "ゲームを終了しますか?", isPresented: $askLeave, titleVisibility: .visible) {
            Button(hub.role == .guest ? "退室する" : "終了する", role: .destructive) { hub.leave() }
            Button("続ける", role: .cancel) {}
        }
    }

    /// 画面をなぞると見回せる
    private var lookPad: some View {
        Color.clear.contentShape(Rectangle()).ignoresSafeArea()
            .gesture(DragGesture(minimumDistance: 8)
                .onChanged { stage.lookAround($0.translation.width, $0.translation.height, ended: false) }
                .onEnded { _ in stage.lookAround(0, 0, ended: true) })
    }

    private func topBar(_ s: Snapshot) -> some View {
        HStack(alignment: .top) {
            Button { askLeave = true } label: { Image(systemName: "xmark").foregroundStyle(.white).frame(width: 44, height: 40).background(Circle().fill(Theme.panel)) }
                .accessibilityLabel("終了")
            Spacer()
            HStack(spacing: 14) {
                VStack(spacing: 0) {
                    Text("ポット").font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
                    Text("\(s.pot + s.seats.reduce(0) { $0 + $1.bet })").font(.system(size: 20, weight: .heavy, design: .rounded)).foregroundStyle(Theme.paleGold)
                }
                .frame(minWidth: 58)
                HStack(spacing: 4) {
                    ForEach(0..<5, id: \.self) { i in
                        if i < s.board.count { MiniCard(card: s.board[i]) } else {
                            RoundedRectangle(cornerRadius: 4).stroke(Theme.gold.opacity(0.35), lineWidth: 1).frame(width: 30, height: 41)
                        }
                    }
                }
                VStack(spacing: 0) {
                    Text("\(s.hand)戦目").font(.system(size: 10)).foregroundStyle(.white.opacity(0.7))
                    Text("\(s.small)/\(s.big)").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                }
                .frame(minWidth: 58)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .panel()
            Spacer()
            Button { openSettings() } label: { Image(systemName: "gearshape.fill").foregroundStyle(.white).frame(width: 44, height: 40).background(Circle().fill(Theme.panel)) }
                .accessibilityLabel("設定")
        }
        .padding(.top, 6)
        .padding(.horizontal, 6)
    }

    // MARK: 相手の札

    private func tag(_ v: SeatView, _ s: Snapshot, _ geo: GeometryProxy) -> some View {
        // 3D側は画面全体の座標なので、セーフエリア分を差し引く
        let inset = geo.frame(in: .global).origin
        let p = stage.tags[v.id] ?? CGPoint(x: -500, y: 0)
        let x = min(max(p.x - inset.x, 52), geo.size.width - 52)
        let y = min(max(p.y - inset.y - 24, v.revealed.isEmpty ? 80 : 104), geo.size.height - 120)
        let turn = s.toAct == v.id && s.event == .turn
        return VStack(spacing: 2) {
            if !v.revealed.isEmpty {
                HStack(spacing: 3) { ForEach(v.revealed, id: \.self) { MiniCard(card: $0, width: 25) } }
                if let h = v.handName { Text(h).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.paleGold) }
            }
            HStack(spacing: 4) {
                Text(v.player.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                if !v.player.connected { Image(systemName: "wifi.slash").font(.system(size: 9)).foregroundStyle(.orange) }
            }
            Text(v.out ? "脱落" : "\(v.chips)").font(.system(size: 14, weight: .heavy, design: .rounded)).foregroundStyle(Theme.paleGold)
            if let l = v.last { Text(v.bet > 0 && l != .fold ? "\(l.rawValue) \(v.bet)" : l.rawValue).font(.system(size: 10, weight: .bold)).foregroundStyle(color(l)) }
            else if v.bet > 0 { Text("ブラインド \(v.bet)").font(.system(size: 10)).foregroundStyle(.white.opacity(0.8)) }
            if turn { TimerBar(deadline: hub.deadline, total: Double(s.rules.turnSeconds)) }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minWidth: 84)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.62)))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(turn ? Theme.gold : Color.white.opacity(0.12), lineWidth: turn ? 2 : 1))
        .opacity(v.out ? 0.35 : (v.folded ? 0.72 : 1))
        .fixedSize()
        .position(x: x, y: y)
        .allowsHitTesting(false)
    }

    private func color(_ k: ActKind) -> Color {
        switch k {
        case .fold: return .gray
        case .check: return .white
        case .call: return Color(red: 0.5, green: 0.85, blue: 1)
        case .bet, .raise: return Color(red: 1, green: 0.75, blue: 0.3)
        case .allIn: return Color(red: 1, green: 0.4, blue: 0.35)
        }
    }

    // MARK: 結果

    private func result(_ s: Snapshot) -> String? {
        guard case .award(let shares) = s.event else { return nil }
        var sum: [Int: Int] = [:]
        for p in shares where !p.isRefund { for (w, a) in zip(p.winners, p.shares) { sum[w, default: 0] += a } }
        return sum.sorted { $0.value > $1.value }.map { k, a in
            let v = s.seats[k]
            return "\(k == s.mySeat ? "あなた" : v.player.name)の勝ち +\(a)" + (v.handName.map { "(\($0))" } ?? "")
        }.joined(separator: "\n")
    }

    private func banner(_ t: String) -> some View {
        Text(t).font(Theme.serif(20, .heavy)).foregroundStyle(Theme.paleGold).multilineTextAlignment(.center)
            .padding(.horizontal, 26).padding(.vertical, 8)
            .background(Capsule().fill(LinearGradient(colors: [Theme.wine.opacity(0.92), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().stroke(Theme.gold, lineWidth: 1))
            .transition(.scale.combined(with: .opacity))
    }

    // MARK: 手元

    private func bottom(_ s: Snapshot, _ size: CGSize) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if s.me?.out == false { emoteButton }
                mine(s)
            }
            .frame(width: size.width * 0.27, alignment: .leading)
            Spacer(minLength: 0)
            holdPad(s)
            Spacer(minLength: 0)
            controls(s).frame(width: size.width * 0.40, alignment: .trailing)
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
    }

    private var emoteButton: some View {
        Button { Haptic.tap(); hub.emote() } label: {
            HStack(spacing: 5) { Text("👀").font(.system(size: 18)); Text("首のばし").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(Capsule().fill(Theme.panel))
                .overlay(Capsule().stroke(Theme.gold.opacity(0.5), lineWidth: 1))
                .contentShape(Capsule())
        }
        .disabled(!hub.emoteReady)
        .opacity(hub.emoteReady ? 1 : 0.4)
        .accessibilityLabel("首を伸ばして隣の手札をのぞくふりをする")
    }

    private func mine(_ s: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let m = s.me {
                HStack(spacing: 6) {
                    Text(m.player.animal.emoji).font(.system(size: 22))
                    Text(m.player.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                Text("\(m.chips)").font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundStyle(Theme.paleGold)
                if m.out { Text("脱落 — 観戦中").font(.system(size: 11)).foregroundStyle(.white.opacity(0.75)) }
                else if m.folded { Text("フォールド").font(.system(size: 11)).foregroundStyle(.gray) }
                else if m.bet > 0 { Text("ベット中 \(m.bet)").font(.system(size: 11, weight: .bold)).foregroundStyle(.white.opacity(0.9)) }
            }
        }
        .padding(8)
        .panel()
    }

    private func holdPad(_ s: Snapshot) -> some View {
        let can = s.myHole.count == 2 && s.me?.folded == false
        return VStack(spacing: 3) {
            Spacer(minLength: 0)
            if stage.peeking {
                Text(HandRank.name(HandRank.score(s.myHole + s.board))).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.paleGold)
                    .padding(.horizontal, 10).padding(.vertical, 3).background(Capsule().fill(Color.black.opacity(0.7)))
            } else if can {
                Label("長押しで手札を見る", systemImage: "hand.tap.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 6).background(Capsule().fill(Color.black.opacity(0.55)))
            }
        }
        .frame(minWidth: 150, idealWidth: 200, maxWidth: 230)
        .frame(height: 120)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($holding) { _, st, _ in st = true })
        .allowsHitTesting(can)
        .accessibilityLabel("長押しで手札を見る")
    }

    @ViewBuilder private func controls(_ s: Snapshot) -> some View {
        if let l = s.legal {
            VStack(alignment: .trailing, spacing: 6) {
                if raising { raisePanel(s, l) }
                TimerBar(deadline: hub.deadline, total: Double(s.rules.turnSeconds)).frame(maxWidth: .infinity)
                HStack(spacing: 6) {
                    if !l.canCheck { act("フォールド", nil, Color(white: 0.55)) { hub.act(.fold) } }
                    act(l.canCheck ? "チェック" : (l.toCall >= (s.me?.chips ?? 0) ? "オールイン" : "コール"), l.canCheck ? nil : "\(l.toCall)", Color(red: 0.45, green: 0.75, blue: 0.62)) {
                        hub.act(l.canCheck ? .check : .call)
                    }
                    if l.canRaise {
                        if raising {
                            act(Int(raiseTo) >= l.maxRaiseTo ? "オールイン" : "決定", "\(Int(raiseTo))", Theme.gold) { hub.act(.raise(to: Int(raiseTo))) }
                        } else {
                            act(l.currentBet == 0 ? "ベット" : "レイズ", nil, Theme.gold) {
                                raiseTo = Double(l.minRaiseTo)
                                if l.minRaiseTo >= l.maxRaiseTo { raiseTo = Double(l.maxRaiseTo) }
                                raising = true
                            }
                        }
                    }
                }
            }
        }
    }

    private func act(_ t: String, _ sub: String?, _ c: Color, _ f: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); f() } label: {
            VStack(spacing: 0) {
                Text(t).font(.system(size: 15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                if let sub { Text(sub).font(.system(size: 13, weight: .heavy, design: .rounded)) }
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 11).fill(LinearGradient(colors: [c.opacity(1), c.opacity(0.72)], startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.white.opacity(0.35), lineWidth: 1))
            .contentShape(Rectangle())
        }
    }

    private func raisePanel(_ s: Snapshot, _ l: LegalActions) -> some View {
        let pot = s.pot + s.seats.reduce(0) { $0 + $1.bet }
        let unit = max(5, s.small)
        func snap(_ v: Int) -> Double { Double(max(l.minRaiseTo, min(l.maxRaiseTo, v / 5 * 5))) }
        func of(_ f: Double) -> Double { snap(l.currentBet + Int(Double(pot + l.toCall) * f)) }
        return VStack(spacing: 6) {
            HStack(spacing: 5) {
                quick("最小") { raiseTo = Double(l.minRaiseTo) }
                quick("½") { raiseTo = of(0.5) }
                quick("¾") { raiseTo = of(0.75) }
                quick("ポット") { raiseTo = of(1) }
                quick("全部") { raiseTo = Double(l.maxRaiseTo) }
            }
            HStack(spacing: 6) {
                step("minus") { raiseTo = snap(Int(raiseTo) - unit) }
                if l.maxRaiseTo > l.minRaiseTo {
                    Slider(value: Binding(get: { raiseTo }, set: { raiseTo = $0 >= Double(l.maxRaiseTo) - 1 ? Double(l.maxRaiseTo) : snap(Int($0)) }),
                           in: Double(l.minRaiseTo)...Double(l.maxRaiseTo)).tint(Theme.gold)
                }
                step("plus") { raiseTo = snap(Int(raiseTo) + unit) }
                Button { raising = false } label: { Image(systemName: "xmark").foregroundStyle(.white.opacity(0.8)).frame(width: 34, height: 40).contentShape(Rectangle()) }
                    .accessibilityLabel("レイズをやめる")
            }
        }
        .padding(8)
        .panel()
    }

    private func quick(_ t: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Text(t).font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.paleGold).frame(maxWidth: .infinity, minHeight: 36)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12))).contentShape(Rectangle())
        }
    }
    private func step(_ icon: String, _ f: @escaping () -> Void) -> some View {
        Button(action: f) {
            Image(systemName: icon).font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.paleGold).frame(width: 38, height: 40)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12))).contentShape(Rectangle())
        }
        .accessibilityLabel(icon == "plus" ? "増やす" : "減らす")
    }
}

struct TimerBar: View {
    let deadline: Date?
    let total: Double
    var body: some View {
        if let d = deadline, total > 0 {
            TimelineView(.periodic(from: .now, by: 0.2)) { t in
                let f = max(0, min(1, d.timeIntervalSince(t.date) / total))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(f < 0.25 ? Color.red : Theme.gold).frame(width: g.size.width * f)
                    }
                }
            }
            .frame(height: 4)
        }
    }
}

struct GameOverView: View {
    @ObservedObject var hub: GameHub
    let snapshot: Snapshot
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 10) {
                Text("ゲーム終了").font(Theme.serif(26, .heavy)).foregroundStyle(Theme.paleGold)
                ForEach(Array(snapshot.ranking.enumerated()), id: \.offset) { i, n in
                    HStack(spacing: 12) {
                        Text("\(i + 1)位").font(.system(size: i == 0 ? 18 : 14, weight: .heavy)).foregroundStyle(i == 0 ? Theme.gold : .white.opacity(0.7)).frame(width: 44, alignment: .trailing)
                        Text(n).font(.system(size: i == 0 ? 20 : 15, weight: .bold)).foregroundStyle(.white)
                        Spacer()
                        if i == 0 { Image(systemName: "crown.fill").foregroundStyle(Theme.gold) }
                    }
                }
                HStack(spacing: 10) {
                    Button("タイトルへ") { hub.leave() }.buttonStyle(GoldButton(filled: false))
                    if hub.role != .guest { Button("もう一度") { hub.backToLobby() }.buttonStyle(GoldButton()) }
                    else { Text("ホストの操作を待っています").font(.system(size: 12)).foregroundStyle(.white.opacity(0.7)) }
                }
                .padding(.top, 6)
            }
            .padding(20)
            .frame(width: 340)
            .panel()
        }
    }
}

struct SettingsView: View {
    @Binding var bgm: Bool
    @Binding var sfx: Bool
    @Binding var bright: Double
    @Binding var quality: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("サウンド") {
                    Toggle("BGM・環境音", isOn: $bgm)
                    Toggle("効果音", isOn: $sfx)
                }
                Section("映像") {
                    HStack { Image(systemName: "sun.min"); Slider(value: $bright, in: -1.5...1.5, step: 0.1); Image(systemName: "sun.max") }
                        .accessibilityLabel("明るさ")
                    Picker("画質", selection: $quality) { ForEach(Quality.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) } }
                    Text("動きが重いときや本体が熱くなるときは「軽め」にしてください。").font(.footnote).foregroundStyle(.secondary)
                }
                Section("遊び方") {
                    Text("画面下の中央を長押ししている間だけ、自分の手札が見えます。画面をなぞると会場を見回せます。最後まで残ると、ルールどおり残った人の手札が公開されます。").font(.footnote)
                }
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("閉じる") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - 15. 起動

final class OrientationKeeper: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { .landscape }
}

@main
struct AnimalHoldemMain: App {
    @UIApplicationDelegateAdaptor(OrientationKeeper.self) private var keeper
    var body: some Scene {
        WindowGroup { RootScreen() }
    }
}
