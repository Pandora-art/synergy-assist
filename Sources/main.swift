import Foundation
import AppKit

func jsonEscape(_ s: String) -> String {
    var out = ""
    for c in s.unicodeScalars {
        switch c {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        default: out.unicodeScalars.append(c)
        }
    }
    return out
}

func dump(_ q: QuestionBlock) -> String {
    var s = "{\n"
    s += "  \"browser\": \"\(q.browserName)\",\n"
    s += "  \"number\": \(q.number.map(String.init) ?? "null"),\n"
    s += "  \"total\": \(q.total.map(String.init) ?? "null"),\n"
    s += "  \"timer\": \"\(q.timer ?? "")\",\n"
    s += "  \"type\": \"\(jsonEscape(q.sort))\",\n"
    s += "  \"left\": \(q.leftItems.count), \"right\": \(q.rightItems.count),\n"
    s += "  \"question\": \"\(jsonEscape(q.text))\",\n"
    s += "  \"options\": [\n"
    for (i, o) in q.options.enumerated() {
        s += "    {\"n\": \(i + 1), \"checked\": \(o.isChecked), \"text\": \"\(jsonEscape(o.text))\"}\(i < q.options.count - 1 ? "," : "")\n"
    }
    s += "  ]\n}"
    return s
}

/// Вопрос из активного браузера; при необходимости окно браузера выводится вперёд.
func currentQuestion(_ activating: Bool = true) -> QuestionBlock? {
    Reader.readAny(activating: activating)
}

