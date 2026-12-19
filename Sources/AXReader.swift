import Foundation
import ApplicationServices
import AppKit

// MARK: - AX helpers

enum AX {
    static func attr(_ el: AXUIElement, _ name: String) -> AnyObject? {
        var v: AnyObject?
        if AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success { return v }
        return nil
    }

    static func string(_ el: AXUIElement, _ name: String) -> String {
        if let v = attr(el, name) {
            if let s = v as? String { return s }
            if let n = v as? NSNumber { return n.stringValue }
        }
        return ""
    }

    static func role(_ el: AXUIElement) -> String { string(el, kAXRoleAttribute) }

    /// Текст элемента: у части веб-узлов он лежит не в AXTitle, а в AXValue.
    static func text(_ el: AXUIElement) -> String {
        let t = string(el, kAXTitleAttribute).trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        return string(el, "AXValue").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func frame(_ el: AXUIElement) -> CGRect {
        var pv: AnyObject?
        var sv: AnyObject?
        AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv)
        AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv)
        var p = CGPoint.zero
        var s = CGSize.zero
        if let v = pv { AXValueGetValue(v as! AXValue, .cgPoint, &p) }
        if let v = sv { AXValueGetValue(v as! AXValue, .cgSize, &s) }
        return CGRect(x: p.x, y: p.y, width: s.width, height: s.height)
    }

    static func children(_ el: AXUIElement) -> [AXUIElement] {
        (attr(el, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func descendants(_ root: AXUIElement, maxDepth: Int = 40) -> [AXUIElement] {
        var out: [AXUIElement] = []
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        while let (el, d) = stack.popLast() {
            out.append(el)
            if d >= maxDepth { continue }
            for c in children(el).reversed() { stack.append((c, d + 1)) }
        }
        return out
    }

    static func press(_ el: AXUIElement) -> Bool {
        AXUIElementPerformAction(el, kAXPressAction as CFString) == .success
    }

    static func isTrusted() -> Bool { AXIsProcessTrusted() }

    /// Состояние переключателя. В части браузеров (Яндекс) оно вообще не отдаётся — тогда nil.
    static func checked(_ el: AXUIElement) -> Bool? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(el, "AXValue" as CFString, &v) == .success else { return nil }
        if let n = v as? NSNumber { return n.intValue != 0 }
        return nil
    }

    /// Навести фокус на элементе и нажать пробел — так веб-переключатели отмечаются надёжнее клика.
    static func pressSpace(on el: AXUIElement) -> Bool {
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(180_000)
        let src = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: src, virtualKey: 0x31, keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: 0x31, keyDown: false) else { return false }
        down.post(tap: .cghidEventTap)
        usleep(60_000)
        up.post(tap: .cghidEventTap)
        usleep(250_000)
        return true
    }

    /// Обычный клик мышью по центру элемента (страховка, если AX-нажатие не сработало).
    @discardableResult
    static func click(_ el: AXUIElement) -> Bool {
        let f = frame(el)
        guard f.width > 0, f.height > 0 else { return false }
        let p = CGPoint(x: f.midX, y: f.midY)
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(150_000)
        return true
    }

    /// Элемент под точкой экрана.
    static func hit(_ p: CGPoint) -> AXUIElement? {
        var el: AXUIElement?
        let sys = AXUIElementCreateSystemWide()
        guard AXUIElementCopyElementAtPosition(sys, Float(p.x), Float(p.y), &el) == .success else { return nil }
        return el
    }

    /// Окно, в котором лежит элемент.
    static func ancestorWindow(_ el: AXUIElement) -> AXUIElement? {
        var cur: AXUIElement? = el
        for _ in 0..<30 {
            guard let c = cur else { return nil }
            if role(c) == "AXWindow" { return c }
            cur = attr(c, kAXParentAttribute) as! AXUIElement?
        }
        return nil
    }

    /// Попадает ли центр элемента в видимую часть окна браузера.
    static func isOnScreen(_ el: AXUIElement) -> Bool {
        let f = frame(el)
        guard f.width > 0, f.height > 0, let win = ancestorWindow(el) else { return false }
        let wf = frame(win)
        guard wf.width > 80, wf.height > 80 else { return false }
        return wf.insetBy(dx: 4, dy: 36).contains(CGPoint(x: f.midX, y: f.midY))
    }

    /// Виден ли элемент (по окну; для веб-содержимого hit-test ненадёжен).
    static func isHittable(_ el: AXUIElement) -> Bool { isOnScreen(el) }

    /// Прокрутить страницу так, чтобы элемент попал в видимую часть.
    static func scrollToVisible(_ el: AXUIElement, in web: AXUIElement, maxSteps: Int = 80) -> Bool {
        if isOnScreen(el) { return true }
        guard let win = ancestorWindow(el) else { return false }
        let wf = frame(win)
        guard wf.width > 80, wf.height > 80 else { return false }
        // прокрутка идёт в окно под курсором — ставим курсор в середину страницы
        let center = CGPoint(x: wf.midX, y: wf.midY)
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: center, mouseButton: .left)?
            .post(tap: .cghidEventTap)
        usleep(150_000)
        for _ in 0..<maxSteps {
            if isOnScreen(el) { return true }
            let ef = frame(el)
            let below = ef.midY > wf.midY
            let delta: Int32 = below ? -120 : 120
            CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0)?
                .post(tap: .cghidEventTap)
            usleep(90_000)
        }
        return isOnScreen(el)
    }

    /// Вписать текст в поле: фокус → выделить всё → вставка из буфера (так страница получает настоящие события ввода).
    /// Запасной путь — прямая запись AXValue. Проверка — чтением значения обратно.
    static func type(_ text: String, into el: AXUIElement) -> Bool {
        func current() -> String { string(el, "AXValue").trimmingCharacters(in: .whitespacesAndNewlines) }
        let want = text.trimmingCharacters(in: .whitespacesAndNewlines)
        AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        usleep(150_000)
        let pb = NSPasteboard.general
        let saved = pb.string(forType: .string)
        pb.clearContents()
        pb.setString(text, forType: .string)
        let src = CGEventSource(stateID: .hidSystemState)
        func key(_ code: CGKeyCode) {
            let d = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
            let u = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
            d?.flags = .maskCommand; u?.flags = .maskCommand
            d?.post(tap: .cghidEventTap); usleep(40_000); u?.post(tap: .cghidEventTap); usleep(120_000)
        }
        key(0)   // ⌘A
        key(9)   // ⌘V
        usleep(250_000)
        var ok = current() == want
        if !ok {
            AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, text as CFString)
            usleep(200_000)
            ok = current() == want
        }
        pb.clearContents()
        if let saved = saved { pb.setString(saved, forType: .string) }
        return ok
    }
}

