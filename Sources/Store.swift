import Foundation
import SQLite3

struct Failure: LocalizedError {
    var errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

final class Store {
    private var db: OpaquePointer?
    private let encoder = PropertyListEncoder()
    private let decoder = PropertyListDecoder()
    init(_ path: String, readOnly: Bool = false) throws {
        if readOnly {
            guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY,nil) == SQLITE_OK else { throw error }
            return
        }
        guard sqlite3_open(path,&db) == SQLITE_OK else { throw error }
        sqlite3_busy_timeout(db,5000)
        try run("PRAGMA journal_mode=WAL")
        try run("CREATE TABLE IF NOT EXISTS cache (kind TEXT, id TEXT, value BLOB, PRIMARY KEY(kind,id))")
    }
    deinit { sqlite3_close(db) }
    private var error: Failure { Failure(String(cString:sqlite3_errmsg(db))) }

    private func run(_ sql: String, _ args: [String] = [], data: Data? = nil,
                     row: ((Data) throws -> Void)? = nil) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK else { throw error }
        defer { sqlite3_finalize(stmt) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i,arg) in args.enumerated() {
            guard sqlite3_bind_text(stmt,Int32(i+1),arg,-1,copy) == SQLITE_OK else { throw error }
        }
        if let data {
            let code = data.withUnsafeBytes { sqlite3_bind_blob(stmt,3,$0.baseAddress,Int32(data.count),copy) }
            guard code == SQLITE_OK else { throw error }
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_DONE: return
            case SQLITE_ROW:
                if let row, let bytes = sqlite3_column_blob(stmt,0) {
                    try row(Data(bytes:bytes,count:Int(sqlite3_column_bytes(stmt,0))))
                }
            default: throw error
            }
        }
    }
    func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do { try work(); try run("COMMIT") }
        catch { try? run("ROLLBACK"); throw error }
    }
    func put<T: Encodable>(_ kind: String, _ value: T, id: String = "") throws {
        try run("INSERT OR REPLACE INTO cache VALUES(?,?,?)",[kind,id],data:encoder.encode(value))
    }
    func read<T: Decodable>(_ kind: String, _ type: T.Type) throws -> [T] {
        var values = [T]()
        try run("SELECT value FROM cache WHERE kind=? ORDER BY id",[kind]) {
            values.append(try self.decoder.decode(type,from:$0))
        }
        return values
    }
    func remove(_ kind: String, _ id: String) throws {
        try run("DELETE FROM cache WHERE kind=? AND id=?",[kind,id])
    }
    func clearDirty() throws { try run("DELETE FROM cache WHERE kind='dirty'") }
    func groups(_ photos: [String: Photo]) throws -> [Series] {
        let ids = try read("groups",[[String]].self).first ?? []
        return ids.map { group in group.compactMap { photos[$0] } }.filter { !$0.isEmpty }
    }
}

struct Revision: Codable {
    var number: Int
    var model: Model
    var keep: Set<String>
}

struct Results {
    var predictions = [String: Prediction]()
    var queue = [String]()
    var model = Model()

    static func calculate(_ groups: [Series], _ h: History, cancelled: () -> Bool = { false }) -> Results? {
        var result = Results()
        var training = [(Int,Series)]()
        for g in groups {
            if cancelled() { return nil }
            if g.contains(where: { h.choices[$0.id] != nil }) {
                training.append((h.touched[g.key] ?? -1,g))
            }
        }
        for (_,g) in training.sorted(by: { $0.0 < $1.0 }) {
            if cancelled() { return nil }
            result.model.train(g,h)
        }
        var pending = [(String,Float,Photo)]()
        for g in groups {
            if cancelled() { return nil }
            let key = g.key
            var prediction = result.model.predict(g,choices:h.choices)
            if let original = h.first[key] {
                for p in g where h.choices[p.id] == nil && !p.protected {
                    if original.before.contains(p.id) { prediction.keep.insert(p.id) }
                    else { prediction.keep.remove(p.id) }
                }
            }
            result.predictions[key] = prediction
            if g.count > 1 && !h.accepted.contains(key) && !h.skipped.contains(key) {
                pending.append((key,prediction.uncertainty,g[0]))
            }
        }
        pending.sort { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
        // During the first ten reviews, sample scenes far from recent examples.
        if h.reviews.count < 10, !pending.isEmpty {
            let recent = Set(h.reviews.suffix(4).compactMap { $0.ids.first })
            let anchors = groups.compactMap { recent.contains($0[0].id) ? $0[0] : nil }
            if !anchors.isEmpty {
                var best = 0, maximum: Float = -1
                for (i,item) in pending.enumerated() {
                    if cancelled() { return nil }
                    let distance = anchors.map { item.2.distance($0) }.min()!
                    if distance > maximum { maximum = distance; best = i }
                }
                pending.swapAt(0,best)
            }
        }
        result.queue = pending.map { $0.0 }
        return result
    }
}

struct Metrics {
    var count = 0, unchanged = 0, matches = 0, keepers = 0, corrections = 0
    mutating func record(_ a: Action, _ predictions: Set<String>) {
        let actual = Set(a.choices.compactMap { $0.value ? $0.key : nil })
        count += 1
        if actual == predictions { unchanged += 1 }
        matches += actual.intersection(predictions).count
        keepers += actual.count
        corrections += actual.symmetricDifference(predictions).count
    }
    var summary: String {
        guard count > 0 else { return "No reviews" }
        let recall = keepers == 0 ? "—" : "\(100*matches/keepers)%"
        return "\(100*unchanged/count)% unchanged · \(recall) keeper recall · " +
            String(format:"%.2f corrections per series",Double(corrections)/Double(count))
    }
}
