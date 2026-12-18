import Foundation

struct Resolution {
    var indices: [Int]
    var index: Int? {
        get { indices.first }
        set { indices = newValue.map { [$0] } ?? [] }
    }
    var source: String        // "база", "похожий вопрос", "ИИ", "нет"
    var confidence: Double
    var reason: String
    var pending: Bool = false
    /// для вопросов с вводом текста
    var text: String? = nil
    /// для «Сопоставления»
    var pairs: [(left: String, right: String)] = []
}

enum Engine {
    /// Try to match an answer text against the option list.
    static func optionIndex(for answer: String, in options: [String]) -> Int? {
        let a = Store.normalize(answer)
        if let i = options.firstIndex(where: { Store.normalize($0) == a }) { return i }
        // partial match: option contained in answer or vice versa
        if let i = options.firstIndex(where: {
            let o = Store.normalize($0)
            return !o.isEmpty && (a.contains(o) || o.contains(a))
        }) { return i }
        return nil
    }

    /// Ответ в базе: для множественного выбора — тексты вариантов через перевод строки.
    static func optionIndices(for answer: String, in options: [String]) -> [Int] {
        var out: [Int] = []
        for part in answer.components(separatedBy: "\n") where !part.trimmingCharacters(in: .whitespaces).isEmpty {
            if let i = optionIndex(for: part, in: options), !out.contains(i) { out.append(i) }
        }
        return out.sorted()
    }

    static func resolveLocal(_ q: QuestionBlock) -> Resolution? {
        let norm = Store.normalize(q.text)
        if q.isText {
            if let hit = Store.shared.exact(norm), !hit.text.isEmpty {
                return Resolution(indices: [], source: "база", confidence: max(hit.confidence, 0.99), reason: hit.reason, text: hit.text)
            }
            if let (hit, score) = Store.shared.fuzzy(q.text), !hit.text.isEmpty, !hit.text.contains("\n") {
                return Resolution(indices: [], source: "похожий вопрос", confidence: score, reason: hit.reason, text: hit.text)
            }
            return nil
        }
        if let hit = Store.shared.exact(norm), case let idxs = optionIndices(for: hit.text, in: q.options.map(\.text)), !idxs.isEmpty {
            return Resolution(indices: idxs, source: "база", confidence: max(hit.confidence, 0.99), reason: hit.reason)
        }
        if let (hit, score) = Store.shared.fuzzy(q.text),
           case let idxs = optionIndices(for: hit.text, in: q.options.map(\.text)), !idxs.isEmpty {
            return Resolution(indices: idxs, source: "похожий вопрос", confidence: score, reason: hit.reason)
        }
        return nil
    }

    static func resolveText(_ q: QuestionBlock) -> Resolution? {
        var v = LLM.askText(question: q.text)
        var usedSearch = false
        if (v?.confidence ?? 0) < 0.6 {
            let snippets = LLM.search("закон РФ " + q.text)
            if !snippets.isEmpty, let better = LLM.askText(question: q.text, context: snippets.joined(separator: "\n\n")) {
                usedSearch = true
                if better.confidence >= (v?.confidence ?? 0) { v = better }
            }
        }
        guard let r = v else { return nil }
        Store.shared.save(question: q.text, options: [], answer: r.text, confidence: r.confidence,
                          source: usedSearch ? "ai+поиск" : "ai", reason: r.reason)
        return Resolution(indices: [], source: usedSearch ? "ИИ + источники" : "ИИ",
                          confidence: r.confidence, reason: r.reason, text: r.text)
    }

    static func resolveMatching(_ q: QuestionBlock) -> Resolution? {
        guard let r = LLM.askMatching(question: q.text, left: q.leftItems, right: q.rightItems) else { return nil }
        return Resolution(indices: [], source: "ИИ", confidence: r.confidence, reason: r.reason, pairs: r.pairs)
    }

    static func resolveOrder(_ q: QuestionBlock) -> Resolution? {
        guard let list = LLM.askOrder(question: q.text, items: q.leftItems) else { return nil }
        let pairs = list.map { (left: $0, right: "") }
        return Resolution(indices: [], source: "ИИ", confidence: 0.8, reason: "Порядок от ИИ", pairs: pairs)
    }

    static func resolveWithAI(_ q: QuestionBlock) -> Resolution? {
        if q.isMatching && !q.leftItems.isEmpty { return resolveMatching(q) }
        if q.isText { return resolveText(q) }
        let opts = q.options.map(\.text)
        var verdict = LLM.ask(question: q.text, options: opts, sort: q.sort)
        var usedSearch = false

        // Если ИИ не уверен — уточняем по открытым источникам.
        if (verdict?.confidence ?? 0) < 0.6 {
            let snippets = LLM.search("закон РФ " + q.text)
            if !snippets.isEmpty,
               let better = LLM.ask(question: q.text, options: opts, sort: q.sort, context: snippets.joined(separator: "\n\n")) {
                usedSearch = true
                if better.confidence >= (verdict?.confidence ?? 0) { verdict = better }
            }
        }

        guard let v = verdict else { return nil }
        Store.shared.save(question: q.text, options: opts,
                          answer: v.indices.map { opts[$0] }.joined(separator: "\n"), confidence: v.confidence,
                          source: usedSearch ? "ai+поиск" : "ai", reason: v.reason)
        return Resolution(indices: v.indices,
                          source: usedSearch ? "ИИ + источники" : "ИИ",
                          confidence: v.confidence, reason: v.reason)
    }

    /// Called when the user says the suggested answer was wrong.
    static func reject(_ q: QuestionBlock, answer: String) {
        Store.shared.log(question: q.text, chosen: answer, ok: false)
        Store.shared.forget(question: q.text)
    }

    static func record(_ q: QuestionBlock, chosen: String) {
        Store.shared.log(question: q.text, chosen: chosen, ok: nil)
    }
}