let args = Array(CommandLine.arguments.dropFirst())
switch args.first ?? "" {
case "read":
    guard let q = currentQuestion() else {
        print("{\"error\": \"вопрос не найден\"}"); exit(2)
    }
    print(dump(q))

case "answer":
    guard let q = currentQuestion() else {
        print("вопрос не найден"); exit(2)
    }
    print(q.text)
    for (i, o) in q.options.enumerated() { print("  \(i + 1). \(o.text)") }
    if q.isText {
        if let r = Engine.resolveLocal(q) ?? Engine.resolveWithAI(q), let t = r.text {
            print("\n→ \(t)   [\(r.source), \(Int(r.confidence * 100))%]")
            if !r.reason.isEmpty { print("  \(r.reason)") }
        } else { print("\nответ не найден") }
    } else if q.sort.contains("Последовательность"), let o = Engine.resolveOrder(q) {
        print("\nпорядок: [\(o.source), \(Int(o.confidence * 100))%]")
        for (i, p) in o.pairs.enumerated() { print("  \(i + 1). \(p.left)") }
    } else if q.isMatching, let m = Engine.resolveMatching(q) {
        print("\nпары: [\(m.source), \(Int(m.confidence * 100))%]")
        for p in m.pairs { print("  \(p.left)  →  \(p.right)") }
        if !m.reason.isEmpty { print("  \(m.reason)") }
    } else if let local = Engine.resolveLocal(q), !local.indices.isEmpty {
        print("\n→ " + local.indices.map { "\($0 + 1)) \(q.options[$0].text)" }.joined(separator: "; ") + "   [\(local.source), \(Int(local.confidence * 100))%]")
        if !local.reason.isEmpty { print("  \(local.reason)") }
    } else if let ai = Engine.resolveWithAI(q), !ai.indices.isEmpty {
        print("\n→ " + ai.indices.map { "\($0 + 1)) \(q.options[$0].text)" }.joined(separator: "; ") + "   [ИИ, \(Int(ai.confidence * 100))%]")
        if !ai.reason.isEmpty { print("  \(ai.reason)") }
    } else {
        print("\nответ не найден: \(LLM.lastError)")
    }

case "mark":
    guard args.count >= 2, let n = Int(args[1]), let q = currentQuestion(),
          n >= 1, n <= q.options.count else {
        print("нет вопроса или варианта"); exit(2)
    }
    let opt = q.options[n - 1]
    print("вариант \(n): \(opt.text) — сейчас checked=\(opt.isChecked), виден=\(AX.isHittable(opt.element))")
    let ok = Reader.select(opt, want: true, pid: q.browserPid, web: q.webArea)
    print("отметка: \(ok ? "ок" : "не вышло")")
    usleep(300_000)
    if let fresh = Reader.read(pid: q.browserPid) {
        print("после: " + fresh.options.map { $0.isChecked ? "✓" : "·" }.joined())
    }

case "answer-press":
    guard let q = currentQuestion(), let btn = q.answerButton else {
        print("нет кнопки «Ответить»"); exit(2)
    }
    var btnEl = btn
    if let fresh = Reader.read(pid: q.browserPid), let b = fresh.answerButton { btnEl = b }
    print("кнопка видна: \(AX.isHittable(btnEl))")
    if let web = q.webArea { _ = AX.scrollToVisible(btnEl, in: web) }
    print("после прокрутки: видна=\(AX.isHittable(btnEl))")
    let pressed = AX.press(btnEl)
    print("AX.press: \(pressed)")
    if !pressed {
        AX.click(btnEl)
        print("клик мышью: отправлен")
    }

case "fill":
    guard args.count >= 2, let q = currentQuestion(), let f = q.inputField else {
        print("нет поля ввода"); exit(2)
    }
    print(AX.type(args[1], into: f) ? "вписано" : "не удалось")

case "probe":
    for b in Browsers.ordered() {
        let areas = Browsers.webAreas(of: b)
        print("\(b.name) webAreas=\(areas.count) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")")
        guard !areas.isEmpty else { continue }
        let a = Browsers.activate(b.pid)
        print("  activate -> \(a)")
        let q = Reader.read(from: b)
        print("  read -> \(q == nil ? "nil" : String(q!.text.prefix(40)))")
        if q != nil { break }
    }

case "texts":
    guard let q = Reader.readAny(activating: true), let web = q.webArea else { print("нет вопроса"); exit(2) }
    print("вопрос: \(q.text.prefix(60)) | type=\(q.sort) | опций=\(q.options.count) | поле=\(q.inputField != nil)")
    for el in AX.descendants(web) {
        let r = AX.role(el)
        guard ["AXStaticText", "AXHeading", "AXTextArea", "AXTextField", "AXRadioButton", "AXCheckBox"].contains(r) else { continue }
        let t = AX.string(el, kAXTitleAttribute)
        let v = AX.string(el, "AXValue")
        let f = AX.frame(el)
        print("\(Int(f.midX)),\(Int(f.minY)) \(r) w=\(Int(f.width)) t=\"\(t.prefix(50))\" v=\"\(v.prefix(20))\"")
    }

case "webs":
    for b in Browsers.ordered() {
        for web in Browsers.webAreas(of: b) {
            let f = AX.frame(web)
            let url = AX.string(web, "AXDocument")
            let title = AX.string(web, "AXTitle")
            print("\(b.name) \(Int(f.width))x\(Int(f.height)) doc=\(url.prefix(70)) title=\(title.prefix(40)) hidden=\(AX.attr(web, "AXHidden") ?? "nil" as AnyObject)")
        }
    }

case "focus":
    let sys = AXUIElementCreateSystemWide()
    var fv: AnyObject?
    AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &fv)
    if let el = fv as! AXUIElement? {
        var cur: AXUIElement? = el
        var chain: [String] = []
        for _ in 0..<40 {
            guard let c = cur else { break }
            let t = AX.text(c)
            chain.append("\(AX.role(c))\(t.isEmpty ? "" : " [" + String(t.prefix(30)) + "]")")
            if AX.role(c) == "AXWebArea" { break }
            cur = AX.attr(c, kAXParentAttribute) as! AXUIElement?
        }
        print("фокус: " + chain.joined(separator: " < "))
        if let web = cur, AX.role(web) == "AXWebArea" {
            print("веб-область фокуса: \(AX.frame(web)) title=\(AX.string(web, "AXTitle"))")
            for b in Browsers.running() {
                for w in Browsers.webAreas(of: b) where CFEqual(w, web) { print("совпадает с областью \(b.name)") }
            }
        }
    } else { print("нет фокуса") }

