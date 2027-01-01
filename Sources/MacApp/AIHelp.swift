import SwiftUI
import AppKit
import PDFToolboxCore

/// Help › Ask Help with AI (M14, W1): questions about using the app, answered on the Mac from the app's own Help
/// text only, with the Help topic used and an Open button for the command it describes.
final class AIHelpModel: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id = UUID()
        var question: String
        var answer = ""
        var topics: [String] = []
        var tool: String?
        var error: String?
    }
    @Published var input = ""
    @Published var entries: [Entry] = []
    @Published var busy = false
    private var task: Task<Void, Never>?

    var availability: AIAvailability { AppModel.shared.aiAvailability }

    static var topics: [AITasks.HelpTopic] {
        HelpView.sections.map { AITasks.HelpTopic(title: $0.title, text: $0.lines.joined(separator: "\n"), tool: HelpView.tools[$0.title]) }
    }

    func ask() {
        let q = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !busy else { return }
        guard availability.isAvailable, let engine = AppModel.shared.aiEngine else { entries.append(Entry(question: q, error: availability.message)); return }
        input = ""
        entries.append(Entry(question: q))
        let i = entries.count - 1
        busy = true
        let topics = Self.topics
        task = Task { @MainActor [weak self] in
            do {
                let a = try await AITasks.answerHelp(q, topics: topics, engine: engine, appName: AppInfo.name) { p in
                    Task { @MainActor in if let s = self, s.busy, s.entries.indices.contains(i) { s.entries[i].answer = p } }
                }
                guard let self else { return }
                self.entries[i].answer = a.text
                self.entries[i].topics = a.topics.compactMap { topics.indices.contains($0) ? topics[$0].title : nil }
                self.entries[i].tool = a.tool
            } catch {
                self?.entries[i].error = ((error as? AIError) ?? .failed(error.localizedDescription)).description
            }
            self?.busy = false
        }
    }

    /// Runs the menu command with this title (found in the menu bar, so it acts as if chosen there).
    @discardableResult static func open(_ title: String) -> Bool {
        func find(_ m: NSMenu) -> NSMenuItem? {
            for i in m.items {
                if i.title == title, i.action != nil { return i }
                if let s = i.submenu, let f = find(s) { return f }
            }
            return nil
        }
        guard let menu = NSApp.mainMenu, let item = find(menu), let action = item.action else { return false }
        opened.append(title)
        if AppModel.shared.isSelfTest { return true }
        return NSApp.sendAction(action, to: item.target, from: item)
    }
    static var opened: [String] = []

    func waitUntilIdle(timeout: TimeInterval = 10) {
        let end = Date().addingTimeInterval(timeout)
        while busy && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }
}

struct AIHelpView: View {
    @ObservedObject var model: AIHelpModel
    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if model.entries.isEmpty {
                        Text(L("Ask how to do something in {app}, for example “how do I combine PDFs?” or “how do I fill a form?”. Answers come from the app’s Help, using Apple’s model on this Mac."))
                            .foregroundColor(.secondary)
                    }
                    ForEach(model.entries) { e in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(e.question).fontWeight(.semibold)
                            if let err = e.error { Text(err).foregroundColor(.secondary) }
                            else { Text(e.answer.isEmpty ? "…" : e.answer).textSelection(.enabled) }
                            HStack {
                                if !e.topics.isEmpty { Text(L("From Help:") + " " + e.topics.prefix(2).joined(separator: ", ")).font(.caption).foregroundColor(.secondary) }
                                Spacer()
                                if let t = e.tool { Button(String(format: L("Open %@"), t.replacingOccurrences(of: "…", with: ""))) { AIHelpModel.open(t) } }
                            }
                        }
                    }
                }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                TextField(L("Ask a question about using the app"), text: $model.input).onSubmit { model.ask() }
                if model.busy { ProgressView().controlSize(.small) }
                Button(L("Ask")) { model.ask() }.disabled(model.busy || model.input.trimmingCharacters(in: .whitespaces).isEmpty)
            }.padding(10)
        }
        .frame(minWidth: 420, minHeight: 360)
    }
}

extension AppDelegate {
    static let aiHelpModel = AIHelpModel()
    @objc func showAIHelp(_ s: Any?) {
        guard AppModel.shared.aiAvailability.isAvailable else { return }
        ToolWindow.show(id: "ai-help", title: L("Ask Help with AI"), size: NSSize(width: 480, height: 520)) { AIHelpView(model: AppDelegate.aiHelpModel) }
    }
}
