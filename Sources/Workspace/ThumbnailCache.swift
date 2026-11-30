import AppKit
import QuickLookThumbnailing

/// Quick Look thumbnails for the icon view, generated on demand (for the items on screen) and kept
/// in a bounded cache shared by every pane. Entries are keyed by file version (`key(for:scale:)`), so an
/// edited file gets a fresh thumbnail. Files without one are remembered (bounded too) and not asked for again.
@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    /// Thumbnail side in points: the icon view's fixed icon size.
    static let side: CGFloat = 64

    private let images = NSCache<NSString, NSImage>()
    /// Keys of file versions Quick Look has no thumbnail for.
    private let unavailable = NSCache<NSString, NSNull>()
    /// In-flight requests; `waiting` counts the views that still want the result (see `cancel`), `id`
    /// tells a request's callback from that of an earlier, cancelled one for the same key.
    private var pending: [String: (request: QLThumbnailGenerator.Request, id: Int, waiting: Int, completions: [(NSImage) -> Void])] = [:]
    private var lastRequestID = 0

    init(countLimit: Int = 2000) {
        images.countLimit = countLimit
        unavailable.countLimit = countLimit
    }

    /// One thumbnail: the file at a version (path, modification date, size) rendered at a pixel scale.
    nonisolated static func key(for item: FileItem, scale: CGFloat) -> String {
        let modified = item.modificationDate?.timeIntervalSinceReferenceDate ?? 0
        return "\(item.url.path)\u{0}\(modified)\u{0}\(item.size ?? -1)\u{0}\(scale)"
    }

    func cached(_ item: FileItem, scale: CGFloat) -> NSImage? {
        images.object(forKey: Self.key(for: item, scale: scale) as NSString)
    }

    /// Generates `item`'s thumbnail unless it's cached, known to have none, or a folder or package (their
    /// icon is the picture). `completion` runs on success only; check the view still shows `item`.
    func load(_ item: FileItem, scale: CGFloat, completion: @escaping (NSImage) -> Void) {
        let key = Self.key(for: item, scale: scale)
        guard !item.isDirectory, unavailable.object(forKey: key as NSString) == nil, images.object(forKey: key as NSString) == nil else { return }
        if pending[key] != nil {
            pending[key]?.waiting += 1
            pending[key]?.completions.append(completion)
            return
        }
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url, size: CGSize(width: Self.side, height: Self.side), scale: scale, representationTypes: .thumbnail
        )
        lastRequestID += 1
        let requestID = lastRequestID
        pending[key] = (request, requestID, 1, [completion])
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] representation, error in
            let image = representation?.cgImage
            let cancelled = (error as? QLThumbnailError)?.code == .requestCancelled
            Task { @MainActor in self?.finish(key, requestID: requestID, image: image, cancelled: cancelled, scale: scale) }
        }
    }

    /// A view stopped showing `item` (scrolled away, reused): the request stops once no view waits for it.
    func cancel(_ item: FileItem, scale: CGFloat) {
        let key = Self.key(for: item, scale: scale)
        guard let entry = pending[key] else { return }
        if entry.waiting > 1 {
            pending[key]?.waiting -= 1
        } else {
            pending[key] = nil
            QLThumbnailGenerator.shared.cancel(entry.request)
        }
    }

    /// A request's result. Cancelled requests still call back (with `requestCancelled`); by then their
    /// entry is gone or belongs to a newer request for the same key, so only the current request counts.
    private func finish(_ key: String, requestID: Int, image: CGImage?, cancelled: Bool, scale: CGFloat) {
        guard let entry = pending[key], entry.id == requestID else { return }
        pending[key] = nil
        guard let image else {
            if !cancelled { unavailable.setObject(NSNull(), forKey: key as NSString) }
            return
        }
        let thumbnail = NSImage(cgImage: image, size: CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale))
        images.setObject(thumbnail, forKey: key as NSString)
        for completion in entry.completions { completion(thumbnail) }
    }
}
