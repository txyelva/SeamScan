import ScanKit
import SwiftUI

struct AIProviderSettings: View {
    @Environment(AppEnvironment.self) private var environment
    @State private var usage: (pages: Int, bytes: Int)?
    @State private var confirmClear = false
    @State private var error: String?

    var body: some View {
        let store = environment.aiProviders
        Form {
            ForEach(VisionProviderGroup.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(store.providers.filter { $0.group == group }) { provider in
                        NavigationLink {
                            AIProviderEditor(provider: provider, isNew: false).explicitBack()
                        } label: {
                            LabeledContent(provider.name, value: store.keyLabels[provider.id] ?? "未配置")
                        }
                    }
                    NavigationLink {
                        List(VisionProvider.presets.filter { $0.group == group }) { preset in
                            NavigationLink(preset.name) {
                                AIProviderEditor(provider: preset, isNew: true).explicitBack()
                            }
                        }
                        .navigationTitle(group.rawValue)
                        .explicitBack()
                    } label: {
                        Label("添加供应商", systemImage: "plus")
                    }
                    .accessibilityIdentifier("ai.provider.add." + String(VisionProviderGroup.allCases.firstIndex(of: group) ?? 0))
                }
            }
            Section {
                if let usage {
                    LabeledContent("已缓存页面", value: "\(usage.pages) 页")
                    LabeledContent("占用空间", value: ByteCountFormatter.string(fromByteCount: Int64(usage.bytes), countStyle: .file))
                }
                Button("清理 AI 还原缓存", role: .destructive) { confirmClear = true }
            } header: {
                Text("本机还原稿")
            } footer: {
                Text("清理将删除 AI 还原稿及校对修改，扫描页仍保存在文库。")
            }
        }
        .navigationTitle("AI 模型与供应商")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: store.cacheRevision) {
            store.refreshCredentials()
            do { usage = try await store.cache.usage() }
            catch { self.error = "无法读取 AI 还原缓存。" }
        }
        .confirmationDialog("清理 AI 还原缓存和校对稿？", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) {
                Task {
                    do { try await store.clearCache() }
                    catch { self.error = "无法清理 AI 还原缓存。" }
                }
            }
        }
        .alert("AI 模型与供应商", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }
}

struct AIProviderEditor: View {
    @Environment(AppEnvironment.self) private var environment
    @Environment(\.dismiss) private var dismiss
    @State private var provider: VisionProvider
    @State private var credential = ""
    @State private var removeKey = false
    @State private var newModel = ""
    @State private var testModel = ""
    @State private var result: String?
    @State private var task: Task<Void, Never>?
    @State private var confirmDelete = false
    let isNew: Bool

    init(provider: VisionProvider, isNew: Bool) {
        var provider = provider
        if isNew { provider.id = UUID() }
        _provider = State(initialValue: provider)
        _testModel = State(initialValue: provider.models.first(where: \.supportsVision)?.id ?? provider.models.first?.id ?? "")
        self.isNew = isNew
    }

