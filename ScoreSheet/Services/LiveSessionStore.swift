import Foundation
import SwiftData
import CryptoKit

// MARK: - ライブ共有で送る中身

/// 記録係と見る人のあいだでやりとりするメッセージ。
/// 新しい種類は末尾に足す（古い版は知らない種類を読めずに無視するだけなので、互いにつながったまま使える）。
enum LiveMessage: Codable, Equatable {
    /// 卓の最新の内容（記録係 → 見る人）。
    case snapshot(LiveSnapshot)
    /// 記録係が共有をやめた。
    case ended
    /// 「生きている」合図と、いまの版番号（記録係 → 見る人）。数バイトなので通信を詰まらせない。
    case ping(Int)
    /// 記録係のスマホが一時的に別のアプリへ移った（すぐ戻る見込みなので、見る側は切らずに待つ）。
    case away
    /// 手元の版が古いので最新を送ってほしい（見る人 → 記録係）。
    case resync
    /// 参加が認められなかった（PIN ちがい等。記録係 → 見る人）。
    case denied
    /// つないだ直後のあいさつ（見る人 → 記録係。v1.10〜）。どの卓を見たいか・参加情報・手元の版。
    case hello(LiveHello)
    /// 見る人からの「生きている」合図（v1.10〜）。手元の版と送った時刻。記録係は pong で時刻をそのまま返す。
    case probe(LiveProbe)
    /// probe への返事（記録係 → 見る人）。見る側は往復にかかった時間を出せる。
    case pong(Double)
}

struct LiveProbe: Codable, Equatable {
    var rev: Int?
    /// 見る人の端末の時計で送った時刻（同じ端末で差を取るので、端末同士の時計のずれは混ざらない）。
    var sentAt: Double
}

/// 見る人が最初に送るあいさつ。
struct LiveHello: Codable, Equatable {
    var tableID: UUID
    var credential: LiveJoin.Credential
    /// 手元にある版（同じなら丸ごとは送らなくてよい）。
    var rev: Int?
    /// 見る人の端末ID（同じ端末からのつなぎ直しで、古いつながりを片づけるため）。
    var deviceID: String = ""
}

/// ある時点の卓の内容。保存形式はバックアップと共通にして、
/// 見ている側でもそのまま自分の記録として取り込めるようにしている。
struct LiveSnapshot: Codable, Equatable {
    var session: SessionBackup
    var sentAt: Date
    /// 記録係が入力するたびに増える版番号（古い版の記録係からは届かないので省略可）。
    var rev: Int? = nil
}

/// 参加のしかた（QR・PIN）。
/// ・QR には卓ごとの合言葉（key）が入っていて、読めばそのまま参加できる。
/// ・PIN は記録係が任意でかける。見る側は一度通ったら端末に覚えておき、次からは聞かれない。
enum LiveJoin {
    static let scheme = "scoresheet"
    static let host = "live"

    /// 招待に添える参加情報。
    struct Credential: Codable, Equatable {
        var key: String? = nil
        var pinHash: String? = nil
        var isEmpty: Bool { key == nil && pinHash == nil }
    }

    /// PIN は数字のまま送らず、卓ごとに違うハッシュにして送る・覚える。
    static func pinHash(_ pin: String, tableID: UUID) -> String {
        let digest = SHA256.hash(data: Data("\(tableID.uuidString):\(pin)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// 推測されにくい合言葉（QR に入れる）。
    static func makeKey() -> String {
        let chars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        return String((0..<16).map { _ in chars.randomElement()! })
    }

    static func url(tableID: UUID, key: String) -> URL {
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        c.queryItems = [URLQueryItem(name: "t", value: tableID.uuidString),
                        URLQueryItem(name: "k", value: key)]
        return c.url!
    }

    /// QR・リンクから卓IDと合言葉を取り出す。形式がちがえば nil。
    static func parse(_ url: URL) -> (tableID: UUID, key: String)? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host,
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let t = items.first(where: { $0.name == "t" })?.value, let id = UUID(uuidString: t),
              let k = items.first(where: { $0.name == "k" })?.value, !k.isEmpty, k.count <= 64
        else { return nil }
        return (id, k)
    }

    /// 記録係側の判定。PIN をかけていなければ誰でも、かけていれば合言葉か PIN が合う人だけ。
    static func isAllowed(_ cred: Credential?, key: String, pinHash: String?) -> Bool {
        guard let pinHash else { return true }
        guard let cred else { return false }
        return cred.key == key || cred.pinHash == pinHash
    }
}

enum LiveWire {
    static func encode(_ message: LiveMessage) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(message)
    }

    static func decode(_ data: Data) throws -> LiveMessage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(LiveMessage.self, from: data)
    }
}

// MARK: - 卓 ⇄ 保存形式の変換と取り込み

