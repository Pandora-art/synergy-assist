import SwiftUI
import AppKit
import Combine

/// Журнал для разбора: что за вопрос, что ответила программа, что сделала.
enum Diag {
    static let path = NSHomeDirectory() + "/Library/Application Support/SynergyAssist/diagnostics.log"
    static func write(_ line: String) {
        let ts = ISO8601DateFormatter().string(from: Date())
        let text = ts + " " + line + "\n"
        guard let data = text.data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil) }
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile(); h.write(data); try? h.close()
        }
    }
    static func short(_ q: QuestionBlock) -> String {
        let t = q.text.replacingOccurrences(of: "\n", with: " ")
        return "[q\(q.number ?? 0)/\(q.total ?? 0)] " + String(t.prefix(90))
    }
}

final class Model: ObservableObject {
    @Published var question: QuestionBlock?
    @Published var resolution: Resolution?
    @Published var status: String = "Открой вопрос теста в браузере"
    @Published var busy = false
    @Published var dbStats: String = ""
    @Published var visible = true
    @Published var trusted = AX.isTrusted()
    /// false — только подсказка (по умолчанию), true — сам отвечает и идёт дальше
    @Published var auto: Bool = UserDefaults.standard.bool(forKey: "autoMode") {
        didSet {
            UserDefaults.standard.set(auto, forKey: "autoMode")
            autoTries.removeAll()
            if auto, let q = question, let r = resolution { autoAnswer(q, r) }
            else if !auto { status = "ручной режим" }
        }
    }
    static let autoMinConfidence = 0.6
    /// Сколько раз пробовали ответить на текущий вопрос (не больше двух: защита от зацикливания).
    private var autoTries: [String: Int] = [:]
    /// только что отвеченный вопрос: не переспрашивать, если страница не сменилась
    private var answeredText = ""
    private var answeredAt = Date.distantPast

