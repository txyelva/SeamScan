import Foundation
import LibraryKit
import ScanKit
import ScanSewAppCore
import Observation
import SharedKit

@Observable
final class MacEnvironment {
    let containerURL = AppGroup.containerURL
    let library: LibraryStore?
    let aiProviders: AIProviderStore
    let ocr: ScanOCR?

    init() {
        #if DEBUG
        aiProviders = MacM3Fixture.enabled ? MacM3Fixture.makeStore() : AIProviderStore()
        #else
        aiProviders = AIProviderStore()
        #endif
        do {
            let root = URL.applicationSupportDirectory.appending(path: "ScanSew/Library", directoryHint: .isDirectory)
            let store: LibraryStore
            #if DEBUG
            if MacM3Fixture.enabled {
                store = try LibraryStore(inMemory: true, rootDirectory: MacM3Fixture.root)
                Task {
                    do { try await MacM3Fixture.seed(store) }
                    catch { Log.library.error("Mock 文库初始化失败：\(error.localizedDescription)") }
                }
            } else {
                store = try LibraryStore(applicationSupportDirectory: root)
            }
            #else
            store = try LibraryStore(applicationSupportDirectory: root)
            #endif
            library = store
            let worker = ScanOCR(library: store, recognizer: VisionTextRecognizer(classicMaximumDimension: 3_200))
            ocr = worker
            worker.setForegroundActive(true)
        } catch {
            library = nil
            ocr = nil
            Log.library.error("无法打开 Mac 文库：\(error.localizedDescription)")
        }
    }
}
