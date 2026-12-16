import ScanKit
import ScanSewAppCore
import SwiftUI

struct ProofreadSplitView: View {
    let source: URL?
    let pdf: URL
    @Binding var sourceIndex: Int
    let pdfPage: Binding<Int>
    let pageCount: Int
    let night: Bool
    let drafts: [AIRestoredPage?]
    let canEdit: Bool
    let save: ([AIRestoredPage?]) async throws -> Void

    @State private var holding = false
    @State private var editor: ProofreadModel?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button("上一页", systemImage: "chevron.up") { turn(-1) }
                    .keyboardShortcut(.upArrow, modifiers: .command).disabled(sourceIndex == 0)
                Button("下一页", systemImage: "chevron.down") { turn(1) }
                    .keyboardShortcut(.downArrow, modifiers: .command).disabled(sourceIndex + 1 >= pageCount)
                Text("\(sourceIndex + 1) / \(pageCount)").monospacedDigit()
                Spacer()
                Text("按住空格看原图").foregroundStyle(.secondary)
                Button("修订本页", systemImage: "pencil", action: edit).disabled(!editable)
            }.padding(8)
            HSplitView {
                pane("原扫描页") { SourcePageView(url: source, turnPage: turn) }
                    .frame(minWidth: 210)
                pane("还原 PDF") {
                    MacPDFView(url: pdf, page: pdfPage, night: night)
                        .id(pdf)
                        .overlay { if holding { SourcePageView(url: source).allowsHitTesting(false) } }
                }.frame(minWidth: 210)
            }
        }
        .background(ProofreadKeys(holding: $holding, edit: edit))
        .sheet(isPresented: Binding(get: { editor != nil }, set: { if !$0 { editor = nil } })) {
            if let editor { PageCorrectionEditor(model: editor, save: save) { self.editor = nil } }
        }
    }

    private var editable: Bool {
        guard canEdit, drafts.indices.contains(sourceIndex), let page = drafts[sourceIndex], !page.isArtwork else { return false }
        return page.html?.segments.isEmpty == false || page.replica?.lines.isEmpty == false
    }

    private func edit() {
        guard editable, editor == nil else { return }
        editor = ProofreadModel(pages: drafts, index: sourceIndex)
    }

    private func turn(_ direction: Int) {
        sourceIndex = ProofreadPagination.turn(sourceIndex, by: direction, count: pageCount)
    }

    private func pane<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity).padding(5).background(.thinMaterial)
            content()
        }
    }
}

private struct PageCorrectionEditor: View {
    let model: ProofreadModel
    let save: ([AIRestoredPage?]) async throws -> Void
    let close: () -> Void
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading) {
            Text("修订第 \(model.index + 1) 页").font(.title2.bold())
            ScrollView {
                VStack(spacing: 8) {
                    if let page = model.pages[model.index], let html = page.html {
                        ForEach(html.segments) { segment in
                            TextField("段落 \(segment.id)", text: Binding(
                                get: {
                                    model.pages[model.index]?.html?.segments.first { $0.id == segment.id }?.text ?? ""
                                },
                                set: { model.replaceSegment(segment.id, with: $0, on: model.index) }
                            ), axis: .vertical).textFieldStyle(.roundedBorder)
                        }
                    } else if let lines = model.pages[model.index]?.replica?.lines {
                        ForEach(lines.indices, id: \.self) { row in
                            TextField("第 \(row + 1) 行", text: Binding(
                                get: { model.pages[model.index]?.replica?.lines[row].text ?? "" },
                                set: { model.replaceLine(row, with: $0, on: model.index) }
                            )).textFieldStyle(.roundedBorder)
                        }
                    }
                }.padding(2)
            }.disabled(saving)
            if model.firstInvalidPage != nil {
                Text("有文字超出原行可排版长度。").foregroundStyle(.orange)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if saving { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消", role: .cancel, action: close).disabled(saving)
                Button("保存") {
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await save(model.pages); close() }
                        catch { self.error = error.localizedDescription }
                    }
                }.keyboardShortcut(.defaultAction).disabled(saving || !model.changed || model.firstInvalidPage != nil)
            }
        }.padding(20).frame(width: 480, height: 420).interactiveDismissDisabled(saving)
    }
}

private struct ProofreadKeys: NSViewRepresentable {
    @Binding var holding: Bool
    let edit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak view, weak coordinator] event in
            guard let window = view?.window, event.window === window, window.attachedSheet == nil,
                  !(window.firstResponder is NSTextView), let coordinator else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
            guard modifiers.isEmpty else { return event }
            if event.keyCode == 49 {
                coordinator.parent?.holding = event.type == .keyDown
                return nil
            }
            if event.type == .keyDown, !event.isARepeat, event.charactersIgnoringModifiers == "e" {
                coordinator.parent?.edit()
                return nil
            }
            return event
        }
        coordinator.blur = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification,
                                                                  object: nil, queue: .main) { [weak coordinator] _ in
            MainActor.assumeIsolated { coordinator?.parent?.holding = false }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.parent = self }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        if let blur = coordinator.blur { NotificationCenter.default.removeObserver(blur) }
    }

    final class Coordinator {
        var parent: ProofreadKeys?
        var monitor: Any?
        var blur: NSObjectProtocol?
    }
}