    private var timer: Timer?
    private var lastSignature = ""

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: true) { [weak self] _ in
            self?.poll()
        }
        refreshStats()
        trusted = AX.isTrusted()
        poll()
    }

    func refreshStats() {
        let s = Store.shared.stats()
        dbStats = "в базе \(s.questions) вопр. · \(s.solved) ответов"
    }

    /// В авто-режиме панель сама выводит окно браузера вперёд: без этого страница не читается.
    nonisolated static func autoEnabled() -> Bool { UserDefaults.standard.bool(forKey: "autoMode") }

    nonisolated func poll() {
        // Окно браузера выводим вперёд только в авто-режиме и только пока ведём вопрос:
        // иначе панель постоянно переключала бы фокус при пустой странице.
        let wake = Model.autoEnabled() && !lastSignature.isEmpty
        DispatchQueue.global(qos: .userInitiated).async {
            let q = Reader.readAny(activating: wake)
            DispatchQueue.main.async { self.apply(q) }
        }
    }

    private func apply(_ q: QuestionBlock?) {
        trusted = AX.isTrusted()
        guard let q = q else {
            if question != nil {
                question = nil
                resolution = nil
                lastSignature = ""
                status = "Вопрос не найден — открой тест в браузере"
            }
            return
        }
        if q.text == answeredText, Date().timeIntervalSince(answeredAt) < 20 { return }
        if q.signature == lastSignature { return }
        lastSignature = q.signature
        question = q
        status = ""
        resolution = nil
        Diag.write("QUESTION \(Diag.short(q)) | type=\(q.sort.isEmpty ? "?" : q.sort) | opts=\(q.options.count) | text=\(q.isText)")
        if let local = Engine.resolveLocal(q) {
            resolution = local
            status = local.source
            Diag.write("LOCAL hit src=\(local.source) conf=\(Int(local.confidence * 100)) idx=\(local.indices) text=\(local.text ?? "-")")
            autoAnswer(q, local)
        } else if q.sort.contains("Последовательность") && !q.leftItems.isEmpty {
            status = "спрашиваю ИИ про порядок…"
            busy = true
            DispatchQueue.global(qos: .userInitiated).async {
                let ai = Engine.resolveOrder(q)
                DispatchQueue.main.async {
                    self.busy = false
                    if let ai = ai, self.question?.signature == q.signature {
                        self.resolution = ai
                        self.status = "порядок · \(Int(ai.confidence * 100))%"
                        Diag.write("ORDER ok conf=\(Int(ai.confidence * 100)) \(ai.pairs.map { $0.left })")
                        self.autoAnswer(q, ai)
                    } else {
                        self.status = "ИИ не ответил"
                        Diag.write("ORDER FAIL err=\(LLM.lastError)")
                    }
                }
            }
        } else if q.isMatching && !q.leftItems.isEmpty {
            status = "спрашиваю ИИ про пары…"
            busy = true
            DispatchQueue.global(qos: .userInitiated).async {
                let ai = Engine.resolveMatching(q)
                DispatchQueue.main.async {
                    self.busy = false
                    if let ai = ai, self.question?.signature == q.signature {
                        self.resolution = ai
                        self.status = "пары · \(Int(ai.confidence * 100))%"
                        Diag.write("MATCH ok conf=\(Int(ai.confidence * 100)) pairs=\(ai.pairs.map { "\($0.left.prefix(1))-\($0.right.prefix(1))" })")
                        self.autoAnswer(q, ai)
                    } else {
                        self.status = "ИИ не ответил"
                        Diag.write("MATCH FAIL err=\(LLM.lastError)")
                    }
                }
            }
        } else if (q.isChoice && q.options.count > 1) || q.isText {
            status = "спрашиваю ИИ…"
            busy = true
            DispatchQueue.global(qos: .userInitiated).async {
                let ai = Engine.resolveWithAI(q)
                DispatchQueue.main.async {
                    self.busy = false
                    if let ai = ai, self.question?.signature == q.signature {
                        self.resolution = ai
                        self.status = "ИИ · \(Int(ai.confidence * 100))%"
                        self.refreshStats()
                        Diag.write("AI ok src=\(ai.source) conf=\(Int(ai.confidence * 100)) idx=\(ai.indices) text=\(ai.text ?? "-") reason=\(ai.reason)")
                        self.autoAnswer(q, ai)
                    } else if self.question?.signature == q.signature {
                        self.status = "ответ не найден"
                        Diag.write("AI FAIL \(Diag.short(q)) | err=\(LLM.lastError)")
                    }
                }
            }
        } else if !q.text.isEmpty {
            // тип не распознан — всё равно пробуем ответить как на текстовый
            status = "спрашиваю ИИ…"
            busy = true
            DispatchQueue.global(qos: .userInitiated).async {
                let ai = Engine.resolveText(q)
                DispatchQueue.main.async {
                    self.busy = false
                    if let ai = ai, self.question?.signature == q.signature {
                        self.resolution = ai
                        self.status = "ИИ · \(Int(ai.confidence * 100))%"
                        self.refreshStats()
                        Diag.write("AI ok (fallback text) conf=\(Int(ai.confidence * 100)) text=\(ai.text ?? "-")")
                        self.autoAnswer(q, ai)
                    } else {
                        self.status = "ИИ не ответил"
                        Diag.write("AI FAIL fallback \(Diag.short(q)) | err=\(LLM.lastError)")
                    }
                }
            }
        }
    }

    /// страница могла смениться, пока панель показывала старый вопрос
    private func freshQuestion() -> QuestionBlock? {
        guard let q = question else { return nil }
        if let fresh = Reader.read(pid: q.browserPid) {
            if fresh.signature != q.signature { lastSignature = ""; poll(); return nil }
            return fresh
        }
        return q
    }

    /// Клик по варианту в панели: одиночный — выбрать; множественный — переключить галочку.
    func choose(_ idx: Int) {
        guard let q = freshQuestion(), idx < q.options.count else { return }
        let opt = q.options[idx]
        DispatchQueue.global(qos: .userInitiated).async {
            if q.isMultiple { Reader.select(opt, want: !opt.isChecked) } else { Reader.select(opt) }
            Engine.record(q, chosen: opt.text)
            DispatchQueue.main.async { self.lastSignature = ""; self.poll() }
        }
    }

    /// Привести отметки на странице к подсказке. true — страница действительно в нужном состоянии.
    private func fill(_ q: QuestionBlock, wanted: Set<Int>) -> Bool {
        if q.isMultiple {
            for (i, opt) in q.options.enumerated() {
                Reader.select(opt, want: wanted.contains(i), pid: q.browserPid, web: q.webArea)
            }
        } else if let i = wanted.first {
            Reader.select(q.options[i], pid: q.browserPid, web: q.webArea)
        }
        Browsers.activate(q.browserPid)
        usleep(200_000)
        guard let fresh = Reader.read(pid: q.browserPid), fresh.signature == q.signature else {
            Diag.write("FILL no page/\(q.number ?? 0)")
            return false
        }
        let now = Set(fresh.options.enumerated().filter { $0.element.isChecked }.map { $0.offset })
        // Яндекс не отдаёт состояние переключателей: если оно не читается ни у одного варианта,
        // считаем нажатия выполненными (проверкой будет переход к следующему вопросу).
        let readable = fresh.options.contains { AX.checked($0.element) != nil }
        if !readable {
            Diag.write("FILL state unreadable — принято нажатие wanted=\(wanted.sorted())")
            return true
        }
        if now != wanted { Diag.write("FILL state wanted=\(wanted.sorted()) got=\(now.sorted())") }
        return now == wanted
    }

    /// Разложить пары перетаскиванием: левый элемент на правый.
    /// Возвращает true, если удалось перетащить хотя бы одну пару.
    private func fillPairs(_ q: QuestionBlock, _ r: Resolution) -> Bool {
        guard let web = q.webArea else { return false }
        var moved = 0
        for p in r.pairs {
            guard let a = Reader.element(matching: p.left, in: web),
                  let b = Reader.element(matching: p.right, in: web) else {
                Diag.write("PAIR not found \(p.left.prefix(20)) -> \(p.right.prefix(20))")
                continue
            }
            if Reader.drag(a, to: b) { moved += 1 }
            usleep(300_000)
        }
        Diag.write("PAIRS moved \(moved) of \(r.pairs.count)")
        return moved > 0
    }

    /// Вписать текст-ответ и проверить, что он встал.
    private func fillText(_ q: QuestionBlock, _ text: String) -> Bool {
        Browsers.activate(q.browserPid)
        usleep(250_000)
        guard let fresh = Reader.read(pid: q.browserPid), fresh.signature == q.signature,
              let field = fresh.inputField else { return false }
        if let web = fresh.webArea { _ = AX.scrollToVisible(field, in: web) }
        return AX.type(text, into: field)
    }

    /// «Выбрать в тесте»: для множественного выбора — отметить все подсказанные и снять лишние.
    func chooseSuggested() {
        if let r = resolution, !r.pairs.isEmpty, let q = freshQuestion() {
            DispatchQueue.global(qos: .userInitiated).async {
                _ = self.fillPairs(q, r)
                DispatchQueue.main.async { self.lastSignature = ""; self.poll() }
            }
            return
        }
        if let t = resolution?.text, let q = freshQuestion() {
            DispatchQueue.global(qos: .userInitiated).async {
                let ok = self.fillText(q, t)
                Engine.record(q, chosen: t)
                DispatchQueue.main.async { if !ok { self.status = "не удалось вписать — вставь вручную: \(t)" } }
            }
            return
        }
        guard let r = resolution, !r.indices.isEmpty, let q = freshQuestion() else { return }
        let wanted = Set(r.indices.filter { $0 < q.options.count })
        DispatchQueue.global(qos: .userInitiated).async {
            _ = self.fill(q, wanted: wanted)
            Engine.record(q, chosen: wanted.sorted().map { q.options[$0].text }.joined(separator: "\n"))
            DispatchQueue.main.async { self.lastSignature = ""; self.poll() }
        }
    }

    /// Авто-режим: отметить подсказку, нажать «Ответить»; страница сама перейдёт к следующему вопросу.
    /// Каждый вопрос — одна попытка, чтобы не зациклиться. Низкая уверенность — остановка для ручного решения.
    func autoAnswer(_ q: QuestionBlock, _ r: Resolution) {
        guard auto else { return }
        let tries = autoTries[q.signature] ?? 0
        guard tries < 2 else {
            status = "авто: две попытки не удались — сделай сам"
            return
        }
        autoTries[q.signature] = tries + 1
        if autoTries.count > 60 { autoTries.removeAll() }
        guard !r.indices.isEmpty || r.text != nil || !r.pairs.isEmpty else { return }
        if !r.pairs.isEmpty, r.pairs.allSatisfy({ $0.right.isEmpty }) {
            status = "авто: последовательность — расставь по подсказке"
            Diag.write("AUTO SKIP sequence \(Diag.short(q))")
            return
        }
        // Правило: отвечаем на любой тип и при любой уверенности; низкая уверенность — только подсветка.
        let unsure = r.confidence < Model.autoMinConfidence
        if unsure { Diag.write("AUTO LOW CONF \(Int(r.confidence * 100))% \(Diag.short(q))") }
        status = tries == 0 ? "авто: отвечаю…" : "авто: повторяю…"
        let wanted = Set(r.indices.filter { $0 < q.options.count })
        DispatchQueue.global(qos: .userInitiated).async {
            // окно браузера с вопросом могло уйти назад — возвращаем его, иначе страница не читается
            Browsers.activate(q.browserPid)
            usleep(600_000)
            guard self.auto else { return }
            guard let cur = Reader.read(pid: q.browserPid), cur.signature == q.signature else {
                Diag.write("AUTO SKIP page gone \(Diag.short(q))")
                DispatchQueue.main.async { self.lastSignature = "" }   // дать шанс повторить
                return
            }
            let filled: Bool
            if !r.pairs.isEmpty { filled = self.fillPairs(cur, r) }
            else if let t = r.text { filled = self.fillText(cur, t) }
            else { filled = self.fill(cur, wanted: wanted) }
            guard filled else {
                Diag.write("AUTO FAIL fill \(Diag.short(q))")
                DispatchQueue.main.async {
                    self.status = "авто: не удалось отметить — пробую ещё раз"
                    self.lastSignature = ""
                }
                return
            }
            guard let fresh = Reader.read(pid: q.browserPid),
                  fresh.signature == q.signature, let btn = fresh.answerButton else {
                Diag.write("AUTO FAIL no button \(Diag.short(q))")
                DispatchQueue.main.async { self.status = "авто: нет кнопки «Ответить» — нажми сам" }
                return
            }
            if let web = fresh.webArea { _ = AX.scrollToVisible(btn, in: web) }
            var pressed = AX.press(btn)
            usleep(1_000_000)
            var advanced = (Reader.read(pid: q.browserPid)?.signature ?? "") != q.signature
            if !advanced {
                // нажатие могло не пройти — пробуем настоящий клик
                _ = AX.click(btn)
                usleep(1_200_000)
                advanced = (Reader.read(pid: q.browserPid)?.signature ?? "") != q.signature
                pressed = pressed || advanced
            }
            if !advanced { Diag.write("PRESS no advance \(Diag.short(q))") }
            Engine.record(q, chosen: r.text ?? wanted.sorted().map { q.options[$0].text }.joined(separator: "\n"))
            Diag.write("AUTO ANSWERED \(Diag.short(q))")
            DispatchQueue.main.async {
                self.answeredText = q.text
                self.answeredAt = Date()
            }
            DispatchQueue.main.async {
                self.status = unsure ? "авто: ответил (мало уверен — проверь!)" : "авто: ответил, жду следующий вопрос"
                self.refreshStats()
                self.lastSignature = ""
            }
        }
    }

    func reject() {
        guard let q = question, let r = resolution, !r.indices.isEmpty || r.text != nil else { return }
        Engine.reject(q, answer: r.text ?? r.indices.filter { $0 < q.options.count }.map { q.options[$0].text }.joined(separator: "\n"))
        resolution = nil
        status = "пометил как неверный — спрошу ИИ заново"
        lastSignature = ""
        poll()
    }

    func askAI() {
        guard let q = question else { return }
        busy = true
        status = "спрашиваю ИИ…"
        DispatchQueue.global(qos: .userInitiated).async {
            let ai = Engine.resolveWithAI(q)
            DispatchQueue.main.async {
                self.busy = false
                if let ai = ai, self.question?.signature == q.signature {
                    self.resolution = ai
                    self.status = "ИИ · \(Int(ai.confidence * 100))%"
                    self.refreshStats()
                } else {
                    self.status = "ИИ не ответил"
                }
            }
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                Color.clear
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .allowsHitTesting(false)
            }
            .frame(height: 14)
            .help("Потяните за эту полоску, чтобы перенести панель")
            header
            Picker("", selection: $model.auto) {
                Text("Вручную").tag(false)
                Text("Авто").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Вручную — только подсказка. Авто — сам отвечает и переходит к следующему вопросу")
            Divider()
            ScrollView {
            VStack(alignment: .leading, spacing: 10) {
            if let q = model.question {
                Text(q.text)
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                options(q)
                if q.isText, let t = model.resolution?.text {
                    Text(t)
                        .font(.system(size: 13, weight: .semibold))
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(((model.resolution?.confidence ?? 1) < Model.autoMinConfidence ? Color.orange : Color.green).opacity(0.16)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                            (model.resolution?.confidence ?? 1) < Model.autoMinConfidence ? Color.orange.opacity(0.75) : Color.green.opacity(0.7)))
                }
                if let r = model.resolution, !r.pairs.isEmpty {
                    pairs(r)
                }
                if let r = model.resolution {
                    explanation(r, q: q)
                    if model.status.hasPrefix("авто") {
                        Text(model.status).font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                    }
                } else if !model.status.isEmpty {
                    Text(model.status)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                actions(q)
            } else if !model.trusted {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Нужен доступ")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Включи переключатель у Synergy Assist в «Настройки → Конфиденциальность и безопасность → Универсальный доступ» — панель подхватит вопрос сама, перезапуск не нужен.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Открыть настройки") {
                        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        AXIsProcessTrustedWithOptions(opts)
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Button("Проверить снова") { model.poll() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Не вижу вопроса")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Открой тест Synergy в Яндекс Браузере, Chrome или Safari — панель подхватит вопрос сама.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            }
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(14)
        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity, alignment: .topLeading)
        .background(VisualEffect())
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
    }

    private var header: some View {
        HStack(spacing: 6) {
            Circle().fill(!model.trusted ? Color.red : (model.busy ? Color.orange : Color.green)).frame(width: 7, height: 7)
            if let q = model.question {
                Text("\(q.browserName) · Вопрос \(q.number ?? 0) из \(q.total ?? 0)")
                    .font(.system(size: 11, weight: .medium))
            } else {
                Text("Synergy Assist").font(.system(size: 11, weight: .medium))
            }
            Spacer()
            if let t = model.question?.timer {
                Text(t).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    .padding(.trailing, 4)
            }
            Button {
                AppDelegate.shared?.toggle()
            } label: {
                Image(systemName: "minus.circle").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .help("Скрыть панель (⌥⌘S)")
            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "xmark.circle").font(.system(size: 12))
            }
            .buttonStyle(.plain)
            .help("Закрыть программу (⌥⌘Q)")
        }
    }

    private func options(_ q: QuestionBlock) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(q.options.enumerated()), id: \.offset) { idx, opt in
                let suggested = model.resolution?.indices.contains(idx) ?? false
                let unsure = suggested && (model.resolution?.confidence ?? 1) < Model.autoMinConfidence
                let hi = unsure ? Color.orange : Color.green
                Button {
                    model.choose(idx)
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(suggested ? hi : Color.secondary)
                        Text(opt.text)
                            .font(.system(size: 12))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if opt.isChecked {
                            Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(.blue)
                        }
                    }
                    .padding(7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(suggested ? hi.opacity(0.16) : Color.white.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(suggested ? hi.opacity(0.7) : Color.white.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func pairs(_ r: Resolution) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(r.pairs.enumerated()), id: \.offset) { i, p in
                HStack(alignment: .top, spacing: 6) {
                    if p.right.isEmpty {
                        Text("\(i + 1).").font(.system(size: 11, weight: .semibold, design: .monospaced))
                        Text(p.left).font(.system(size: 11))
                    } else {
                        Text(p.left).font(.system(size: 11, weight: .semibold))
                        Image(systemName: "arrow.right").font(.system(size: 9)).foregroundStyle(.secondary)
                        Text(p.right).font(.system(size: 11))
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.green.opacity(0.6)))
    }

    private func explanation(_ r: Resolution, q: QuestionBlock) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(r.source)
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.25)))
                Text("уверенность \(Int(r.confidence * 100))%")
                    .font(.system(size: 10))
                    .foregroundStyle(r.confidence < 0.6 ? Color.orange : Color.secondary)
                if r.confidence < 0.6 {
                    Text("проверь сам").font(.system(size: 10)).foregroundStyle(.orange)
                }
            }
            if !r.reason.isEmpty {
                Text(r.reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.18)))
    }

    private func actions(_ q: QuestionBlock) -> some View {
        HStack(spacing: 8) {
            if let r = model.resolution, !r.indices.isEmpty || r.text != nil {
                Button(r.text != nil ? "Вписать в тест" : (q.isMultiple ? "Отметить в тесте" : "Выбрать в тесте")) { model.chooseSuggested() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("Неверно") { model.reject() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                Button("Спросить ИИ") { model.askAI() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.busy)
            }
            Spacer()
            Button("Скрыть") { AppDelegate.shared?.toggle() }
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text(model.dbStats)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Выход") { NSApp.terminate(nil) }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .font(.system(size: 9))
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

final class PanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Перетаскивание окна за шапку.
    /// Зона: от верха окна до переключателя режимов (~88 пт), кроме кнопок справа.
    /// Ведём окно сами по событиям мыши: системный performDrag не срабатывает,
    /// когда нажатие попадает на фон NSVisualEffectView.
    private var draggingWindow = false

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !draggingWindow {
            let p = event.locationInWindow
            let fromTop = frame.height - p.y
            if fromTop < 88 && p.x < frame.width - 70 && !event.modifierFlags.contains(.command) {
                manualDrag(from: NSEvent.mouseLocation)
                return
            }
        }
        super.sendEvent(event)
    }

    private func manualDrag(from start: NSPoint) {
        draggingWindow = true
        defer { draggingWindow = false }
        let f0 = frame
        while let ev = nextEvent(matching: [.leftMouseDragged, .leftMouseUp],
                                 until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            let cur = NSEvent.mouseLocation
            setFrameOrigin(NSPoint(x: f0.origin.x + (cur.x - start.x),
                                   y: f0.origin.y + (cur.y - start.y)))
            if ev.type == .leftMouseUp { break }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var shared: AppDelegate?
    let model = Model()
    var panel: PanelWindow?
    var statusItem: NSStatusItem?

    /// Повторное открытие приложения (двойной клик по значку, пока оно уже запущено)
    /// должно снова показывать панель, а не молчать.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let p = panel else { return false }
        if p.isMiniaturized { p.deminiaturize(nil) }
        p.orderFrontRegardless()
        p.makeKeyAndOrderFront(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // если окно было скрыто клавишей — при возврате к приложению показываем его
        if let p = panel, !p.isVisible { p.orderFrontRegardless() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        NSApp.setActivationPolicy(.accessory)
        buildPanel()
        buildStatusItem()
        model.start()
        installHotkey()
        if !AX.isTrusted() {
            model.status = "Нужно разрешение «Универсальный доступ» в Настройках"
            AXUIElementCreateSystemWide()
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            AXIsProcessTrustedWithOptions(opts)
        }
    }

    private func buildPanel() {
        let p = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 460),
                            styleMask: [.titled, .resizable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.hidesOnDeactivate = false
        p.isMovableByWindowBackground = true
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.standardWindowButton(.closeButton)?.isHidden = true
        p.standardWindowButton(.miniaturizeButton)?.isHidden = true
        p.standardWindowButton(.zoomButton)?.isHidden = true
        p.minSize = NSSize(width: 320, height: 240)
        p.maxSize = NSSize(width: 1000, height: 1100)
        p.setFrameAutosaveName("SynergyPanel")
        p.contentView = NSHostingView(rootView: PanelView(model: model))
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.maxX - 400, y: f.maxY - 480))
        }
        p.orderFrontRegardless()
        panel = p
    }

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "S"
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Показать / скрыть панель", action: #selector(toggleItem), keyEquivalent: "s"))
        menu.addItem(NSMenuItem(title: "Тренажёр и база…", action: #selector(showTrainer), keyEquivalent: "t"))
        menu.addItem(NSMenuItem(title: "Статистика базы", action: #selector(showStats), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Выход", action: #selector(quit), keyEquivalent: "q"))
        item.menu = menu
        statusItem = item
    }

    private func installHotkey() {
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            if e.modifierFlags.contains([.option, .command]) {
                if e.keyCode == 1 { // S
                    DispatchQueue.main.async { self?.toggle() }
                } else if e.keyCode == 12 { // Q
                    DispatchQueue.main.async { NSApp.terminate(nil) }
                }
            }
        }
    }

    @objc func toggleItem() { toggle() }

    func toggle() {
        guard let p = panel else { return }
        if p.isVisible { p.orderOut(nil) } else { p.orderFrontRegardless() }
    }

    @objc func showTrainer() { TrainerController.shared.show() }

    @objc func showStats() {
        let s = Store.shared.stats()
        let alert = NSAlert()
        alert.messageText = "База Synergy Assist"
        alert.informativeText = """
        Вопросов: \(s.questions)
        С ответами: \(s.answers)
        Ответов в тестах: \(s.solved)

        Тренажёр и экспорт CSV — в меню «Тренажёр и база…»
        Файл базы: \(Store.shared.path)
        """
        alert.runModal()
    }

    @objc func quit() { NSApp.terminate(nil) }
}
