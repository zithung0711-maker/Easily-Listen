import Foundation
import os

/// Chạy nền tác vụ dọn cache hết hạn (> 30 ngày chưa phát và không thuộc group offline) khi mở app và mỗi 6 giờ.
actor CacheCleanupService {
    private let audioCacheManager: AudioCacheManager
    private let logger = Logger(subsystem: "com.personal.easilylisten", category: "CacheCleanup")
    private var periodicTask: Task<Void, Never>?

    init(audioCacheManager: AudioCacheManager) {
        self.audioCacheManager = audioCacheManager
    }

    func startPeriodicCleanup() {
        guard periodicTask == nil else { return }
        periodicTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                if let self {
                    await self.runCleanupPass()
                }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    func runCleanupPass() async {
        let removed = await audioCacheManager.cleanupExpired(olderThanDays: 30)
        if removed > 0 {
            logger.info("Đã xoá \(removed, privacy: .public) bài cache hết hạn (> 30 ngày).")
        }
    }
}