case "tabs":
    guard let b = Browsers.ordered().first(where: { !Browsers.webAreas(of: $0).isEmpty }) else { print("нет"); exit(2) }
    let wins = (AX.attr(b.app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    for w in wins {
        for el in AX.descendants(w) where AX.role(el) == "AXRadioButton" && AX.string(el, "AXSubrole") == "AXTabButton" {
            var title = AX.string(el, kAXTitleAttribute)
            if title.isEmpty { title = AX.string(el, "AXDescription") }
            if title.isEmpty { title = AX.string(el, "AXHelp") }
            if AX.string(el, "AXValue") == "1" {
                print("АКТИВНАЯ: title=\"\(title)\" desc=\(AX.string(el, "AXDescription")) value=\(AX.string(el, "AXValue"))")
            }
            if !title.isEmpty { print("tab: \(title.prefix(50)) value=\(AX.string(el, "AXValue"))") }
            if AX.string(el, "AXValue") == "1" {
                var names: CFArray?
                AXUIElementCopyAttributeNames(el, &names)
                for case let n as String in (names as? [Any] ?? []) where n.contains("Link") || n.contains("Child") || n.contains("Content") || n.contains("Relat") {
                    var v: AnyObject?; AXUIElementCopyAttributeValue(el, n as CFString, &v)
                    if let arr = v as? [AXUIElement] {
                        print("   \(n): " + arr.map { "\(AX.role($0)) \(AX.text($0).prefix(25))" }.joined(separator: ", "))
                    }
                }
            }
        }
    }
    var fv: AnyObject?
    if let app = b.app as AXUIElement?, AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &fv) == .success, let el = fv as! AXUIElement? {
        print("фокус приложения: \(AX.role(el)) \(AX.text(el).prefix(30))")
    } else { print("фокус приложения: nil") }

case "windows":
    for b in Browsers.ordered() {
        let wins = (AX.attr(b.app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        print("\(b.name) pid=\(b.pid) окон=\(wins.count)")
        for w in wins {
            let main = (AX.attr(w, "AXMain") as? Bool) ?? false
            let areas = AX.descendants(w).filter { AX.role($0) == "AXWebArea" }
            print("   окно role=\(AX.role(w)) main=\(main) web=\(areas.count) frame=\(AX.frame(w))")
            for a in areas {
                let d = AX.descendants(a)
                print("      web frame=\(AX.frame(a)) потомков=\(d.count)")
            }
        }
    }

case "attrs":
    guard let q = currentQuestion() else { print("нет вопроса"); exit(2) }
    let n = (args.count > 1 ? Int(args[1]) : 1) ?? 1
    guard n >= 1, n <= q.options.count else { print("нет варианта"); exit(2) }
    let el = q.options[n - 1].element
    var names: CFArray?
    AXUIElementCopyAttributeNames(el, &names)
    for case let name as String in (names as? [Any] ?? []) {
        var v: AnyObject?
        AXUIElementCopyAttributeValue(el, name as CFString, &v)
        let desc: String
        if let a = v as? String { desc = a }
        else if let a = v as? NSNumber { desc = a.stringValue }
        else if v == nil { desc = "nil" }
        else { desc = String(describing: type(of: v!)) }
        print("  \(name) = \(desc.prefix(60))")
    }

case "stats":
    let s = Store.shared.stats()
    print("вопросов: \(s.questions)\nс ответами: \(s.answers)\nответов в тестах: \(s.solved)\nбаза: \(Store.shared.path)")

case "ask":
    guard args.count >= 3 else { print("usage: ask \"вопрос\" \"вариант1|вариант2\" [multi]"); exit(1) }
    let options = args[2].components(separatedBy: "|")
    if let v = LLM.ask(question: args[1], options: options, sort: args.count > 3 ? "Множественный выбор" : "Одиночный выбор") {
        print("→ " + v.indices.map { "\($0 + 1)) \(options[$0])" }.joined(separator: "; ") + "  [\(Int(v.confidence * 100))%]")
        print("  \(v.reason)")
    } else {
        print("ИИ не ответил: \(LLM.lastError)")
    }

case "selftest":
    let norm = Store.normalize("Неверно, что Федеральный закон «О государственной социальной помощи» гласит…")
    print("norm: \(norm)")
    print("tokens: \(Store.tokens(norm).count)")

default:
    // Один экземпляр: второй процесс только мешает (два окна, разные вкладки).
    let sameBundle = NSRunningApplication.runningApplications(withBundleIdentifier: "ru.synergy.assist")
    if sameBundle.count > 1 {
        print("Synergy Assist уже запущен — второй экземпляр не нужен")
        exit(0)
    }
    // Обычный запуск: панель поверх браузера и значок в строке меню.
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