    var body: some View {
        let store = environment.aiProviders
        Form {
            Section(provider.group.rawValue) {
                TextField("供应商名称", text: $provider.name)
                Picker("视觉协议", selection: Binding(get: { provider.api }, set: { provider.selectAPI($0) })) {
                    Text("OpenAI 兼容").tag(VisionAPI.openAI)
                    Text("Anthropic 兼容").tag(VisionAPI.anthropic)
                }
                TextField("HTTPS Base URL", text: $provider.baseURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("ai.provider.url")
                if provider.api == .anthropic {
                    Toggle("使用 Bearer 鉴权", isOn: $provider.bearerForAnthropic)
                }
            }
            Section {
                LabeledContent("API Key", value: removeKey ? "待移除" : store.keyLabels[provider.id] ?? "未配置")
                SecureField("输入新 API Key", text: $credential)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("ai.provider.key")
                if store.keyLabels[provider.id] != nil {
                    Toggle("保存时移除已配置密钥", isOn: $removeKey)
                        .disabled(!credential.isEmpty)
                }
            } footer: {
                Text("密钥保存在此设备的钥匙串。")
            }
            Section {
                ForEach(provider.models) { model in
                    modelRow(model)
                        .swipeActions(edge: .trailing) {
                            Button("删除", role: .destructive) { removeModel(model.id) }
                            Button(model.visible ? "隐藏" : "显示") { update(model.id) { $0.visible.toggle() } }
                                .tint(.gray)
                        }
                        .swipeActions(edge: .leading) {
                            if !model.supportsVision {
                                Button("恢复识图") { update(model.id) { $0.supportsVision = true } }.tint(.blue)
                            }
                        }
                        .contextMenu {
                            Button(model.visible ? "在选择器中隐藏" : "在选择器中显示",
                                   systemImage: model.visible ? "eye.slash" : "eye") { update(model.id) { $0.visible.toggle() } }
                            if !model.supportsVision {
                                Button("恢复识图", systemImage: "eye") { update(model.id) { $0.supportsVision = true } }
                            }
                            Button("删除模型", systemImage: "trash", role: .destructive) { removeModel(model.id) }
                        }
                }
                ForEach(provider.suggestedVisionModelIDs.filter { id in
                    !provider.models.contains { $0.id == id }
                }, id: \.self) { id in
                    Button("添加推荐模型 \(id)", systemImage: "plus") { addModel(id) }
                }
                HStack {
                    TextField("自定义模型 ID", text: $newModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("ai.model.id")
                        .onSubmit { addModel(newModel); newModel = "" }
                    Button("添加") { addModel(newModel); newModel = "" }
                        .buttonStyle(.borderless).disabled(newModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if provider.api == .openAI {
                    Button("拉取模型列表", systemImage: "arrow.down.circle") { run(models: true) }
                        .disabled(!canConnect)
                        .accessibilityIdentifier("ai.provider.fetchModels")
                }
            } header: {
                Text("模型 · \(provider.models.count(where: { $0.visible && $0.supportsVision })) 个可选")
            } footer: {
                Text("保存密钥后，这里的模型可以直接在「AI 还原」中选择，无需逐个开启或测试。左滑可隐藏或删除。若生成时某模型回报不支持图片，会自动标记并提示换用其他模型。")
            }
            Section {
                if !provider.models.isEmpty {
                    Picker("测试模型", selection: $testModel) {
                        Text("请选择").tag("")
                        ForEach(provider.models) { Text($0.id).tag($0.id) }
                    }
                    Button("带图测试连接") { run(models: false) }
                        .disabled(!canConnect || testModel.isEmpty)
                }
                if let result { Text(result).font(.footnote).accessibilityIdentifier("ai.provider.result") }
            } header: {
                Text("诊断（可选）")
            } footer: {
                Text("测试向当前地址发送一张 32 × 32 合成图，可能占用一次调用额度。")
            }
            if !isNew {
                Button("删除供应商", role: .destructive) { confirmDelete = true }
            }
        }
        .disabled(task != nil)
        .overlay { if task != nil { ProgressView("正在连接…").padding().background(.regularMaterial, in: .rect(cornerRadius: 14)) } }
        .navigationTitle(isNew ? "添加供应商" : "编辑供应商")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存", action: save)
                    .disabled(task != nil || provider.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onDisappear { task?.cancel() }
        .confirmationDialog("删除这个供应商？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("删除供应商", role: .destructive) {
                do { try store.remove(provider); dismiss() }
                catch { result = error.localizedDescription }
            }
        }
        .alert("保存失败", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    @State private var saveError: String?

    private var canConnect: Bool {
        task == nil && (!credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        (!removeKey && environment.aiProviders.keyLabels[provider.id] != nil))
    }

    private func modelRow(_ model: VisionModel) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(model.id)
                    .foregroundStyle(model.visible ? SilkTheme.ink : SilkTheme.secondary)
                if !model.supportsVision {
                    Text("生成时回报不支持图片 · 左滑可恢复")
                        .font(.caption)
                        .foregroundStyle(.orange)
                } else if !model.visible {
                    Text("已在选择器中隐藏")
                        .font(.caption)
                        .foregroundStyle(SilkTheme.secondary)
                }
            }
            Spacer()
            if model.visible && model.supportsVision {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(SilkTheme.accent)
                    .accessibilityLabel("可选")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("ai.model.row.\(model.id)")
    }

    private func addModel(_ model: String) {
        let id = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !provider.models.contains(where: { $0.id == id }) else { return }
        provider.models.append(.init(id: id))
        if testModel.isEmpty { testModel = id }
        persistModels()
    }

    private func removeModel(_ id: String) {
        provider.models.removeAll { $0.id == id }
        if testModel == id { testModel = provider.models.first?.id ?? "" }
        persistModels()
    }

    private func update(_ id: String, _ change: (inout VisionModel) -> Void) {
        guard let index = provider.models.firstIndex(where: { $0.id == id }) else { return }
        change(&provider.models[index])
        persistModels()
    }

    /// Model edits take effect without pressing 保存 once the provider can be stored.
    private func persistModels() {
        let store = environment.aiProviders
        let key = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !removeKey, task == nil, key.rangeOfCharacter(from: .controlCharacters) == nil,
              !provider.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (try? provider.endpoint()) != nil,
              !key.isEmpty || store.keyLabels[provider.id] != nil else { return }
        do {
            try store.save(provider, key: key.isEmpty ? nil : key, removeKey: false)
            credential = ""
        } catch {
            result = error.localizedDescription
        }
    }

    private func save() {
        let key = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.rangeOfCharacter(from: .controlCharacters) == nil else {
            saveError = "请检查 API Key 中的换行或控制字符。"
            return
        }
        do {
            try environment.aiProviders.save(provider, key: key.isEmpty ? nil : key, removeKey: removeKey)
            credential = ""
            dismiss()
        } catch { saveError = error.localizedDescription }
    }

    private func run(models: Bool) {
        let store = environment.aiProviders
        let suppliedKey = credential.trimmingCharacters(in: .whitespacesAndNewlines)
        let provider = provider
        let model = testModel
        result = nil
        task = Task {
            defer { task = nil }
            do {
                let key = try suppliedKey.isEmpty ? store.key(for: provider.id) : suppliedKey
                if models {
                    let ids = try await store.client.models(provider: provider, key: key)
                    try Task.checkCancellation()
                    let existing = Set(self.provider.models.map(\.id))
                    let added = ids.filter { !existing.contains($0) }
                    self.provider.models += added.map { .init(id: $0) }
                    if testModel.isEmpty { testModel = self.provider.models.first?.id ?? "" }
                    task = nil
                    persistModels()
                    result = "已添加 \(added.count) 个模型，可直接在 AI 还原中选择。"
                } else {
                    let duration = try await store.client.test(provider: provider, model: model, key: key)
                    try Task.checkCancellation()
                    if let index = self.provider.models.firstIndex(where: { $0.id == model }) {
                        self.provider.models[index].supportsVision = true
                        self.provider.models[index].visible = true
                        try store.save(self.provider, key: suppliedKey.isEmpty ? nil : suppliedKey, removeKey: false)
                        removeKey = false
                        credential = ""
                    }
                    let components = duration.components
                    let ms = components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000
                    result = "图片识别通过 · \(ms) 毫秒"
                }
            } catch is CancellationError {
                return
            } catch {
                result = error.localizedDescription
            }
        }
    }
}
