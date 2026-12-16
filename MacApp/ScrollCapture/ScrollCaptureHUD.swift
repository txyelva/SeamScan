import AppKit
import CaptureKit
import ScanSewAppCore
import StitchKit
import SwiftUI

@MainActor @Observable
final class ScrollCaptureHUD {
    private let border: NSPanel
    private let controls: NSPanel
    private let engine: ScrollCaptureEngine
    private let workspace: StitchWorkspace
    private let options: StitchOptions
    private let hotkeys: HotkeyCenter
    private var reader: Task<Void, Never>?
    private var ended = false
    private(set) var count = 0
    private(set) var strips: [CGImage] = []
    private(set) var lostTrack = false
    private(set) var finishing = false
    var onComplete: ((Result<StitchRecentPreview, Error>?, String?) -> Void)?

    init(region: DisplayRect, selection: CGRect, visible: CGRect, hotkeys: HotkeyCenter) throws {
        workspace = try StitchWorkspace()
        let columns = max(16, NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay))
        var options = StitchOptions()
        options.detectFixedRegions = UserDefaults.standard.object(forKey: AppSettings.Key.detectFixedRegions) as? Bool
            ?? AppSettings.Default.detectFixedRegions
        self.options = options
        self.hotkeys = hotkeys
        engine = ScrollCaptureEngine(directory: workspace.url, mask: NoiseMask(rightColumns: Int(ceil(columns * region.scale))),
                                     options: options)

        let line = 1 / region.scale
        border = Self.panel(selection.insetBy(dx: -line, dy: -line))
        border.ignoresMouseEvents = true
        let width: CGFloat = 226
        let height: CGFloat = 326
        let x: CGFloat
        if selection.maxX + width + 12 <= visible.maxX {
            x = selection.maxX + 12
        } else if selection.minX - width - 12 >= visible.minX {
            x = selection.minX - width - 12
        } else {
            x = max(visible.minX, visible.maxX - width)
        }
        controls = Self.panel(CGRect(x: x, y: max(visible.minY, min(visible.maxY, selection.maxY) - height),
                                     width: width, height: height))
        border.contentView = NSHostingView(rootView: Border(hud: self, line: line))
        controls.contentView = NSHostingView(rootView: Controls(hud: self))
        border.orderFrontRegardless()
        controls.orderFrontRegardless()
        hotkeys.setScrollControls { [weak self] finish in
            if finish { self?.finish() } else { self?.cancel() }
        }
        let ids = Set([border, controls].compactMap { CGWindowID(exactly: $0.windowNumber) })
        reader = Task { [weak self] in
            do {
                let source = try await ScreenScrollStream(region: region, excluding: ids)
                do {
                    for await frame in source.frames {
                        guard let self, !Task.isCancelled else { break }
                        if let update = try await self.engine.ingest(frame), !Task.isCancelled {
                            self.count = update.count
                            self.lostTrack = update.lostTrack
                            if let strip = update.strip { self.strips.append(strip) }
                            if let reason = update.stopReason {
                                self.finish(reason: reason)
                                break
                            }
                        }
                    }
                } catch {
                    await source.stop()
                    throw error
                }
                await source.stop()
                if !Task.isCancelled { self?.finish(reason: .streamEnded) }
            } catch {
                if !Task.isCancelled { self?.complete(.failure(error)) }
            }
        }
    }

    func finish(reason: ScrollCaptureEngine.StopReason? = nil) {
        guard !ended, !finishing else { return }
        finishing = true
        hotkeys.setScrollControls(nil)
        reader?.cancel()
        let stopping = reader
        Task {
            await stopping?.value
            do {
                let result = try await engine.finish()
                let plan = try StitchPlanner.makePlan(result.analysis, railMode: options.sideRailMode,
                                                      lowConfidenceThreshold: options.lowConfidenceThreshold)
                let images = result.keyframeURLs.map { PickedImage(fileURL: $0, assetIdentifier: nil) }
                let preview = StitchRecentPreview(workspace: workspace, images: images,
                                                  analysis: result.analysis, plan: plan, options: options)
                complete(.success(preview), message: reason?.message)
            } catch {
                complete(.failure(error))
            }
        }
    }

    func cancel() {
        guard !finishing, !ended else { return }
        finishing = true
        hotkeys.setScrollControls(nil)
        reader?.cancel()
        Task {
            await reader?.value
            complete(nil)
        }
    }

    private func complete(_ result: Result<StitchRecentPreview, Error>?, message: String? = nil) {
        guard !ended else { return }
        ended = true
        reader = nil
        hotkeys.setScrollControls(nil)
        [border, controls].forEach {
            $0.orderOut(nil)
            $0.contentView = nil
        }
        onComplete?(result, message)
    }

    private static func panel(_ rect: CGRect) -> NSPanel {
        let panel = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    private struct Border: View {
        let hud: ScrollCaptureHUD
        let line: CGFloat

        var body: some View {
            Rectangle().strokeBorder(hud.lostTrack ? Color.orange : Color.accentColor,
                                     style: StrokeStyle(lineWidth: line, dash: [5, 4]))
        }
    }

    private struct Controls: View {
        let hud: ScrollCaptureHUD

        var body: some View {
            VStack(spacing: 8) {
                LiveStripPreview(strips: hud.strips)
                Text("已采集 \(hud.count) 帧").font(.caption.monospacedDigit())
                if hud.finishing {
                    ProgressView("正在精算拼缝…").controlSize(.small)
                } else {
                    Text(hud.lostTrack ? "滚太快了，稍微回滚一点" : "向下滚动目标页面…")
                        .font(.caption)
                        .foregroundStyle(hud.lostTrack ? Color.orange : Color.secondary)
                    HStack {
                        Button("取消（Esc）") { hud.cancel() }.keyboardShortcut(.cancelAction)
                        Button("完成（↩）") { hud.finish() }.keyboardShortcut(.defaultAction)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18))
            .padding(3)
        }
    }
}
