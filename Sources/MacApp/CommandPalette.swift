import SwiftUI
import PDFToolboxCore

/// ⌘K: a floating search box for any command, tool, setting or recent file (T-A15.3).
final class CommandPaletteModel: ObservableObject {
    @Published var query = ""
    @Published var selection = 0
    var items: () -> [CommandItem] = { [] }
    var run: (CommandItem) -> Void = { _ in }
    var results: [CommandItem] { CommandSearch.search(items(), query: query, limit: 12) }
}

struct CommandPaletteView: View {
    @ObservedObject var model: CommandPaletteModel
    var close: () -> Void
    var body: some View {
        VStack(spacing: 0) {
            TextField(L("Type a command, tool, setting or file name"), text: $model.query)
                .textFieldStyle(.plain).font(.title3).padding(12)
                .onSubmit { choose(model.selection) }
                .onChange(of: model.query) { model.selection = 0 }
            Divider()
            let r = model.results
            if r.isEmpty {
                Text(model.query.isEmpty ? L("Start typing…") : L("Nothing matches.")).foregroundColor(.secondary).padding(16)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(r.enumerated()), id: \.1.id) { i, item in
                            HStack {
                                Text(item.title)
                                Spacer()
                                Text(item.kind.rawValue.capitalized).font(.caption).foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .background(i == model.selection ? Color.accentColor.opacity(0.2) : .clear)
                            .contentShape(Rectangle())
                            .onTapGesture { choose(i) }
                        }
                    }
                }.frame(maxHeight: 320)
            }
        }
        .frame(width: 520)
        .background(KeyCatcher(up: { model.selection = max(0, model.selection - 1) },
                               down: { model.selection = min(max(0, model.results.count - 1), model.selection + 1) },
                               escape: close))
    }
    func choose(_ i: Int) {
        let r = model.results
        guard i < r.count else { return }
        close()
        model.run(r[i])
    }
}

/// Arrow keys and Esc for the palette.
struct KeyCatcher: NSViewRepresentable {
    var up: () -> Void, down: () -> Void, escape: () -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard v.window?.isKeyWindow == true else { return e }
            switch e.keyCode { case 126: up(); return nil; case 125: down(); return nil; case 53: escape(); return nil; default: return e }
        }
        return v
    }
    func updateNSView(_ v: NSView, context: Context) {}
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var monitor: Any?; deinit { if let m = monitor { NSEvent.removeMonitor(m) } } }
}

final class PalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
