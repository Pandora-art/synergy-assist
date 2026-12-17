import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct KnownAnswer {
    let text: String
    let confidence: Double
    let source: String
    let reason: String
}

final class Store {
    static let shared = Store()
    private var db: OpaquePointer?
    let path: String

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SynergyAssist", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        path = dir.appendingPathComponent("questions.db").path
        if sqlite3_open(path, &db) != SQLITE_OK {
            NSLog("SynergyAssist: cannot open db at \(path)")
        }
        sqlite3_exec(db, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(db, """
        CREATE TABLE IF NOT EXISTS q(
            id INTEGER PRIMARY KEY,
            norm TEXT UNIQUE NOT NULL,
            text TEXT,
            opts TEXT,
            answer TEXT,
            confidence REAL DEFAULT 0,
            source TEXT,
            reason TEXT,
            topic TEXT,
            verified INTEGER DEFAULT 0,
            hits INTEGER DEFAULT 0,
            created REAL,
            updated REAL
        );
        CREATE TABLE IF NOT EXISTS log(
            id INTEGER PRIMARY KEY,
            norm TEXT,
            chosen TEXT,
            ok INTEGER,
            ts REAL
        );
        """, nil, nil, nil)
    }

    // MARK: normalize

    static func normalize(_ s: String) -> String {
        var t = s.lowercased()
        t = t.replacingOccurrences(of: "ё", with: "е")
        t = t.replacingOccurrences(of: "…", with: "...")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " "))
        t = String(t.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " })
        t = t.split(separator: " ").joined(separator: " ")
        return t
    }

    static func tokens(_ s: String) -> Set<String> {
        Set(normalize(s).split(separator: " ").map(String.init).filter { $0.count > 2 })
    }

    private func bind(_ stmt: OpaquePointer?, _ idx: Int32, _ v: String?) {
        if let v = v { sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, idx) }
    }

    // MARK: lookup

    func exact(_ norm: String) -> KnownAnswer? {
        let sql = "SELECT answer, confidence, source, reason FROM q WHERE norm = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, norm)
        if sqlite3_step(stmt) == SQLITE_ROW {
            let answer = String(cString: sqlite3_column_text(stmt, 0) ?? UnsafePointer<UInt8>(bitPattern: 0)!)
            return KnownAnswer(text: answer,
                               confidence: sqlite3_column_double(stmt, 1),
                               source: String(cString: sqlite3_column_text(stmt, 2) ?? UnsafePointer<UInt8>(bitPattern: 0)!),
                               reason: sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "")
        }
        return nil
    }

    func fuzzy(_ question: String) -> (KnownAnswer, Double)? {
        let target = Store.tokens(question)
        guard target.count >= 3 else { return nil }
        var best: (KnownAnswer, Double)?
        let sql = "SELECT norm, answer, confidence, source, reason FROM q WHERE answer IS NOT NULL AND answer != ''"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let norm = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let answer = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let confidence = sqlite3_column_double(stmt, 2)
            let source = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            let reason = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
            let other = Set(norm.split(separator: " ").map(String.init))
            let inter = target.intersection(other).count
            let union = target.union(other).count
            guard union > 0 else { continue }
            let score = Double(inter) / Double(union)
            if score > (best?.1 ?? 0) {
                best = (KnownAnswer(text: answer, confidence: confidence, source: source, reason: reason), score)
            }
        }
        if let b = best, b.1 >= 0.72 { return b }
        return nil
    }

    // MARK: write

    func save(question: String, options: [String], answer: String, confidence: Double,
              source: String, reason: String, topic: String = "") {
        let norm = Store.normalize(question)
        let opts = (try? JSONEncoder().encode(options)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        let now = Date().timeIntervalSince1970
        let sql = """
        INSERT INTO q(norm, text, opts, answer, confidence, source, reason, topic, created, updated)
        VALUES(?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(norm) DO UPDATE SET
            answer = excluded.answer,
            confidence = excluded.confidence,
            source = excluded.source,
            reason = excluded.reason,
            updated = excluded.updated
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, norm)
        bind(stmt, 2, question)
        bind(stmt, 3, opts)
        bind(stmt, 4, answer)
        sqlite3_bind_double(stmt, 5, confidence)
        bind(stmt, 6, source)
        bind(stmt, 7, reason)
        bind(stmt, 8, topic)
        sqlite3_bind_double(stmt, 9, now)
        sqlite3_bind_double(stmt, 10, now)
        sqlite3_step(stmt)
    }

    /// Ответ помечен неверным — убрать его из базы, чтобы подсказка не повторялась.
    func forget(question: String) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "UPDATE q SET answer = '' WHERE norm = ?", -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, Store.normalize(question))
        sqlite3_step(stmt)
    }

    func log(question: String, chosen: String, ok: Bool?) {
        let norm = Store.normalize(question)
        let sql = "INSERT INTO log(norm, chosen, ok, ts) VALUES(?,?,?,?)"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, norm)
        bind(stmt, 2, chosen)
        if let ok = ok { sqlite3_bind_int(stmt, 3, ok ? 1 : 0) } else { sqlite3_bind_null(stmt, 3) }
        sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
        sqlite3_step(stmt)
    }

    func stats() -> (questions: Int, answers: Int, solved: Int) {
        var q = 0, a = 0, s = 0
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM q", -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW {
            q = Int(sqlite3_column_int(stmt, 0))
        }
        sqlite3_finalize(stmt)
        stmt = nil
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM q WHERE answer IS NOT NULL AND answer != ''", -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW {
            a = Int(sqlite3_column_int(stmt, 0))
        }
        sqlite3_finalize(stmt)
        stmt = nil
        if sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM log", -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW {
            s = Int(sqlite3_column_int(stmt, 0))
        }
        sqlite3_finalize(stmt)
        return (q, a, s)
    }
}

// MARK: - тренировка и экспорт

struct QuizItem {
    let text: String
    let options: [String]
    let answer: String
}

extension Store {
    func randomQuestions(limit: Int) -> [QuizItem] {
        var items: [QuizItem] = []
        let sql = """
        SELECT text, opts, answer FROM q
        WHERE answer IS NOT NULL AND answer != '' AND opts IS NOT NULL
        ORDER BY RANDOM() LIMIT \(limit)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return items }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let text = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let optsJSON = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "[]"
            let answer = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let opts = (try? JSONDecoder().decode([String].self, from: Data(optsJSON.utf8))) ?? []
            if !text.isEmpty && !opts.isEmpty { items.append(QuizItem(text: text, options: opts, answer: answer)) }
        }
        return items
    }

    func exportCSV() -> String {
        var rows = ["вопрос;варианты;ответ;источник;уверенность"]
        let sql = "SELECT text, opts, answer, source, confidence FROM q ORDER BY updated DESC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return rows.joined(separator: "\n") }
        defer { sqlite3_finalize(stmt) }
        func clean(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let text = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let opts = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let answer = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
            let source = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            let conf = sqlite3_column_double(stmt, 4)
            rows.append([clean(text), clean(opts), clean(answer), clean(source), String(format: "%.2f", conf)].joined(separator: ";"))
        }
        return rows.joined(separator: "\n")
    }

    func recent(_ limit: Int) -> [(text: String, answer: String, source: String)] {
        var out: [(String, String, String)] = []
        let sql = "SELECT text, answer, source FROM q ORDER BY updated DESC LIMIT \(limit)"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append((sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? "",
                        sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? "",
                        sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""))
        }
        return out
    }
}