// MARK: - Browsers

struct BrowserApp {
    let pid: pid_t
    let name: String
    let app: AXUIElement
}

enum Browsers {
    static let known: [String: String] = [
        "ru.yandex.desktop.yandex-browser": "Яндекс",
        "com.google.Chrome": "Chrome",
        "com.apple.Safari": "Safari"
    ]

    static func running() -> [BrowserApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard let bid = app.bundleIdentifier, known[bid] != nil, !app.isTerminated else { return nil }
            return BrowserApp(pid: app.processIdentifier,
                              name: known[bid]!,
                              app: AXUIElementCreateApplication(app.processIdentifier))
        }
    }

    static func frontmost() -> BrowserApp? {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let all = running()
        return all.first(where: { $0.pid == front }) ?? all.first
    }

    /// Все браузеры: активный первым, дальше остальные.
    static func ordered() -> [BrowserApp] {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let all = running()
        return all.filter { $0.pid == front } + all.filter { $0.pid != front }
    }

    static func byPid(_ pid: pid_t) -> BrowserApp? { running().first { $0.pid == pid } }

    /// Веб-область активной вкладки: у приложения берём элемент в фокусе и поднимаемся
    /// до AXWebArea. У Chromium-браузеров (Яндекс, Chrome) так определяется именно открытая вкладка,
    /// а не любая из дерева доступности (оно содержит и фоновые вкладки).
    static func focusedWebArea(of browser: BrowserApp) -> AXUIElement? {
        var fv: AnyObject?
        guard AXUIElementCopyAttributeValue(browser.app, kAXFocusedUIElementAttribute as CFString, &fv) == .success,
              let el = fv as! AXUIElement? else { return nil }
        var cur: AXUIElement? = el
        for _ in 0..<40 {
            guard let c = cur else { break }
            if AX.role(c) == "AXWebArea" { return c }
            cur = AX.attr(c, kAXParentAttribute) as! AXUIElement?
        }
        return nil
    }

    /// Вывести окно браузера на передний план: WebKit отдаёт содержимое страницы
    /// (дерево доступности) только активному окну, у фонового оно пустое.
    @discardableResult
    static func activate(_ pid: pid_t) -> Bool {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { return true }
        app.activate(options: [.activateIgnoringOtherApps])
        usleep(350_000)
        return true
    }

    /// Web-области всех окон браузера: главное окно первым, затем обычные, крупные раньше.
    /// Окно может быть не главным (браузер не в фокусе) — вопрос всё равно должен находиться.
    static func webAreas(of browser: BrowserApp) -> [AXUIElement] {
        let wins = (AX.attr(browser.app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        // Активное (key) окно важнее главного: браузер может держать несколько окон,
        // и читать нужно ту вкладку, которую видит человек.
        let focused = AX.attr(browser.app, kAXFocusedWindowAttribute) as! AXUIElement?
        let orderedWins = wins.sorted { a, b in
            let af = focused.map { CFEqual($0, a) } ?? false
            let bf = focused.map { CFEqual($0, b) } ?? false
            if af != bf { return af }
            let am = (AX.attr(a, "AXMain") as? Bool) ?? false
            let bm = (AX.attr(b, "AXMain") as? Bool) ?? false
            if am != bm { return am }
            let asd = AX.role(a) == "AXStandardWindow"
            let bsd = AX.role(b) == "AXStandardWindow"
            if asd != bsd { return asd }
            let afr = AX.frame(a), bfr = AX.frame(b)
            return afr.width * afr.height > bfr.width * bfr.height
        }
        var result: [AXUIElement] = []
        for w in orderedWins {
            let areas = AX.descendants(w).filter { AX.role($0) == "AXWebArea" }
            result += areas.sorted {
                AX.frame($0).width * AX.frame($0).height > AX.frame($1).width * AX.frame($1).height
            }
        }
        return result
    }
}

// MARK: - Question model

struct OptionItem {
    let text: String
    let element: AXUIElement
    let isChecked: Bool
}

struct QuestionBlock {
    var number: Int?
    var total: Int?
    var text: String
    var sort: String      // Одиночный выбор / Множественный выбор / Ввод ответа
    var options: [OptionItem]
    var timer: String?
    var answerButton: AXUIElement?
    var prevButton: AXUIElement?
    var skipButton: AXUIElement?
    var finishButton: AXUIElement?
    var inputField: AXUIElement?
    var webArea: AXUIElement?
    /// «Сопоставление»: левая и правая колонки (буква + текст)
    var leftItems: [String] = []
    var rightItems: [String] = []
    var browserName: String
    var browserPid: pid_t
    var signature: String

    var isSingleChoice: Bool { sort.contains("Одиночный") }
    var isMultiple: Bool { sort.contains("Множественный") }
    var isText: Bool { inputField != nil && options.isEmpty }
    var isMatching: Bool { sort.contains("Сопоставление") || (!leftItems.isEmpty && !rightItems.isEmpty) }
    var isChoice: Bool { isSingleChoice || isMultiple }
}

enum Reader {
    static let timerRegex = try! NSRegularExpression(pattern: "^\\d{1,2}:\\d{2}(:\\d{2})?$")
    static let questionCounter = try! NSRegularExpression(pattern: "^Вопрос\\s+(\\d+)$")
    static let totalRegex = try! NSRegularExpression(pattern: "из\\s+(\\d+)")
    static let anyQuestion = try! NSRegularExpression(pattern: "Вопрос\\s+(\\d+)")
    static let typeWords = ["Одиночный выбор", "Множественный выбор", "Ввод ответа", "Текстовый ответ", "Сопоставление", "Соответствие", "Последовательность", "Упорядочивание"]

    /// На сайте встречаются латинские буквы внутри русских слов («Текcтовый»).
    static func fixLookalikes(_ s: String) -> String {
        let map: [Character: Character] = ["c": "с", "C": "С", "a": "а", "A": "А", "e": "е", "E": "Е",
                                           "o": "о", "O": "О", "p": "р", "P": "Р", "x": "х", "X": "Х"]
        var out = ""
        for ch in s { out.append(map[ch].map { String($0) } ?? String(ch)) }
        return out
    }

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func capture(_ re: NSRegularExpression, _ s: String, _ group: Int) -> String? {
        guard let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              let r = Range(m.range(at: group), in: s) else { return nil }
        return String(s[r])
    }

    static func read(from browser: BrowserApp) -> QuestionBlock? {
        if let focused = Browsers.focusedWebArea(of: browser) {
            // Активная вкладка известна — читаем только её (фоновая может показать другой вопрос)
            return read(web: focused, browser: browser)
        }
        for web in Browsers.webAreas(of: browser) {
            if let q = read(web: web, browser: browser) { return q }
        }
        return nil
    }

    static func read(pid: pid_t) -> QuestionBlock? {
        Browsers.byPid(pid).flatMap { read(from: $0) }
    }

    /// Первый вопрос среди всех браузеров: активный первым.
    static func readAny() -> QuestionBlock? {
        for b in Browsers.ordered() {
            if let q = read(from: b) { return q }
        }
        return nil
    }

    /// То же, но при неудаче по очереди выводит браузеры с окнами на передний план и читает снова.
    static func readAny(activating: Bool) -> QuestionBlock? {
        if let q = readAny() { return q }
        guard activating else { return nil }
        for b in Browsers.ordered() {
            guard !Browsers.webAreas(of: b).isEmpty else { continue }
            Browsers.activate(b.pid)
            for _ in 0..<6 {
                if let q = read(from: b) { return q }
                usleep(250_000)
            }
        }
        return nil
    }

    static func read(web: AXUIElement, browser: BrowserApp) -> QuestionBlock? {
        let nodes = AX.descendants(web)
        var texts: [(String, CGRect)] = []
        var options: [OptionItem] = []
        var answerBtn: AXUIElement?
        var prevBtn: AXUIElement?
        var skipBtn: AXUIElement?
        var finishBtn: AXUIElement?
        var inputField: AXUIElement?

        for el in nodes {
            let role = AX.role(el)
            let t = (AX.string(el, kAXTitleAttribute)).trimmingCharacters(in: .whitespacesAndNewlines)
            let v = (AX.string(el, "AXValue")).trimmingCharacters(in: .whitespacesAndNewlines)
            switch role {
            case "AXStaticText", "AXHeading":
                let s = t.isEmpty ? v : t
                if !s.isEmpty { texts.append((s, AX.frame(el))) }
            case "AXRadioButton":
                if AX.string(el, "AXSubrole") != "AXTabButton", !t.isEmpty {
                    options.append(OptionItem(text: t, element: el, isChecked: AX.string(el, "AXValue") == "1"))
                }
            case "AXTextArea", "AXTextField":
                // поле ответа на странице теста (адресная строка браузера — вне веб-области)
                let f = AX.frame(el)
                if f.width > 200, f.height > 15, inputField == nil { inputField = el }
            case "AXCheckBox":
                if !t.isEmpty { options.append(OptionItem(text: t, element: el, isChecked: AX.string(el, "AXValue") == "1")) }
            case "AXButton":
                switch t {
                case "Ответить": answerBtn = el
                case let s where s.hasPrefix("< Предыдущий"): prevBtn = el
                case let s where s.hasPrefix("Пропустить"): skipBtn = el
                case let s where s.hasPrefix("Сдать тест"): finishBtn = el
                default: break
                }
            default: break
            }
        }

        // Question number: "Вопрос 5" + "из 10"
        var number: Int?
        var total: Int?
        for (s, _) in texts where s.contains("Вопрос") || s.contains("из ") {
            if let n = capture(anyQuestion, s, 1), let i = Int(n), number == nil { number = i }
            if let n = capture(totalRegex, s, 1), let i = Int(n), total == nil { total = i }
        }

        // Timer: clock-like text in the upper part of the page
        let timer = texts
            .filter { matches(timerRegex, $0.0) }
            .min(by: { $0.1.minY < $1.1.minY })?.0

        // Type of question
        var sort = ""
        for (s, _) in texts {
            let fixed = fixLookalikes(s)
            if typeWords.contains(where: { fixed.contains($0) }) {
                if sort.isEmpty || s.count < sort.count { sort = fixed }
            }
        }

        // Question body: the text block right below the "Вопрос:" label
        var body = ""
        if let label = texts.first(where: { $0.0 == "Вопрос:" }) {
            // вопрос бывает коротким («… – это уменьшённый объём памяти»), поэтому порог ширины маленький;
            // сноски и подписи полей пропускаем
            let skipPrefixes = ["Внимание", "Тип ответа", "Введите ответ", "Составьте", "Пропустить"]
            let candidates = texts
                .filter { t, f in
                    guard f.minY > label.1.maxY - 4, f.width > 80 else { return false }
                    return !skipPrefixes.contains { t.hasPrefix($0) }
                }
                .sorted { $0.1.minY < $1.1.minY }
            if let first = candidates.first { body = first.0 }
        }
        if body.isEmpty {
            // fallback: самый заметный текст над вариантами, но не ФИО из шапки страницы
            let top = options.map { AX.frame($0.element).minY }.min() ?? 600
            let nameRe = "^[А-ЯЁ][а-яё]+ [А-ЯЁ][а-яё]+( [А-ЯЁ][а-яё]+)?$"
            body = texts.filter { t, f in
                f.maxY < top && t.count > 25
                    && t.range(of: nameRe, options: .regularExpression) == nil
            }
            .max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height })?.0 ?? ""
        }

        // «Сопоставление»: строки вида «A. текст» слева и «D. текст» справа.
        // Колонки различаем по разрыву в координатах: правая колонка начинается с большого отступа.
        var found: [(item: String, x: CGFloat)] = []
        var seen = Set<String>()
        let re = try! NSRegularExpression(pattern: "^([A-ZА-Я])\\.\\s+(.+)$")
        for (s, f) in texts {
            let ns = s as NSString
            guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges >= 3 else { continue }
            let letter = ns.substring(with: m.range(at: 1))
            let label = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            let item = "\(letter). \(label)"
            guard seen.insert(item).inserted else { continue }
            found.append((item, f.midX))
        }
        var left: [String] = []
        var right: [String] = []
        if found.count >= 2 {
            let xs = found.map { $0.x }.sorted()
            var split = AX.frame(web).midX
            var best: CGFloat = 0
            if xs.count >= 2 {
                for i in 1..<xs.count {
                    let gap = xs[i] - xs[i - 1]
                    if gap > best { best = gap; split = (xs[i] + xs[i - 1]) / 2 }
                }
            }
            if best < 60 { split = AX.frame(web).midX }
            for f in found {
                if f.x < split { left.append(f.item) } else { right.append(f.item) }
            }
        }

        // «Последовательность»: элементы одного списка, порядок задаётся перетаскиванием
        if sort.contains("Последовательность") || sort.contains("Упорядочивание") {
            if left.isEmpty {
                var seq: [(String, CGFloat)] = []
                let qBottom = (texts.first { $0.0 == body }?.1.maxY) ?? 0
                for (t, f) in texts {
                    guard f.minY > qBottom, t.count > 2, t.count < 120 else { continue }
                    if t.hasPrefix("Внимание") || t.hasPrefix("Тип ответа") { continue }
                    if t.hasPrefix("Вопрос ") || t == sort { continue }
                    if ["Ответить", "Пропустить", "Сдать тест", "Предыдущий", "Далее"].contains(t) { continue }
                    seq.append((t, f.minY))
                }
                left = seq.sorted { $0.1 < $1.1 }.map { $0.0 }
            }
        }

        guard !body.isEmpty else { return nil }
        // Skip pages that are not a test question
        if answerBtn == nil && options.isEmpty && inputField == nil { return nil }

        options.sort { AX.frame($0.element).minY < AX.frame($1.element).minY }

        let sig = "\(number ?? 0)|\(body)|\(options.map(\.text).joined(separator: "|"))"
        if sort.isEmpty, body.contains("Сопоставьте"), !left.isEmpty, !right.isEmpty { sort = "Сопоставление" }
        var block = QuestionBlock(number: number, total: total, text: body, sort: sort, options: options,
                             timer: timer, answerButton: answerBtn, prevButton: prevBtn,
                             skipButton: skipBtn, finishButton: finishBtn, inputField: inputField,
                             webArea: web,
                             browserName: browser.name, browserPid: browser.pid, signature: sig)
        if sort.contains("Сопоставление") || !left.isEmpty {
            block.leftItems = left
            block.rightItems = right
        }
        return block
    }

    /// Элемент по тексту (сравнение нормализованное: «A. Пренатальные» находит «Пренатальные»).
    static func element(matching text: String, in web: AXUIElement?) -> AXUIElement? {
        guard let web = web else { return nil }
        let want = Store.normalize(text)
        guard !want.isEmpty else { return nil }
        var best: AXUIElement?
        for el in AX.descendants(web) {
            let role = AX.role(el)
            guard role == "AXStaticText" || role == "AXHeading" else { continue }
            let t = AX.text(el)
            guard !t.isEmpty else { continue }
            let have = Store.normalize(t)
            if have == want { return el }
            if best == nil, !have.isEmpty, (want.contains(have) || have.contains(want)) { best = el }
        }
        return best
    }

    /// Перетаскивание одного элемента на другой (для «Сопоставления» и «Последовательности»).
    static func drag(_ from: AXUIElement, to target: AXUIElement) -> Bool {
        let a = AX.frame(from), b = AX.frame(target)
        guard a.width > 0, a.height > 0, b.width > 0, b.height > 0 else { return false }
        let start = CGPoint(x: a.midX, y: a.midY)
        let end = CGPoint(x: b.midX, y: b.midY)
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(150_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: start, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(120_000)
        for i in 1...14 {
            let t = Double(i) / 14.0
            let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
            CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
            usleep(45_000)
        }
        usleep(150_000)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: end, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(120_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: end, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(250_000)
        return true
    }

    /// Клик по строке с текстом варианта: в веб-страницах часто срабатывает именно подпись,
    /// а сам радиокнопка на AX-нажатие не реагирует.
    static func clickByLabel(_ text: String, web: AXUIElement?) -> Bool {
        guard let web = web else { return false }
        let want = Store.normalize(text)
        for el in AX.descendants(web) {
            let role = AX.role(el)
            guard role == "AXStaticText" || role == "AXHeading" || role == "AXButton" else { continue }
            let t = AX.text(el)
            guard !t.isEmpty, Store.normalize(t) == want else { continue }
            if AX.press(el) { usleep(300_000); return true }
            let f = AX.frame(el)
            if f.width > 0 { return AX.click(el) }
        }
        return false
    }

    /// Привести вариант к нужному состоянию (для галочек — включить/выключить).
    /// После прокрутки ссылки на элементы устаревают, поэтому страница перечитывается
    /// и нажатие делается по свежему элементу.
    @discardableResult
    static func select(_ option: OptionItem, want: Bool = true, pid: pid_t? = nil, web: AXUIElement? = nil) -> Bool {
        let readable = AX.checked(option.element) != nil
        if readable, option.isChecked == want { return true }
        func reread() -> OptionItem? {
            let q = pid.flatMap { Reader.read(pid: $0) } ?? Browsers.frontmost().flatMap { Reader.read(from: $0) }
            return q?.options.first { Store.normalize($0.text) == Store.normalize(option.text) }
        }
        if let web = web { _ = AX.scrollToVisible(option.element, in: web) }
        usleep(150_000)
        var target = reread() ?? option
        if target.isChecked == want { return true }
        // 1) фокус + пробел: браузеры меняют состояние именно от клавиатуры
        if AX.pressSpace(on: target.element) {
            if let now = reread() {
                if now.isChecked == want { return true }
                if AX.checked(now.element) == nil { return true }
            }
        }
        if AX.press(target.element) {
            usleep(400_000)
            if let now = reread() {
                if now.isChecked == want { return true }
                if AX.checked(now.element) == nil { return true }   // состояние не отдаётся — нажатие принято
            }
        }
        // второй способ: нажать по строке с текстом варианта
        if clickByLabel(option.text, web: web) {
            usleep(400_000)
            if let now = reread() {
                if now.isChecked == want { return true }
                if AX.checked(now.element) == nil { return true }
            }
        }
        if let fresh = reread() { target = fresh }
        let f = AX.frame(target.element)
        guard f.width > 0 else { return false }
        let p = CGPoint(x: f.midX, y: f.midY)
        let src = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(60_000)
        CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(400_000)
        if let now = reread() {
            if now.isChecked == want { return true }
            if AX.checked(now.element) == nil { return true }
        }
        return false
    }
}
