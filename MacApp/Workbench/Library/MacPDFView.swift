import PDFKit
import SwiftUI

struct MacPDFView: NSViewRepresentable {
    let url: URL
    @Binding var page: Int
    var night = false

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        context.coordinator.observer = NotificationCenter.default.addObserver(
            forName: .PDFViewPageChanged, object: view, queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            MainActor.assumeIsolated { coordinator?.pageChanged() }
        }
        context.coordinator.view = view
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.updating = true
        defer { coordinator.updating = false }
        let replacedDocument = coordinator.url != url
        if replacedDocument {
            coordinator.url = url
            view.document = PDFDocument(url: url)
            view.layoutDocumentView()
        }
        if let document = view.document, let target = document.page(at: page),
           replacedDocument || view.currentPage != target {
            view.go(to: target)
        }
        view.wantsLayer = true
        view.layer?.filters = night ? [CIFilter(name: "CIColorInvert")].compactMap { $0 } : []
    }

    static func dismantleNSView(_ view: PDFView, coordinator: Coordinator) {
        if let observer = coordinator.observer { NotificationCenter.default.removeObserver(observer) }
    }

    final class Coordinator {
        var parent: MacPDFView
        var url: URL?
        var observer: NSObjectProtocol?
        weak var view: PDFView?
        var updating = false

        init(parent: MacPDFView) { self.parent = parent }

        func pageChanged() {
            guard !updating, let view, let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            if index != NSNotFound, parent.page != index { parent.page = index }
        }
    }
}
