import PhotosUI
import ScanSewAppCore
import SwiftUI

extension StitchEditorModel {
    convenience init(items: [PhotosPickerItem], photos: any StitchPhotoLibrary) {
        self.init(input: .imageLoader { try await photos.exportPickedItems(items, to: $0) })
    }

    convenience init(screenshotIDs: [String], photos: any StitchPhotoLibrary) {
        self.init(input: .imageLoader { try await photos.exportScreenshots(screenshotIDs, to: $0) })
    }

    convenience init(video: PhotosPickerItem) {
        self.init(input: .videoLoader { options, directory, progress in
            try await StitchVideoImport.convert(video, options: options, directory: directory, progress: progress)
        })
    }
}
