import ScanSewAppCore
import ScanKit
import SwiftUI

struct AIRequestView: View {
    struct ModelChoice: Identifiable, Hashable {
        let providerID: UUID
        let modelID: String
        var id: Self { self }
    }

    let providers: [VisionProvider]
    let pageCount: Int
    let submit: (AIRestoration.Request) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var model: ModelChoice?
    @State private var pages: Set<Int>
    let rerun: Bool

    init(providers: [VisionProvider], pageCount: Int, initialPages: Set<Int>, current: ModelChoice?, rerun: Bool,
         submit: @escaping (AIRestoration.Request) -> Void) {
        self.providers = providers
        self.pageCount = pageCount
        self.submit = submit
        self.rerun = rerun
        _pages = State(initialValue: initialPages)
        _model = State(initialValue: current ?? providers.lazy.compactMap { provider in
            provider.models.first(where: { $0.visible && $0.supportsVision })
                .map { ModelChoice(providerID: provider.id, modelID: $0.id) }
        }.first)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("识图模型") {
                    Picker("供应商与模型", selection: $model) {
                        ForEach(providers) { provider in
                            ForEach(provider.models.filter { $0.visible && $0.supportsVision }) { model in
                                Text("\(provider.name) · \(model.id)")
                                    .tag(Optional(ModelChoice(providerID: provider.id, modelID: model.id)))
                            }
                        }
                    }
                }
                Section {
                    Button(pages.count == pageCount ? "取消全选" : "选择全部") {
                        pages = pages.count == pageCount ? [] : Set(0..<pageCount)
                    }
                    ForEach(0..<pageCount, id: \.self) { index in
                        Toggle("第 \(index + 1) 页", isOn: Binding(get: { pages.contains(index) }, set: { on in
                            if on { pages.insert(index) } else { pages.remove(index) }
                        }))
                    }
                } header: {
                    Text("选择扫描页")
                } footer: {
                    if let model, let provider = providers.first(where: { $0.id == model.providerID }) {
                        Text("已选 \(pages.count) 页。\(rerun ? "所选" : "尚无缓存的")扫描页与 OCR 文字将发送给 \(provider.name)，由模型整页重建版式，供应商可能收费。满版封面和无文字页在本机保留原图，不发送。")
                    }
                }
            }
            .navigationTitle(rerun ? "选页重跑" : "AI 还原")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开始生成") {
                        guard let model, let provider = providers.first(where: { $0.id == model.providerID }),
                              let selected = provider.models.first(where: { $0.id == model.modelID }) else { return }
                        submit(.init(provider: provider, model: selected, indices: pages))
                        dismiss()
                    }
                    .disabled(model == nil || pages.isEmpty)
                }
            }
        }
    }
}
