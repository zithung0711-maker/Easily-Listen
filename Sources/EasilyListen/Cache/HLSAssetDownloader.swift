@preconcurrency import AVFoundation
import Foundation

enum HLSDownloadError: Error, LocalizedError, Sendable {
    case unavailableSession
    case missingOutputLocation
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailableSession:
            return "Không khởi tạo được phiên tải HLS nền."
        case .missingOutputLocation:
            return "Không nhận được đường dẫn lưu HLS sau khi tải."
        case .downloadFailed(let message):
            return "Lỗi tải HLS: \(message)"
        }
    }
}

/// Wrapper cho `AVAssetDownloadURLSession` (background `"hls-download"`) để tải playlist `.m3u8` về máy phát offline.
final class HLSAssetDownloader: NSObject, AVAssetDownloadDelegate, @unchecked Sendable {
    private struct TaskState {
        weak var task: AVAssetDownloadTask?
        var downloadedLocation: URL?
        var lastProgress: Double = -1
        let onProgress: @Sendable (Double) -> Void
        let continuation: CheckedContinuation<URL, Error>
    }

    private let lock = NSLock()
    private var states: [Int: TaskState] = [:]
    private var session: AVAssetDownloadURLSession?

    override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: "hls-download")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        self.session = AVAssetDownloadURLSession(
            configuration: config,
            assetDownloadDelegate: self,
            delegateQueue: nil
        )
    }

    func downloadHLS(
        url: URL,
        title: String,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        guard let session else {
            throw HLSDownloadError.unavailableSession
        }

        let asset = AVURLAsset(url: url)
        guard let task = session.makeAssetDownloadTask(
            asset: asset,
            assetTitle: title,
            assetArtworkData: nil,
            options: nil
        ) else {
            throw HLSDownloadError.unavailableSession
        }

        let taskId = task.taskIdentifier

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                states[taskId] = TaskState(
                    task: task,
                    downloadedLocation: nil,
                    lastProgress: -1,
                    onProgress: onProgress,
                    continuation: continuation
                )
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            self.cancelTask(id: taskId)
        }
    }

    private func cancelTask(id: Int) {
        lock.lock()
        let task = states[id]?.task
        lock.unlock()
        task?.cancel()
    }

    // MARK: - AVAssetDownloadDelegate

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        lock.lock()
        states[assetDownloadTask.taskIdentifier]?.downloadedLocation = location
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        assetDownloadTask: AVAssetDownloadTask,
        didLoad timeRange: CMTimeRange,
        totalTimeRangesLoaded loadedTimeRanges: [NSValue],
        timeRangeExpectedToLoad: CMTimeRange
    ) {
        let expected = CMTimeGetSeconds(timeRangeExpectedToLoad.duration)
        guard expected.isFinite && expected > 0 else { return }

        let loaded = loadedTimeRanges.reduce(0.0) { partial, value in
            let sec = CMTimeGetSeconds(value.timeRangeValue.duration)
            return partial + (sec.isFinite ? sec : 0)
        }
        let ratio = min(1.0, max(0.0, loaded / expected))

        lock.lock()
        let state = states[assetDownloadTask.taskIdentifier]
        let shouldNotify: Bool
        if let state, (ratio - state.lastProgress) >= 0.02 || ratio >= 1.0 {
            states[assetDownloadTask.taskIdentifier]?.lastProgress = ratio
            shouldNotify = true
        } else {
            shouldNotify = false
        }
        let callback = state?.onProgress
        lock.unlock()

        if shouldNotify {
            callback?(ratio)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let state = states.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        lock.unlock()

        if let error {
            if (error as NSError).code == NSURLErrorCancelled {
                state.continuation.resume(throwing: CancellationError())
            } else {
                state.continuation.resume(throwing: HLSDownloadError.downloadFailed(error.localizedDescription))
            }
            return
        }

        if let location = state.downloadedLocation {
            state.onProgress(1.0)
            state.continuation.resume(returning: location)
        } else {
            state.continuation.resume(throwing: HLSDownloadError.missingOutputLocation)
        }
    }
}
