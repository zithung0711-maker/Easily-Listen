import Foundation

struct FTSBenchmarkResult: Sendable {
    let songCount: Int
    let insertDurationMs: Double
    let averageQueryMs: Double
    let maxQueryMs: Double
    let sampleHitCount: Int
}

/// Benchmark hiệu năng tìm kiếm FTS5 với 1000 bài hát trên thiết bị thật / Simulator.
enum FTSBenchmark: Sendable {
    static func run1000Songs() async throws -> FTSBenchmarkResult {
        let tempBase = FileManager.default.temporaryDirectory
            .appendingPathComponent("easily_listen_bench_\(UUID().uuidString).sqlite")
        let walURL = URL(fileURLWithPath: tempBase.path + "-wal")
        let shmURL = URL(fileURLWithPath: tempBase.path + "-shm")

        defer {
            try? FileManager.default.removeItem(at: tempBase)
            try? FileManager.default.removeItem(at: walURL)
            try? FileManager.default.removeItem(at: shmURL)
        }

        let db = Database(databaseURL: tempBase)
        try await db.prepare()
        let repo = SongRepository(database: db)

        let artists = [
            "Sơn Tùng M-TP", "Đen Vâu", "Mỹ Tâm", "Hà Anh Tuấn",
            "Vũ.", "Hoàng Dũng", "Coldplay", "Radiohead", "Nujabes", "Joe Hisaishi"
        ]
        let genres = ["Acoustic", "Lo-fi", "Indie", "Ballad", "Jazz", "Rock"]

        let clock = ContinuousClock()
        let insertStart = clock.now
        let now = Date()

        for index in 0..<1000 {
            let artist = artists[index % artists.count]
            let genre = genres[index % genres.count]
            let record = SongRecord(
                id: "bench_\(index)",
                source: .local,
                resolvedVia: nil,
                title: "Bài Hát Thử Nghiệm Số \(index) - \(genre)",
                artist: artist,
                album: "Tuyển Tập \(index / 20)",
                durationSec: 210,
                thumbnailURL: nil,
                filePath: "EasilyListen/Music/bench_\(index).mp3",
                streamURL: nil,
                streamExpiresAt: nil,
                youtubeVideoId: nil,
                addedAt: now
            )
            try await repo.upsert(record)
        }
        let insertDurationMs = durationMillis(insertStart.duration(to: clock.now))

        let queries = [
            "Sơn Tùng", "Đen Vâu", "Acoustic", "Tuyển Tập 12",
            "Coldplay", "Ballad", "Số 500", "Nujabes", "Lo-fi", "Joe"
        ]

        var queryLatencies: [Double] = []
        var totalHits = 0
        for q in queries {
            let qStart = clock.now
            let hits = try await repo.searchFTS(query: q, limit: 100)
            let elapsed = durationMillis(qStart.duration(to: clock.now))
            queryLatencies.append(elapsed)
            totalHits += hits.count
        }

        let avgMs = queryLatencies.reduce(0, +) / Double(max(1, queryLatencies.count))
        let maxMs = queryLatencies.max() ?? 0

        return FTSBenchmarkResult(
            songCount: 1000,
            insertDurationMs: insertDurationMs,
            averageQueryMs: avgMs,
            maxQueryMs: maxMs,
            sampleHitCount: totalHits
        )
    }

    private static func durationMillis(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
