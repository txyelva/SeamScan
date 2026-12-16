import Foundation
import Observation
import SharedKit

@Observable
final class InboxService {
    private let store = InboxStore(root: AppGroup.containerURL.appending(
        path: AppGroup.Directory.inbox.rawValue, directoryHint: .isDirectory
    ))
    private(set) var jobs: [InboxJob] = []

    func refresh() {
        jobs = store.pending()
    }

    func loadJob(_ id: String) throws -> InboxJob {
        guard let uuid = UUID(uuidString: id) else { throw InboxStore.Issue.invalidJob }
        return try store.load(uuid)
    }

    func removeJob(_ id: UUID) {
        store.remove(id)
        refresh()
    }
}
