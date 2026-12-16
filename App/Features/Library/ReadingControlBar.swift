import ScanKit
import SwiftUI

/// The single control row above a book page: one glass capsule, about 40 pt tall.
struct ReadingControlBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .frame(height: 40)
            .padding(.horizontal, 4)
            .glassBar(cornerRadius: 20)
            .padding(.horizontal)
            .accessibilityElement(children: .contain)
    }
}

/// Text-and-chevron capsule used for menus inside the control bar.
struct ControlChip: View {
    let title: String
    var symbol: String?
    var chevron = true
    var emphasized = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(emphasized ? SilkTheme.accent : SilkTheme.secondary)
            }
            Text(title)
                .foregroundStyle(SilkTheme.ink)
            if chevron {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(SilkTheme.secondary)
            }
        }
        .padding(.horizontal, 11)
        .frame(height: 32)
        .background(SilkTheme.ink.opacity(emphasized ? 0.07 : 0.04), in: .capsule)
        .contentShape(.capsule)
    }
}

/// `书纸 ▾` menu. Switching paper re-renders locally; cached AI pages are never requested again.
struct PaperMenu: View {
    @Binding var style: ReflowStyle

    var body: some View {
        Menu {
            Picker("外观", selection: $style.paper) {
                Text("书纸暖白").tag(ReflowStyle.Paper.warm)
                Text("经典纯白").tag(ReflowStyle.Paper.white)
                Text("无衬线").tag(ReflowStyle.Paper.modern)
            }
        } label: {
            ControlChip(title: title, symbol: "book")
        }
        .accessibilityLabel("纸张：\(title)")
        .accessibilityIdentifier("ebook.paper")
    }

    private var title: String {
        switch style.paper {
        case .warm: "书纸"
        case .white: "纯白"
        case .modern: "无衬线"
        }
    }
}

/// Prominent but quiet `✨ AI 还原` capsule.
struct AIActionChip: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 13)
                .frame(height: 32)
                .background(SilkTheme.actionFill, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }
}

/// In-row progress: `✨ AI 生成 3/9 · 12s`, a hairline bar and 取消. Never grows the row.
struct AIProgressChip: View {
    let completed: Int
    let total: Int
    let startedAt: Date?
    var slowed = false
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .foregroundStyle(SilkTheme.accent)
                .symbolEffect(.pulse, options: .repeating)
            TimelineView(.periodic(from: startedAt ?? .now, by: 1)) { timeline in
                let elapsed = max(0, Int(timeline.date.timeIntervalSince(startedAt ?? timeline.date)))
                Text("AI 生成 \(completed)/\(total) · \(elapsed)s\(slowed ? " · 降速" : "")")
                    .monospacedDigit()
                    .foregroundStyle(SilkTheme.ink)
            }
            ProgressView(value: Double(completed), total: Double(max(total, 1)))
                .progressViewStyle(.linear)
                .tint(SilkTheme.accent)
                .frame(minWidth: 36, maxWidth: 90)
                .scaleEffect(y: 0.7)
            Button("取消", action: cancel)
                .buttonStyle(.plain)
                .foregroundStyle(SilkTheme.accent)
                .padding(.horizontal, 6)
                .frame(height: 32)
                .contentShape(.rect)
        }
        .padding(.leading, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ai.ebook.progress")
    }
}

/// Small orange `⚠ N` badge that opens per-page failure reasons.
struct FailureBadge: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("\(count)", systemImage: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Color.orange, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(count) 页还原失败")
        .accessibilityIdentifier("ai.ebook.failureDetails")
    }
}
