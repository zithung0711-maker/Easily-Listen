import Foundation
import SwiftUI
import UIKit

/// Cache ảnh bìa lazy-load: resize ≤ 128×128 trước khi ghi xuống `Caches/EasilyListen/Thumbnails/`.
actor ThumbnailCache {
    static let shared = ThumbnailCache()

    private var memoryCache: [URL: Data] = [:]
    private var memoryOrder: [URL] = []
    private let maxMemoryEntries = 80

    static func cacheDirectory() -> URL {
        AudioCacheManager.cachesRootDirectory()
            .appendingPathComponent("EasilyListen", isDirectory: true)
            .appendingPathComponent("Thumbnails", isDirectory: true)
    }

    func imageData(for url: URL) async -> Data? {
        if let inMemory = memoryCache[url] {
            return inMemory
        }

        let diskURL = Self.cacheDirectory()
            .appendingPathComponent(SHA256Util.hex(url.absoluteString) + ".jpg")

        if let diskData = try? Data(contentsOf: diskURL) {
            storeInMemory(diskData, for: url)
            return diskData
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        guard
            let (rawData, response) = try? await URLSession.shared.data(for: request),
            let http = response as? HTTPURLResponse,
            (200...299).contains(http.statusCode),
            let downsampled = Self.downsampleJPEG(data: rawData, maxDimension: 128)
        else {
            return nil
        }

        try? Self.ensureDirectory()
        try? downsampled.write(to: diskURL, options: [.atomic])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableURL = diskURL
        try? mutableURL.setResourceValues(values)

        storeInMemory(downsampled, for: url)
        return downsampled
    }

    private func storeInMemory(_ data: Data, for url: URL) {
        memoryCache[url] = data
        memoryOrder.removeAll { $0 == url }
        memoryOrder.append(url)
        if memoryOrder.count > maxMemoryEntries, let oldest = memoryOrder.first {
            memoryOrder.removeFirst()
            memoryCache.removeValue(forKey: oldest)
        }
    }

    private static func ensureDirectory() throws {
        let dir = cacheDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var mutableDir = dir
        try? mutableDir.setResourceValues(values)
    }

    private static func downsampleJPEG(data: Data, maxDimension: CGFloat) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let size = image.size
        guard size.width > 0 && size.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(size.width, size.height))
        let targetSize = CGSize(
            width: max(1, (size.width * scale).rounded()),
            height: max(1, (size.height * scale).rounded())
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return resized.jpegData(compressionQuality: 0.82)
    }
}

/// View hiển thị thumbnail lazy với fallback icon nhạc tối giản.
struct CachedThumbnailView: View {
    let url: URL?
    let size: CGFloat
    var cornerRadius: CGFloat = 8
    var isCurrent: Bool = false

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius)
                .fill(isCurrent ? AppTheme.accent.opacity(0.2) : AppTheme.surfaceElevated)
                .frame(width: size, height: size)

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            } else {
                Image(systemName: isCurrent ? "waveform" : "music.note")
                    .font(size > 100 ? .system(size: 64) : .body)
                    .foregroundStyle(isCurrent ? AppTheme.accent : AppTheme.textSecondary)
            }
        }
        .task(id: url) {
            image = nil
            guard let url else { return }
            if let data = await ThumbnailCache.shared.imageData(for: url),
               !Task.isCancelled,
               let decoded = UIImage(data: data) {
                image = decoded
            }
        }
    }
}
