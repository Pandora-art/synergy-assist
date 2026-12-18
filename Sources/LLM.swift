import Foundation

struct LLMVerdict {
    let indices: [Int]
    var index: Int { indices.first ?? 0 }
    let confidence: Double
    let reason: String
}

enum LLM {
    /// Блоки ответа: сначала текстовые; если модель израсходовала лимит на рассуждения и текста нет,
    /// берём блоки thinking — JSON ищем там же.
    static func replyText(_ content: [[String: Any]]) -> String {
        let text = content.compactMap { ($0["type"] as? String) == "text" ? $0["text"] as? String : nil }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return text }
        return content.compactMap { ($0["type"] as? String) == "thinking" ? $0["thinking"] as? String : nil }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let base = "https://dsh.mass-ai.ru"
    static var lastError = ""
    static var lastRaw = ""

    static func token() -> String? {
        if let t = ProcessInfo.processInfo.environment["MASSAI_TOKEN"], !t.isEmpty { return t }
        let dsh = ProcessInfo.processInfo.environment["DSH_HOME"]
            ?? NSHomeDirectory() + "/Library/Application Support/MASS AI/dsh"
        let cred = dsh + "/.credentials.yaml"
        guard let text = try? String(contentsOfFile: cred, encoding: .utf8) else {
            lastError = "нет файла \(cred)"; return nil
        }
        for line in text.split(separator: "\n") {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.hasPrefix("MASSAI_TOKEN:") {
                return l.replacingOccurrences(of: "MASSAI_TOKEN:", with: "")
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            }
        }
        lastError = "в credentials нет MASSAI_TOKEN"
        return nil
    }

