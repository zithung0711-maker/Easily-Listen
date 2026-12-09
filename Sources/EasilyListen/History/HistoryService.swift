import Foundation

/// Quản lý ghi nhận lịch sử phát theo đúng quy tắc:
/// - Chỉ tạo bản ghi khi vị trí nghe > 10s
/// - Cập nhật mỗi 5s và khi pause / background / kết thúc bài
/// - Đánh dấu completed = 1 khi position >= duration - 5s
@MainActor
final class HistoryService {
    private let repository: HistoryRepository

    private var activeSongId: String?
    private var activeSessionId: Int64?
    private var lastPersistDate: Date = .distantPast
    private var latestPosition: TimeInterval = 0
    private var latestDuration: TimeInterval = 0
    private var isCreatingSession = false

    init(repository: HistoryRepository) {
        self.repository = repository
    }

    /// Gọi khi bắt đầu chuyển sang bài mới.
    func beginTrack(songId: String) {
        if activeSongId != songId {
            flush(forceCompleted: false)
            activeSongId = songId
            activeSessionId = nil
            lastPersistDate = .distantPast
            latestPosition = 0
            latestDuration = 0
            isCreatingSession = false
        }
    }

    /// Gọi định kỳ (0.5s) từ `AudioPlayerManager`.
    func onProgress(songId: String, position: TimeInterval, duration: TimeInterval) {
        if activeSongId != songId {
            beginTrack(songId: songId)
        }

        latestPosition = position
        latestDuration = duration

        // Quy tắc: chỉ tạo bản ghi lịch sử khi nghe quá 10 giây.
        guard position > 10 else { return }

        let now = Date()
        let completed = Self.isCompleted(position: position, duration: duration)

        if activeSessionId == nil {
            guard !isCreatingSession else { return }
            isCreatingSession = true
            Task { [weak self] in
                guard let self else { return }
                do {
                    let rowId = try await self.repository.insertSession(
                        songId: songId,
                        playedAt: now,
                        positionSec: position,
                        completed: completed,
                        context: nil
                    )
                    if self.activeSongId == songId {
                        self.activeSessionId = rowId
                        self.lastPersistDate = now
                    }
                } catch {
                    // Bỏ qua lỗi ghi lịch sử tạm thời để không gián đoạn phát nhạc.
                }
                self.isCreatingSession = false
            }
            return
        }

        // Cập nhật định kỳ mỗi 5 giây (hoặc ngay khi bài chuyển sang completed).
        let elapsedSinceWrite = now.timeIntervalSince(lastPersistDate)
        if elapsedSinceWrite >= 5.0 || completed {
            persistUpdate(position: position, duration: duration, at: now)
        }
    }

    /// Ghi ngay vị trí hiện tại (dùng khi pause, vào nền hoặc đổi bài).
    func flush(forceCompleted: Bool = false) {
        guard let songId = activeSongId else { return }
        let position = forceCompleted && latestDuration > 0 ? latestDuration : latestPosition
        let duration = latestDuration

        guard position > 10 || forceCompleted else { return }

        let now = Date()
        let completed = forceCompleted || Self.isCompleted(position: position, duration: duration)

        if activeSessionId == nil {
            guard !isCreatingSession else { return }
            isCreatingSession = true
            Task { [weak self] in
                guard let self else { return }
                do {
                    let rowId = try await self.repository.insertSession(
                        songId: songId,
                        playedAt: now,
                        positionSec: position,
                        completed: completed,
                        context: nil
                    )
                    if self.activeSongId == songId {
                        self.activeSessionId = rowId
                        self.lastPersistDate = now
                    }
                } catch {}
                self.isCreatingSession = false
            }
        } else {
            persistUpdate(position: position, duration: duration, at: now, forceCompleted: completed)
        }
    }

    private func persistUpdate(
        position: TimeInterval,
        duration: TimeInterval,
        at date: Date,
        forceCompleted: Bool = false
    ) {
        guard let sessionId = activeSessionId else { return }
        let completed = forceCompleted || Self.isCompleted(position: position, duration: duration)
        lastPersistDate = date

        Task { [repository] in
            try? await repository.updateSession(
                id: sessionId,
                playedAt: date,
                positionSec: position,
                completed: completed
            )
        }
    }

    private static func isCompleted(position: TimeInterval, duration: TimeInterval) -> Bool {
        guard duration > 5 else { return false }
        return position >= duration - 5.0
    }
}
