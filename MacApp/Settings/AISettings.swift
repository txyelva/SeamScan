import ScanKit
import ScanSewAppCore
import SwiftUI

struct AISettings: View {
    @Environment(MacEnvironment.self) private var environment
    @State private var editing: VisionProvider?
    @State private var removing: VisionProvider?
    @State private var message: String?

    var body: some View {
        let store = environment.aiProviders
        Form {
            ForEach(VisionProviderGroup.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(store.providers.filter { $0.group == group }) { provider in
                        LabeledContent {
                            Button("编辑") { editing = provider }
                            Button("删除", systemImage: "trash") { removing = provider }
                                .labelStyle(.iconOnly)
                        } label: {
                            Text(provider.name)
                            Text(store.keyLabels[provider.id] ?? "密钥未配置 · \(provider.models.count) 个模型")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Menu("添加供应商") {
                        ForEach(VisionProvider.presets.filter { $0.group == group }) { preset in
                            Button(preset.name) {
                                var provider = preset
                                provider.id = UUID()
                                editing = provider
                            }
                        }
                        Button("手动配置…") { editing = VisionProvider(name: "", group: group, baseURL: "") }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { ProviderEditor(provider: $0, store: store) }
        .confirmationDialog("删除供应商及其密钥？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { provider in
            Button("删除", role: .destructive) {
                do { try store.remove(provider) }
                catch { message = MacAISettingsModel.message(error) }
                removing = nil
            }
        }
        .alert("供应商设置", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: { Text(message ?? "") }
    }
}

private struct ProviderEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var provider: VisionProvider
    let store: AIProviderStore
    @State private var key = ""
    @State private var removeKey = false
    @State private var modelIDs = ""
    @State private var testModel = ""
    @State private var message: String?
    @State private var operation: Task<Void, Never>?

    private var ids: [String] {
        modelIDs.components(separatedBy: CharacterSet.newlines.union(CharacterSet(charactersIn: ",，")))
    }
    private var models: [VisionModel] { MacAISettingsModel.models(ids, existing: provider.models) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                TextField("名称", text: $provider.name)
                Picker("视觉协议", selection: Binding(get: { provider.api }, set: { provider.selectAPI($0) })) {
                    Text("OpenAI 兼容").tag(VisionAPI.openAI)
                    Text("Anthropic 兼容").tag(VisionAPI.anthropic)
                }
                TextField("基础 URL", text: $provider.baseURL, prompt: Text("https://…"))
                if provider.api == .anthropic {
                    Toggle("使用 Bearer 认证", isOn: $provider.bearerForAnthropic)
                }
                SecureField("API 密钥", text: $key, prompt: Text(store.keyLabels[provider.id] ?? "未配置"))
                    .disabled(removeKey)
                if store.keyLabels[provider.id] != nil {
                    Toggle("移除已保存的密钥", isOn: $removeKey)
                }
                Section("模型") {
                    TextField("每行一个模型 ID", text: $modelIDs, axis: .vertical).lineLimit(3...6)
                    if !provider.suggestedVisionModelIDs.isEmpty {
                        Button("填入套餐推荐模型") {
                            modelIDs = (ids + provider.suggestedVisionModelIDs).joined(separator: "\n")
                        }
                    }
                    if provider.api == .openAI {
                        Button("拉取模型列表") {
                            run { credential in
                                let fetched = try await store.client.models(provider: provider, key: credential)
                                modelIDs = fetched.joined(separator: "\n")
                                message = "已获取 \(fetched.count) 个模型。"
                            }
                        }
                    }
                    if !models.isEmpty {
                        Picker("诊断模型", selection: $testModel) {
                            Text("选择模型").tag("")
                            ForEach(models) { Text($0.id).tag($0.id) }
                        }
                        Button("诊断（带图测试）") {
                            run { credential in
                                _ = try await store.client.test(provider: provider, model: testModel, key: credential)
                                message = "模型已通过带图测试。"
                            }
                        }.disabled(!models.contains { $0.id == testModel })
                    }
                }
                if let message { Text(message).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            .formStyle(.grouped)
            .disabled(operation != nil)
            Divider()
            HStack {
                if operation != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                Button("保存") { save() }.keyboardShortcut(.defaultAction)
                    .disabled(operation != nil || provider.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding(14)
        }
        .frame(width: 520, height: 590)
        .onAppear { modelIDs = provider.models.map(\.id).joined(separator: "\n") }
        .onDisappear { operation?.cancel() }
    }

    private func run(_ action: @escaping (String) async throws -> Void) {
        message = nil
        operation = Task {
            defer { operation = nil }
            do {
                let credential = key.trimmingCharacters(in: .whitespacesAndNewlines)
                try await action(credential.isEmpty ? store.key(for: provider.id) : credential)
            } catch is CancellationError {
                return
            } catch { message = MacAISettingsModel.message(error) }
        }
    }

    private func save() {
        provider.name = provider.name.trimmingCharacters(in: .whitespacesAndNewlines)
        provider.models = models
        do {
            try store.save(provider, key: removeKey ? nil : key.trimmingCharacters(in: .whitespacesAndNewlines),
                           removeKey: removeKey)
            dismiss()
        } catch { message = MacAISettingsModel.message(error) }
    }
}