    static func ask(question: String, options: [String], sort: String, tries: Int = 2) -> LLMVerdict? {
        lastError = ""
        lastRaw = ""
        guard !options.isEmpty else { lastError = "нет вариантов"; return nil }
        guard let token = token() else { return nil }

        let optionsText = options.enumerated().map { "\($0.offset + 1)) \($0.element)" }.joined(separator: "\n")
        let multiple = sort.contains("Множественный")
        let rule = multiple
            ? "В этом вопросе ПРАВИЛЬНЫХ ВАРИАНТОВ НЕСКОЛЬКО (может быть от одного до всех): выбери все верные и только верные. Ответ: {\"answers\": [<номера вариантов числами>], \"confidence\": <0..1>, \"reason\": \"<1-2 предложения по-русски>\"}"
            : "Выбери единственный правильный вариант. Если правильных несколько — выбери самый точный по закону. Ответ: {\"answer\": <номер варианта числом>, \"confidence\": <0..1>, \"reason\": \"<1-2 предложения по-русски>\"}"
        let sys = """
        Ты — эксперт по социальной работе, социальному обеспечению, охране труда и нормативным \
        документам РФ (ФЗ-181, ФЗ-178, ГОСТ, приказы Минтруда). Тебе дают вопрос теста и варианты \
        ответа. \(rule) Отвечай ТОЛЬКО JSON без пояснений вокруг.
        """
        let user = "Вопрос: \(question)\nТип: \(sort)\nВарианты:\n\(optionsText)\n\nВерни JSON."

        let body: [String: Any] = [
            "model": "deepseek-flash",
            "max_tokens": 8000,
            "thinking": ["type": "disabled"],
            "system": sys,
            "messages": [["role": "user", "content": user]]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { lastError = "body"; return nil }
        var req = URLRequest(url: URL(string: base + "/api/llm/anthropic/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = data
        req.timeoutInterval = 120

        let sem = DispatchSemaphore(value: 0)
        var status = 0
        var payload = Data()
        var netError: String?

        let cfg = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: cfg)
        session.dataTask(with: req) { d, resp, err in
            defer { sem.signal() }
            if let e = err { netError = e.localizedDescription; return }
            if let http = resp as? HTTPURLResponse { status = http.statusCode }
            if let d = d { payload = d }
        }.resume()
        _ = sem.wait(timeout: .now() + 130)

        if let e = netError { lastError = "сеть: \(e)"; return nil }
        guard status == 200 else {
            lastError = "HTTP \(status): " + (String(data: payload, encoding: .utf8) ?? "").prefix(200).description
            return nil
        }
        guard let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else {
            lastError = "неожиданный ответ: " + (String(data: payload, encoding: .utf8) ?? "").prefix(200).description
            return nil
        }
        var text = replyText(content)
        if text.isEmpty {
            lastError = "пустой ответ модели (stop=\(json["stop_reason"] as? String ?? "?"))"
            if tries > 1 { return ask(question: question, options: options, sort: sort, tries: tries - 1) }
            return nil
        }
        lastRaw = text
        if ProcessInfo.processInfo.environment["SYNERGY_DEBUG"] == "1" { FileHandle.standardError.write("RAW:\n\(text)\n".data(using: .utf8)!) }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Foundation на этой связке macOS/Swift отдаёт битые индексы при срезе строки,
        // поэтому режем через NSString.
        let ns = text as NSString
        let open = ns.range(of: "{")
        let close = ns.range(of: "}", options: .backwards)
        if open.location != NSNotFound, close.location != NSNotFound, open.location < close.location {
            let len = close.location + close.length - open.location
            text = ns.substring(with: NSRange(location: open.location, length: len))
        }
        var parsed: Any?
        do { parsed = try JSONSerialization.jsonObject(with: Data(text.utf8)) } catch {
            lastError = "JSON не разобрался: \(error.localizedDescription) — \(text.prefix(160))"
            return nil
        }
        guard let obj = parsed as? [String: Any] else { lastError = "JSON не словарь"; return nil }
        var nums: [Int] = []
        func num(_ v: Any) -> Int? {
            if let n = v as? NSNumber { return n.intValue }
            if let t = v as? String { return Int(t.trimmingCharacters(in: CharacterSet(charactersIn: "). "))) }
            return nil
        }
        if let arr = obj["answers"] as? [Any] { nums = arr.compactMap(num) }
        else if let arr = obj["answer"] as? [Any] { nums = arr.compactMap(num) }
        else if let a = obj["answer"], let n = num(a) { nums = [n] }
        var seen = Set<Int>()
        nums = nums.filter { $0 >= 1 && $0 <= options.count && seen.insert($0).inserted }
        if !multiple { nums = Array(nums.prefix(1)) }
        guard !nums.isEmpty else {
            lastError = "номер варианта вне диапазона: \(text.prefix(120))"; return nil
        }
        let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0.6
        let reason = (obj["reason"] as? String) ?? ""
        return LLMVerdict(indices: nums.sorted().map { $0 - 1 }, confidence: min(max(conf, 0), 1), reason: reason)
    }
}

// MARK: - поиск в интернете для спорных вопросов

extension LLM {
    static func search(_ query: String) -> [String] {
        guard let token = token() else { return [] }
        var q = query.replacingOccurrences(of: "\n", with: " ")
        if q.count > 120 { q = String(q.prefix(120)) }
        let body: [String: Any] = ["query": q, "max_results": 4]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return [] }
        var req = URLRequest(url: URL(string: base + "/api/llm/tools/search")!)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = data
        req.timeoutInterval = 30

        let sem = DispatchSemaphore(value: 0)
        var snippets: [String] = []
        URLSession.shared.dataTask(with: req) { d, resp, err in
            defer { sem.signal() }
            guard err == nil, let d = d,
                  let http = resp as? HTTPURLResponse, http.statusCode == 200,
                  let obj = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
            let results = (obj["results"] as? [[String: Any]]) ?? (obj["items"] as? [[String: Any]]) ?? []
            for r in results.prefix(4) {
                let title = (r["title"] as? String) ?? ""
                let text = (r["snippet"] as? String) ?? (r["content"] as? String) ?? (r["text"] as? String) ?? ""
                if !text.isEmpty { snippets.append(title + ": " + text) }
            }
        }.resume()
        _ = sem.wait(timeout: .now() + 35)
        return snippets
    }

    static func ask(question: String, options: [String], sort: String, context: String) -> LLMVerdict? {
        guard !options.isEmpty, !context.isEmpty else { return nil }
        let augmented = question + "\n\nСправка из поиска:\n" + String(context.prefix(1800))
        return ask(question: augmented, options: options, sort: sort)
    }
}

// MARK: - вопросы с вводом текста

struct LLMTextVerdict {
    let text: String
    let confidence: Double
    let reason: String
}

extension LLM {
    static func askText(question: String, context: String = "", tries: Int = 2) -> LLMTextVerdict? {
        lastError = ""
        guard let token = token() else { return nil }
        let sys = """
        Ты — эксперт по социальной работе, социальному обеспечению, охране труда и нормативным \
        документам РФ. В тесте вопрос с текстовым ответом: ответ вводят словом или короткой фразой. \
        Если в вопросе есть пропуск («…», «___») — верни ТОЛЬКО пропущенное слово или термин в нужной \
        форме (падеж, число), как он дан в учебниках и законе, без точки и кавычек. \
        Отвечай ТОЛЬКО JSON: {"answer": "<текст для ввода>", "confidence": <0..1>, "reason": "<1-2 предложения по-русски>"}
        """
        var user = "Вопрос: \(question)"
        if !context.isEmpty { user += "\n\nСправка из поиска:\n" + String(context.prefix(1800)) }
        let body: [String: Any] = [
            "model": "deepseek-flash", "max_tokens": 16000, "thinking": ["type": "disabled"], "system": sys,
            "messages": [["role": "user", "content": user + "\n\nВерни JSON."]]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: URL(string: base + "/api/llm/anthropic/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = data
        req.timeoutInterval = 120
        let sem = DispatchSemaphore(value: 0)
        var status = 0
        var payload = Data()
        var netError: String?
        URLSession(configuration: .ephemeral).dataTask(with: req) { d, resp, err in
            defer { sem.signal() }
            if let e = err { netError = e.localizedDescription; return }
            if let http = resp as? HTTPURLResponse { status = http.statusCode }
            if let d = d { payload = d }
        }.resume()
        _ = sem.wait(timeout: .now() + 130)
        if let e = netError { lastError = "сеть: \(e)"; return nil }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else { lastError = "HTTP \(status)"; return nil }
        var text = replyText(content)
        let ns = text as NSString
        let open = ns.range(of: "{"), close = ns.range(of: "}", options: .backwards)
        if open.location != NSNotFound, close.location != NSNotFound, open.location < close.location {
            text = ns.substring(with: NSRange(location: open.location, length: close.location + close.length - open.location))
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let ans = (obj["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !ans.isEmpty else {
            lastError = "ответ не разобрался: \(text.prefix(120))"
            if tries > 1 { return askText(question: question, context: context, tries: tries - 1) }
            return nil
        }
        let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0.6
        return LLMTextVerdict(text: ans, confidence: min(max(conf, 0), 1), reason: (obj["reason"] as? String) ?? "")
    }
}

// MARK: - сопоставление пар

extension LLM {
    struct MatchingResult {
        let pairs: [(left: String, right: String)]
        let confidence: Double
        let reason: String
    }

    static func askMatching(question: String, left: [String], right: [String], tries: Int = 3) -> MatchingResult? {
        lastError = ""
        guard !left.isEmpty, !right.isEmpty, let token = token() else { return nil }
        let sys = """
        Ты — эксперт по дефектологии, логопедии и социальной работе. Отвечай сразу, без рассуждений. \
        В тесте вопрос типа «Сопоставление»: \
        элементы левой колонки нужно поставить в пары с элементами правой. Верни все пары. \
        Отвечай ТОЛЬКО JSON: {"pairs": [["A","F"], ["B","E"]], "confidence": <0..1>, "reason": "<1-2 предложения по-русски>"} \
        где первый элемент пары — буква из левой колонки, второй — буква из правой.
        """
        let user = "Вопрос: \(question)\n\nЛевая колонка:\n" + left.joined(separator: "\n")
            + "\n\nПравая колонка:\n" + right.joined(separator: "\n") + "\n\nВерни JSON."
        let body: [String: Any] = [
            "model": "deepseek-flash", "max_tokens": 2000, "thinking": ["type": "disabled"],
            "system": sys, "messages": [["role": "user", "content": user]]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: URL(string: base + "/api/llm/anthropic/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = data
        req.timeoutInterval = 120
        let sem = DispatchSemaphore(value: 0)
        var status = 0
        var payload = Data()
        var netError: String?
        URLSession(configuration: .ephemeral).dataTask(with: req) { d, resp, err in
            defer { sem.signal() }
            if let e = err { netError = e.localizedDescription; return }
            if let http = resp as? HTTPURLResponse { status = http.statusCode }
            if let d = d { payload = d }
        }.resume()
        _ = sem.wait(timeout: .now() + 130)
        if let e = netError { lastError = "сеть: \(e)"; return nil }
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else { lastError = "HTTP \(status)"; return nil }
        var text = replyText(content)
        // Модель иногда расходует лимит на рассуждения и не даёт JSON — пробуем ещё раз.
        if !text.contains("pairs") && tries > 1 {
            return askMatching(question: question, left: left, right: right, tries: tries - 1)
        }
        let ns = text as NSString
        let open = ns.range(of: "{"), close = ns.range(of: "}", options: .backwards)
        if open.location != NSNotFound, close.location != NSNotFound, open.location < close.location {
            text = ns.substring(with: NSRange(location: open.location, length: close.location + close.length - open.location))
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let raw = obj["pairs"] as? [[String]] else {
            lastError = "пары не разобрались: \(text.prefix(140))"; return nil
        }
        func letter(_ s: String) -> String {
            String(s.trimmingCharacters(in: CharacterSet(charactersIn: ". )")).prefix(1)).uppercased()
        }
        func find(_ l: String, in list: [String]) -> String? { list.first { letter($0) == l } }
        var pairs: [(String, String)] = []
        for p in raw where p.count >= 2 {
            if let l = find(letter(p[0]), in: left), let r = find(letter(p[1]), in: right) { pairs.append((l, r)) }
        }
        guard !pairs.isEmpty else { lastError = "ни одна пара не сопоставилась"; return nil }
        let conf = (obj["confidence"] as? NSNumber)?.doubleValue ?? 0.6
        return MatchingResult(pairs: pairs, confidence: min(max(conf, 0), 1), reason: (obj["reason"] as? String) ?? "")
    }
}

// MARK: - последовательность

extension LLM {
    static func askOrder(question: String, items: [String], tries: Int = 3) -> [String]? {
        lastError = ""
        guard !items.isEmpty, let token = token() else { return nil }
        let sys = """
        Ты — эксперт по социальной работе и дефектологии. Отвечай сразу, без рассуждений. \
        В тесте вопрос «Последовательность»: элементы нужно расположить в правильном порядке. \
        Верни порядок буквами из списка. Отвечай ТОЛЬКО JSON: \
        {"order": ["A","C","B","D"], "confidence": <0..1>, "reason": "<1-2 предложения по-русски>"}
        """
        let list = items.enumerated().map { "\(Character(UnicodeScalar(65 + $0.offset)!))). \($0.element)" }.joined(separator: "\n")
        let body: [String: Any] = [
            "model": "deepseek-flash", "max_tokens": 16000, "thinking": ["type": "disabled"], "system": sys,
            "messages": [["role": "user", "content": "Вопрос: \(question)\nЭлементы:\n\(list)\n\nВерни JSON."]]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        var req = URLRequest(url: URL(string: base + "/api/llm/anthropic/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue(token, forHTTPHeaderField: "x-api-key")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = data
        req.timeoutInterval = 120
        let sem = DispatchSemaphore(value: 0)
        var status = 0
        var payload = Data()
        URLSession(configuration: .ephemeral).dataTask(with: req) { d, resp, _ in
            defer { sem.signal() }
            if let http = resp as? HTTPURLResponse { status = http.statusCode }
            if let d = d { payload = d }
        }.resume()
        _ = sem.wait(timeout: .now() + 130)
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let content = json["content"] as? [[String: Any]] else { lastError = "HTTP \(status)"; return nil }
        var text = replyText(content)
        let ns = text as NSString
        let open = ns.range(of: "{"), close = ns.range(of: "}", options: .backwards)
        if open.location != NSNotFound, close.location != NSNotFound, open.location < close.location {
            text = ns.substring(with: NSRange(location: open.location, length: close.location + close.length - open.location))
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let raw = obj["order"] as? [String] else {
            lastError = "порядок не разобрался: \(text.prefix(120))"
            if tries > 1 { return askOrder(question: question, items: items, tries: tries - 1) }
            return nil
        }
        var ordered: [String] = []
        for letter in raw {
            let l = String(letter.trimmingCharacters(in: CharacterSet(charactersIn: ". )")).prefix(1)).uppercased()
            if let idx = items.indices.first(where: { "\(Character(UnicodeScalar(65 + $0)!))" == l }), !ordered.contains(items[idx]) {
                ordered.append(items[idx])
            }
        }
        if ordered.isEmpty { lastError = "ни один элемент не распознан"; return nil }
        return ordered
    }
}
