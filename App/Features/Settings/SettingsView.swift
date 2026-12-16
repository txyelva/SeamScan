import ScanSewAppCore
import ScanKit
import SharedKit
import SwiftUI

struct SettingsView: View {
    @AppStorage(AppSettings.Key.stitchExportFormat) private var exportFormat = AppSettings.Default.stitchExportFormat
    @AppStorage(AppSettings.Key.deleteOriginalsAfterStitch) private var deleteOriginals = AppSettings.Default.deleteOriginalsAfterStitch
    @AppStorage(AppSettings.Key.sliceHeight) private var sliceHeight = AppSettings.Default.sliceHeight
    @AppStorage(AppSettings.Key.detectFixedRegions) private var detectFixedRegions = AppSettings.Default.detectFixedRegions
    @AppStorage(AppSettings.Key.scanDefaultFilter) private var defaultFilter = AppSettings.Default.scanDefaultFilter
    @AppStorage(AppSettings.Key.ocrIncludeEnglish) private var ocrIncludeEnglish = AppSettings.Default.ocrIncludeEnglish

    var body: some View {
        Form {
            Section {
                HStack(spacing: SilkTheme.gap) {
                    FlowMark(size: 46)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(Bundle.main.appDisplayName).font(.title3.bold())
                        Label("SeamScan · 默认离线", systemImage: "lock.shield")
                            .font(SilkTheme.caption)
                            .foregroundStyle(SilkTheme.secondary)
                    }
                }
                .padding(.vertical, 4)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
            }

            Section("长图") {
                Picker(selection: $exportFormat) {
                    ForEach(ImageFormat.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    settingsLabel("导出格式", icon: "square.and.arrow.up")
                }
                Picker(selection: $sliceHeight) {
                    ForEach([2000, 4000, 8000], id: \.self) { height in
                        Text("\(height) 像素").tag(height)
                    }
                } label: {
                    settingsLabel("切片最大高度", icon: "crop")
                }
                Toggle(isOn: $detectFixedRegions) {
                    settingsLabel("自动去除重复的顶栏和底栏", icon: "rectangle.on.rectangle")
                }
                Toggle(isOn: $deleteOriginals) {
                    settingsLabel("拼完后删除原截图", icon: "trash")
                }
            }
            .listRowBackground(SilkTheme.card)
            .listRowSeparatorTint(SilkTheme.line)

            Section("扫描") {
                Picker(selection: $defaultFilter) {
                    ForEach(ScanFilter.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    settingsLabel("默认滤镜", icon: "slider.horizontal.3")
                }
                Toggle(isOn: $ocrIncludeEnglish) {
                    settingsLabel("同时识别英文", icon: "character.book.closed")
                }
            }
            .listRowBackground(SilkTheme.card)
            .listRowSeparatorTint(SilkTheme.line)

            Section("电子书") {
                NavigationLink {
                    AIProviderSettings().explicitBack()
                } label: {
                    settingsLabel("AI 模型与供应商", icon: "viewfinder")
                }
            }
            .listRowBackground(SilkTheme.card)

            Section("隐私说明") {
                Text("扫描、文字识别、离线排版和校对默认都在本机完成。")
                    .font(SilkTheme.tool)
                Text("启用 AI 还原并确认后，所选扫描页和本机识别文字会直连你设置的 API 地址，无需经过开发者服务器。API Key 仅保存在本机钥匙串，扫描原页保存在文库。")
                    .font(SilkTheme.caption).lineSpacing(SilkTheme.leading)
                    .foregroundStyle(SilkTheme.secondary)
            }
            .listRowBackground(SilkTheme.card)

            Section("关于") {
                LabeledContent {
                    Text(Bundle.main.appVersionDescription)
                        .foregroundStyle(SilkTheme.secondary)
                } label: {
                    settingsLabel("版本", icon: "info.circle")
                }
            }
            .listRowBackground(SilkTheme.card)
        }
        .listSectionSpacing(SilkTheme.gutter)
        .scrollContentBackground(.hidden)
        .foregroundStyle(SilkTheme.ink)
        .background(SilkTheme.paper.ignoresSafeArea())
        .navigationTitle("设置")
    }

    private func settingsLabel(_ title: String, icon: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: icon)
                .font(SilkTheme.symbol)
                .foregroundStyle(SilkTheme.accent)
                .frame(width: 30)
        }
        .frame(minHeight: 32)
    }
}

extension Bundle {
    var appDisplayName: String {
        object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "天衣无缝"
    }

    var appVersionDescription: String {
        let version = object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-"
        let build = object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        return "\(version) (\(build))"
    }
}
