import SwiftUI
#if os(iOS)
import ImageIO
#endif

enum SilkTheme {
    static let paper = Color(.silkPaper)
    static let card = Color(.silkCard)
    static let inset = Color(.silkInset)
    static let ink = Color(.silkInk)
    static let secondary = Color(.silkSecondary)
    static let accent = Color.accentColor
    static let line = ink.opacity(0.12)
    static let seam = rgb(0xEE850B)
    static let warningInk = Color(.silkWarningInk)
    // 深色主题的强调色用于文字。带白字的实心按钮两种外观共用深靛蓝。
    static let actionFill = rgb(0x304FC2)
    static let tintWash = accent.opacity(0.10)
    static let darkroom = rgb(0x101216)
    static let guide = rgb(0xBBD5FF)
    static let binding = rgb(0xFFD079)

    static let listCornerRadius: CGFloat = 22
    static let cardRadius: CGFloat = 18
    static let smallRadius: CGFloat = 12
    static let hitSize: CGFloat = 44
    static let gutter: CGFloat = 20
    static let gap: CGFloat = 12
    static let rhythm: CGFloat = 8
    static let heading = Font.title2.weight(.bold)
    static let tool = Font.subheadline.weight(.semibold)
    static let symbol = Font.body.weight(.medium)
    static let caption = Font.footnote
    static let leading: CGFloat = 3

    private static func rgb(_ hex: UInt32) -> Color {
        Color(red: Double((hex >> 16) & 255) / 255,
                green: Double((hex >> 8) & 255) / 255,
                blue: Double(hex & 255) / 255)
    }
}

#if os(iOS)
struct SilkAction: ButtonStyle {
    var height: CGFloat = 50
    var cornerRadius: CGFloat = SilkTheme.cardRadius
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(.white)
            .background(SilkTheme.actionFill, in: .rect(cornerRadius: cornerRadius))
            .opacity(isEnabled ? 1 : 0.45)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.975 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: configuration.isPressed)
    }
}

/// Quiet icon button for tool bars: no resting fill, so the primary action stays the only colour.
/// A soft pill appears while pressed; the hit area stays at least 44 × 44 pt.
/// Pass `titled: true` for icon-and-text buttons, which keep a faint resting fill so they read as
/// buttons. Disabled buttons dim explicitly: a tinted `.bordered` button in dark mode still renders
/// a bright label when disabled and looks tappable.
struct SilkIconButton: ButtonStyle {
    var titled = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Group {
            if titled {
                configuration.label.labelStyle(.titleAndIcon).padding(.horizontal, 14)
            } else {
                configuration.label.labelStyle(.iconOnly).font(SilkTheme.symbol)
            }
        }
        .foregroundStyle(SilkTheme.ink)
        .frame(minWidth: 48, minHeight: 44)
        .background(SilkTheme.ink.opacity((configuration.isPressed ? 0.10 : 0) + (titled ? 0.06 : 0)),
                    in: .capsule)
        .contentShape(.capsule)
        .opacity(isEnabled ? 1 : 0.35)
    }
}

extension View {
    /// Pass `elevated: false` inside a `List` or `Form`: rows clip their bounds, which cuts the
    /// shadow into a hard band, and the neighbouring cells are flat anyway.
    func paperCard(cornerRadius: CGFloat = SilkTheme.cardRadius, elevated: Bool = true) -> some View {
        background {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(SilkTheme.card)
                .shadow(color: .black.opacity(elevated ? 0.045 : 0), radius: 5, y: 2)
        }
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius)
                .strokeBorder(SilkTheme.line)
                .allowsHitTesting(false)
        }
    }

    func glassBar(cornerRadius: CGFloat = SilkTheme.listCornerRadius) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(SilkTheme.line)
                    .allowsHitTesting(false)
            }
    }
}

struct FlowMark: View {
    let size: CGFloat

    var body: some View {
        Image(.flowMark)
            .resizable()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: 14))
            .accessibilityHidden(true)
    }
}

