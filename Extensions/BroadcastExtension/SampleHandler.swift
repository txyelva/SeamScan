import CoreImage
import CoreMedia
import Foundation
import os
import ReplayKit
import SharedKit
import StitchKit
import UserNotifications

final class SampleHandler: RPBroadcastSampleHandler {
    private enum CaptureIssue: LocalizedError {
        case limitReached

        var errorDescription: String? { "录制已到长图长度上限，已保留目前的内容。" }
    }

    private let lock = NSLock()
    private let context = CIContext(options: [.cacheIntermediates: false])
    private var capture: Capture?

    private struct Capture {
        let inbox: InboxStore
        let draft: InboxStore.Draft
        let stitcher: KeyframeStitcher
        var lastFrame = -Double.infinity
        var lastTail = -Double.infinity
        var needsTail = false
        var keyframeCount = 0

        var tailURL: URL { draft.directory.appending(path: "tail.png") }
    }

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        do {
            let inbox = try InboxStore.shared()
            let draft = try inbox.begin()
            lock.withLock {
                capture = Capture(inbox: inbox, draft: draft, stitcher: KeyframeStitcher(workingDirectory: draft.directory))
            }
        } catch {
            finishBroadcastWithError(error)
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, lock.try() else { return }
        let failure: Error?
        do {
            try autoreleasepool { try append(sampleBuffer) }
            failure = nil
        } catch {
            failure = error
        }
        lock.unlock()
        if let failure {
            broadcastFinished()
            finishBroadcastWithError(failure)
        }
    }

    private func append(_ sample: CMSampleBuffer) throws {
        let timestamp = sample.presentationTimeStamp.seconds
        guard var current = capture, timestamp.isFinite, timestamp - current.lastFrame >= 0.08,
              current.keyframeCount < 299, os_proc_available_memory() >= 14 * 1_048_576,
              let buffer = sample.imageBuffer
        else { return }

        let orientation = (CMGetAttachment(sample, key: RPVideoSampleOrientationKey as CFString,
                                           attachmentModeOut: nil) as? NSNumber)?.int32Value ?? 1
        let input = CIImage(cvPixelBuffer: buffer).oriented(forExifOrientation: orientation)
        guard let frame = context.createCGImage(input, from: input.extent) else { throw StitchError.renderFailed }
        current.lastFrame = timestamp
        let decision = try current.stitcher.append(frame: frame, timestamp: timestamp)
        switch decision {
        case .keyframe, .lostTrack:
            current.keyframeCount += 1
            current.needsTail = false
        case .skipped:
            if timestamp - current.lastTail >= 0.35 {
                try ImageFile.write(frame, to: current.tailURL, format: .png)
                current.lastTail = timestamp
                current.needsTail = true
            }
        }
        capture = current
        if current.keyframeCount >= 299 { throw CaptureIssue.limitReached }
    }

    override func broadcastFinished() {
        let finished = lock.withLock {
            let finished = capture
            capture = nil
            return finished
        }
        guard let finished else { return }
        var published = false
        defer { if !published { finished.inbox.discard(finished.draft) } }
        do {
            if finished.needsTail, os_proc_available_memory() >= 14 * 1_048_576 {
                do {
                    let tail = try ImageFile.load(finished.tailURL)
                    try finished.stitcher.appendFinal(frame: tail)
                } catch {
                    Log.broadcast.error("无法保留录制尾帧：\(error.localizedDescription)")
                }
            }
            try? FileManager.default.removeItem(at: finished.tailURL)
            guard finished.keyframeCount > 0 else {
                notify(job: nil, needsReview: false)
                return
            }
            let result = try finished.stitcher.finish()
            guard result.keyframeURLs.count > 1 else {
                notify(job: nil, needsReview: false)
                return
            }
            try finished.inbox.publish(finished.draft, manifest: InboxManifest(
                kind: .broadcastKeyframes,
                imageFileNames: result.keyframeURLs.map(\.lastPathComponent),
                analysisJSON: try JSONEncoder().encode(result.analysis)
            ))
            published = true
            notify(job: finished.draft.id, needsReview: result.analysis.overlaps.contains { $0.confidence < 0.6 })
        } catch {
            Log.broadcast.error("无法完成滚动长图：\(error.localizedDescription)")
            notify(job: nil, needsReview: false)
        }
    }

    private func notify(job: UUID?, needsReview: Bool) {
        let content = UNMutableNotificationContent()
        if let job {
            content.title = "滚动长图已生成"
            content.body = needsReview ? "有拼缝需要确认。点按打开编辑。" : "点按打开编辑。"
            content.userInfo = ["url": "\(AppLinks.scheme)://stitch?job=\(job.uuidString)"]
        } else {
            content.title = "未生成滚动长图"
            content.body = "请录下连续向下滚动的内容，或打开 App 用「录屏转长图」。"
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: job?.uuidString ?? UUID().uuidString, content: content, trigger: nil
        )) { error in
            if let error { Log.broadcast.error("无法送出长图提醒：\(error.localizedDescription)") }
        }
    }
}