/// 卓（TableSession）と保存形式（SessionBackup）を行き来させる。
/// バックアップの復元と、ライブ共有の受信・保存で共通に使う。
enum LiveSessionStore {

    static func backup(of s: TableSession) -> SessionBackup {
        SessionBackup(
            id: s.id, date: s.date, gameTypeRaw: s.gameTypeRaw,
            participants: s.participants, chips: s.chips,
            pointCoefficientPer1000: s.pointCoefficientPer1000,
            chipPointCoefficient: s.chipPointCoefficient,
            tags: s.tags, memo: s.memo,
            createdAt: s.createdAt, updatedAt: s.updatedAt,
            inputModeRaw: s.inputModeRaw, ruleJSON: s.ruleJSON,
            extrasJSON: s.extrasJSON.isEmpty ? nil : s.extrasJSON,
            rounds: s.sortedRounds.map {
                RoundBackup(id: $0.id, roundNumber: $0.roundNumber,
                            points: $0.points, memo: $0.memo, createdAt: $0.createdAt)
            }
        )
    }

    /// 保存形式から卓を作って context に入れる（保存はしない）。
    @discardableResult
    static func insert(_ s: SessionBackup, into context: ModelContext) -> TableSession {
        let session = TableSession(gameType: GameType(rawValue: s.gameTypeRaw) ?? .yonma,
                                   participants: s.participants)
        session.id = s.id
        session.date = s.date
        session.chips = s.chips
        session.pointCoefficientPer1000 = s.pointCoefficientPer1000
        session.chipPointCoefficient = s.chipPointCoefficient
        session.tags = s.tags
        session.memo = s.memo
        session.createdAt = s.createdAt
        session.updatedAt = s.updatedAt
        session.inputModeRaw = s.inputModeRaw
        session.ruleJSON = s.ruleJSON
        session.extrasJSON = s.extrasJSON ?? ""
        context.insert(session)

        for r in s.rounds {
            let round = RoundResult(roundNumber: r.roundNumber, points: r.points, memo: r.memo)
            round.id = r.id
            round.createdAt = r.createdAt
            round.session = session
            session.rounds.append(round)
            context.insert(round)
        }
        return session
    }

    /// 保存の結果。
    enum SaveOutcome: Equatable {
        case added      // 新しく過去のゲームに加えた
        case updated    // 前に保存した同じ卓を最新の内容に置き換えた
    }

    /// 共有で見ていた卓を、自分のスマホの記録として保存する。
    ///
    /// 参加者は記録係のスマホの名簿IDのままなので、自分の名簿とつなぎ直す。
    /// 1. 同じIDのプレイヤーが名簿にいればそのまま
    /// 2. 同じ名前のプレイヤーがいれば、そのプレイヤーとして記録する（プレイヤー別成績に入る）
    /// 3. どちらもいなければ名簿に追加する（IDは記録係側と同じにして、次回以降も同じ人として扱う）
    @discardableResult
    static func saveCopy(_ snapshot: SessionBackup, into context: ModelContext) throws -> SaveOutcome {
        var players = (try? context.fetch(FetchDescriptor<Player>())) ?? []
        var idMap: [UUID: UUID] = [:]

        for p in snapshot.participants {
            if players.contains(where: { $0.id == p.id }) {
                idMap[p.id] = p.id
                continue
            }
            let name = p.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if let same = players.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == name
            }) {
                idMap[p.id] = same.id
                continue
            }
            let added = Player(name: p.name, colorHex: p.colorHex)
            added.id = p.id
            context.insert(added)
            players.append(added)
            idMap[p.id] = p.id
        }

        let remapped = remap(snapshot, with: idMap)

        // 同じ卓を前に保存していれば置き換える（何度保存しても1件のまま）。
        let targetID = snapshot.id
        let existing = (try? context.fetch(FetchDescriptor<TableSession>(
            predicate: #Predicate { $0.id == targetID }
        ))) ?? []
        for old in existing { context.delete(old) }

        insert(remapped, into: context)
        try context.save()
        return existing.isEmpty ? .added : .updated
    }

    /// 参加者IDを付け替えた保存形式を返す。名前と色は自分の名簿ではなく卓の記録のまま残す。
    static func remap(_ s: SessionBackup, with idMap: [UUID: UUID]) -> SessionBackup {
        func m(_ id: UUID) -> UUID { idMap[id] ?? id }
        var out = s
        out.participants = s.participants.map {
            Participant(id: m($0.id), name: $0.name, colorHex: $0.colorHex)
        }
        out.chips = s.chips.map {
            ChipEntry(id: $0.id, participantID: m($0.participantID), chipCount: $0.chipCount)
        }
        out.rounds = s.rounds.map { r in
            var round = r
            round.points = r.points.map { pt in
                var p = pt
                p.participantID = m(pt.participantID)
                p.busterID = pt.busterID.map(m)
                return p
            }
            return round
        }
        return out
    }
}
