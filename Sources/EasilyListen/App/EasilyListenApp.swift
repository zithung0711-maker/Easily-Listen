import SwiftUI
import OrderedCollections
import SQLite3

@main
struct EasilyListenApp: App {
    var body: some Scene {
        WindowGroup {
            SmokeTestView()
        }
    }
}

struct SmokeTestView: View {
    private let sources: OrderedSet<String> = ["Local", "YouTube", "SoundCloud", "Spotify"]
    private let sqliteVersion = String(cString: sqlite3_libversion())

    private let backgroundColor = Color(red: 0.07, green: 0.08, blue: 0.11)
    private let cardColor = Color(red: 0.13, green: 0.15, blue: 0.20)
    private let accentColor = Color(red: 0.22, green: 0.78, blue: 0.56)

    var body: some View {
        ZStack {
            backgroundColor.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 16) {
                Text("Easily Listen")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.white)

                Text("SQLite3: \(sqliteVersion)")
                    .font(.subheadline.monospaced())
                    .foregroundStyle(accentColor)

                VStack(alignment: .leading, spacing: 8) {
                    Text("OrderedCollections sources:")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))

                    ForEach(sources, id: \.self) { source in
                        Text("• \(source)")
                            .font(.body)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardColor, in: RoundedRectangle(cornerRadius: 12))
            }
            .padding(24)
        }
    }
}
