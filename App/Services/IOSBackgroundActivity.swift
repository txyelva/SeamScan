import ScanSewAppCore
import UIKit

struct IOSBackgroundActivity: BackgroundActivity {
    func begin(name: String, expiration: @escaping @Sendable () -> Void) -> () -> Void {
        let task = UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expiration)
        return {
            if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        }
    }
}
