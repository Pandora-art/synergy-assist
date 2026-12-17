import SwiftUI
import AppKit

final class TrainerModel: ObservableObject {
    @Published var items: [QuizItem] = []
    @Published var index = 0
    @Published var picked: Int?
    @Published var correct = 0
    @Published var wrong = 0
    @Published var finished = false
    @Published var recent: [(text: String, answer: String, source: String)] = []

    func start(limit: Int = 20) {
        items = Store.shared.randomQuestions(limit: limit)
        index = 0
        picked = nil
        correct = 0
        wrong = 0
        finished = items.isEmpty
        recent = Store.shared.recent(8)
    }

    var current: QuizItem? { index < items.count ? items[index] : nil }

    func pick(_ i: Int) {
        guard picked == nil, let q = current else { return }
        picked = i
        if Store.normalize(q.options[i]) == Store.normalize(q.answer) { correct += 1 } else { wrong += 1 }
    }

    func next() {
        if index + 1 >= items.count { finished = true } else { index += 1; picked = nil }
    }

    var correctIndex: Int? {
        guard let q = current else { return nil }
        return q.options.firstIndex { Store.normalize($0) == Store.normalize(q.answer) }
    }
}

struct TrainerView: View {
    @ObservedObject var model: TrainerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Тренажёр").font(.system(size: 15, weight: .semibold))
                Spacer()
                if !model.items.isEmpty && !model.finished {
                    Text("\(model.index + 1) из \(model.items.count)")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    Text("✓ \(model.correct)   ✕ \(model.wrong)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(model.wrong > 0 ? .orange : .secondary)
                }
            }
            Divider()

            if model.finished {
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.items.isEmpty ? "В базе пока нет вопросов с ответами." : "Готово")
                        .font(.system(size: 14, weight: .semibold))
                    if !model.items.isEmpty {
                        Text("Верно \(model.correct) из \(model.items.count)")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Ещё 20") { model.start() }.buttonStyle(.borderedProminent).controlSize(.small)
                        Button("Экспорт CSV") { exportCSV() }.buttonStyle(.bordered).controlSize(.small)
                    }
                }
            } else if let q = model.current {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(q.text).font(.system(size: 13, weight: .semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(Array(q.options.enumerated()), id: \.offset) { i, opt in
                            Button {
                                model.pick(i)
                            } label: {
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(i + 1).").font(.system(size: 11, design: .monospaced))
                                    Text(opt).font(.system(size: 12)).multilineTextAlignment(.leading)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .padding(7)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 8).fill(color(for: i)))
                            }
                            .buttonStyle(.plain)
                            .disabled(model.picked != nil)
                        }
                    }
                }
                HStack {
                    if model.picked != nil {
                        Button("Дальше") { model.next() }.buttonStyle(.borderedProminent).controlSize(.small)
                    }
                    Spacer()
                    Button("Экспорт CSV") { exportCSV() }.buttonStyle(.borderless).controlSize(.small)
                }
            }

            Divider()
            VStack(alignment: .leading, spacing: 3) {
                Text("Последние вопросы в базе:").font(.system(size: 10)).foregroundStyle(.secondary)
                ForEach(Array(model.recent.enumerated()), id: \.offset) { _, r in
                    Text("• \(r.text.prefix(70)) → \(r.answer.prefix(40))")
                        .font(.system(size: 9)).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .padding(14)
        .frame(minWidth: 420, minHeight: 420, alignment: .topLeading)
        .onAppear { model.start() }
    }

    private func color(for i: Int) -> Color {
        guard let picked = model.picked else { return Color.white.opacity(0.05) }
        if i == model.correctIndex { return Color.green.opacity(0.22) }
        if i == picked { return Color.red.opacity(0.22) }
        return Color.white.opacity(0.04)
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "synergy-база.csv"
        if panel.runModal() == .OK, let url = panel.url {
            try? Store.shared.exportCSV().write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

final class TrainerController {
    static let shared = TrainerController()
    private var window: NSWindow?

    func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.title = "Synergy Assist — тренажёр"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: TrainerView(model: TrainerModel()))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