/// Brand lockup at the top of the launch tab. The other tabs use plain large titles.
struct BrandHeader: View {
    var body: some View {
        HStack(spacing: 12) {
            FlowMark(size: 50)
            VStack(alignment: .leading, spacing: 3) {
                Text(Bundle.main.appDisplayName)
                    .font(SilkTheme.heading)
                    .foregroundStyle(SilkTheme.ink)
                Text("SeamScan · 长图与扫描")
                    .font(.subheadline)
                    .foregroundStyle(SilkTheme.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct PaperThumbnail: View {
    let url: URL?
    let width: CGFloat
    let height: CGFloat
    var symbol = "doc.text"
    @State private var image: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(SilkTheme.inset)
            .overlay {
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .padding(5)
                        .shadow(color: .black.opacity(0.12), radius: 2, y: 1)
                } else {
                    Image(systemName: symbol)
                        .font(.title3)
                        .foregroundStyle(SilkTheme.secondary)
                }
            }
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(SilkTheme.line) }
            .frame(width: width, height: height)
            .accessibilityHidden(true)
            .task(id: url) {
                image = nil
                guard let url else { return }
                let thumbnail = await Self.load(url, maximumSide: Int(max(width, height) * displayScale))
                if !Task.isCancelled { image = thumbnail }
            }
    }

    @concurrent
    nonisolated private static func load(_ url: URL, maximumSide: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumSide
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
#endif

/// 以同一幅手绘的山景小样区分拼接、取景与成册。仅作装饰，信息仍由标题提供。
struct PaperStudy: View {
    enum Subject { case stitch, scan, library }
    let subject: Subject
    var width: CGFloat = 110
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 120
            context.scaleBy(x: scale, y: scale)
            let outline = Color.black.opacity(0.16)
            let sheet = Color(red: 1, green: 0.993, blue: 0.967)
            let blue = SilkTheme.actionFill
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat = 1) -> Path {
                Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: r)
            }
            func line(_ points: [CGPoint]) -> Path {
                Path { path in path.addLines(points) }
            }

            context.translateBy(x: 60, y: 50)
            let card = box(-31, -39, 62, 78, 5)
            context.drawLayer { back in
                back.rotate(by: .degrees(subject == .scan ? -9 : 11))
                back.translateBy(x: 6, y: 1)
                back.fill(card, with: .color(blue.opacity(scheme == .dark ? 0.95 : 0.2)))
                back.stroke(card, with: .color(blue.opacity(0.32)), lineWidth: 1)
            }
            if subject != .scan { context.rotate(by: .degrees(-6)) }
            context.drawLayer { paper in
                paper.addFilter(.shadow(color: .black.opacity(0.14), radius: 3, y: 3))
                paper.fill(card, with: .color(sheet))
            }
            context.stroke(card, with: .color(outline), lineWidth: 0.8)
            let sky = box(-24, -32, 48, 34, 2)
            context.fill(sky, with: .color(blue.opacity(0.10)))
            context.fill(Path(ellipseIn: CGRect(x: 6, y: -28, width: 10, height: 10)), with: .color(SilkTheme.seam))
            context.drawLayer { scene in
                scene.clip(to: sky)
                scene.fill(line([.init(x: -25, y: -8), .init(x: -9, y: -24), .init(x: 18, y: 3),
                                 .init(x: -25, y: 3)]), with: .color(blue.opacity(0.42)))
                scene.fill(line([.init(x: -18, y: 3), .init(x: 9, y: -14), .init(x: 25, y: -7),
                                 .init(x: 25, y: 3)]), with: .color(blue))
            }
            for (i, length) in [28, 48, 43, 36].enumerated() {
                context.fill(box(-24, 10 + CGFloat(i) * 6, CGFloat(length), i == 0 ? 3 : 2),
                             with: .color(blue.opacity(i == 0 ? 0.95 : 0.30)))
            }
            switch subject {
            case .stitch:
                context.stroke(line([.init(x: -45, y: 5), .init(x: 45, y: 5)]), with: .color(SilkTheme.seam),
                               style: .init(lineWidth: 2, lineCap: .round, dash: [4, 4]))
                for x in [-47.0, 47.0] {
                    context.fill(Path(ellipseIn: CGRect(x: x - 3, y: 2, width: 6, height: 6)), with: .color(SilkTheme.seam))
                }
            case .scan:
                for x: CGFloat in [-1, 1] {
                    for y: CGFloat in [-1, 1] {
                        context.stroke(line([.init(x: 26*x, y: 44*y), .init(x: 38*x, y: 44*y), .init(x: 38*x, y: 32*y)]),
                                       with: .color(SilkTheme.accent), style: .init(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    }
                }
            case .library:
                context.fill(box(-29, -38, 3, 76), with: .color(blue.opacity(0.55)))
            }
        }
        .frame(width: width, height: width * 5 / 6)
        .accessibilityHidden(true)
    }
}

#if os(iOS)
struct StudyHeader: View {
    let subject: PaperStudy.Subject
    let title: String
    let detail: String
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: SilkTheme.gap) {
            VStack(alignment: .leading, spacing: SilkTheme.rhythm) {
                Text(title).font(SilkTheme.heading).accessibilityAddTraits(.isHeader)
                Text(detail)
                    .font(.subheadline)
                    .lineSpacing(SilkTheme.leading)
                    .foregroundStyle(SilkTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !type.isAccessibilitySize { PaperStudy(subject: subject, width: 94) }
        }
    }
}

struct ImportLabel: View {
    let title: String
    let detail: String
    let icon: String

    var body: some View {
        HStack(spacing: SilkTheme.gap) {
            Image(systemName: icon)
                .font(SilkTheme.symbol)
                .foregroundStyle(SilkTheme.accent)
                .frame(width: 34, height: 34)
                .background(SilkTheme.tintWash, in: .rect(cornerRadius: SilkTheme.smallRadius))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(SilkTheme.tool).foregroundStyle(SilkTheme.ink)
                if !detail.isEmpty {
                    Text(detail).font(SilkTheme.caption).foregroundStyle(SilkTheme.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.forward")
                .font(.caption.weight(.semibold))
                .foregroundStyle(SilkTheme.secondary)
                .accessibilityHidden(true)
        }
        .frame(minHeight: SilkTheme.hitSize)
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}
#endif
