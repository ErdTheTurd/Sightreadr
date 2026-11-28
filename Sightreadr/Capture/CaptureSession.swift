import Foundation
import Observation
import SwiftUI
import UIKit

/// One captured page in a multi-page session.
struct CapturedPage: Identifiable {
    let id: UUID
    var image: UIImage
    var date: Date

    init(id: UUID = UUID(), image: UIImage, date: Date = Date()) {
        self.id = id
        self.image = image
        self.date = date
    }
}

/// In-memory multi-page capture session (photos / document scans).
@Observable
final class CaptureSession {
    var pages: [CapturedPage] = []

    func add(image: UIImage, date: Date = Date()) {
        pages.append(CapturedPage(image: image, date: date))
    }

    func add(images: [UIImage]) {
        let now = Date()
        for image in images {
            pages.append(CapturedPage(image: image, date: now))
        }
    }

    func remove(at offsets: IndexSet) {
        pages.remove(atOffsets: offsets)
    }

    func move(from source: IndexSet, to destination: Int) {
        pages.move(fromOffsets: source, toOffset: destination)
    }

    func removeAll() {
        pages.removeAll()
    }
}
