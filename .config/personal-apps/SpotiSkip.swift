import SwiftUI
import AppKit

private struct Playback {
    var title = "Nothing playing"
    var artist = "Open Spotify to start listening."
    var artwork: URL?
    var playing = false
    var shuffle = false
    var available = false
    var position = 0.0
    var duration = 0.0
    var updated = Date()

    func elapsed(at date: Date) -> Double {
        min(duration, position + (playing ? max(0, date.timeIntervalSince(updated)) : 0))
    }
}

// Serialize button presses and Spotify notifications without blocking the menu.
private actor Spotify {
    static let shared = Spotify()

    func read(after command: String) -> Playback {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").isEmpty else {
            return Playback()
        }
        let source = """
        with timeout of 2 seconds
            tell application id "com.spotify.client"
                \(command)
                set isPlaying to (player state is playing)
                set shuffleState to shuffling
                try
                    set song to current track
                    set fields to {isPlaying, shuffleState, name of song, artist of song, artwork url of song, (player position as integer), duration of song}
                on error
                    set fields to {isPlaying, shuffleState, "", "", "", 0, 0}
                end try
            end tell
            set AppleScript's text item delimiters to ASCII character 31
            return fields as text
        end timeout
        """
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        process.standardOutput = pipe
        process.standardError = pipe
        let unavailable = Playback(artist: "Spotify didn’t respond. Try again.")
        do { try process.run() } catch { return unavailable }
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            if output.contains("-1743") || output.contains("-1744") {
                return Playback(artist: "Allow Spotify access in System Settings → Privacy & Security → Automation.")
            }
            return unavailable
        }
        let fields = output.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
        guard fields.count == 7 else { return unavailable }
        return Playback(title: fields[2].isEmpty ? "Nothing playing" : fields[2],
                        artist: fields[3].isEmpty ? "Choose something in Spotify." : fields[3],
                        artwork: fields[4].hasPrefix("https://") ? URL(string: fields[4]) : nil,
                        playing: fields[0] == "true", shuffle: fields[1] == "true", available: true,
                        position: Double(fields[5]) ?? 0, duration: (Double(fields[6]) ?? 0) / 1000)
    }
}

struct SpotiSkipView: View {
    @ViewState private var playback = Playback()
    @ViewState private var seek: Double?
    @ViewState private var visible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .bottom) {
            AsyncImage(url: playback.artwork) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                record
            }
            .frame(width: 304, height: 304)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { openSpotify() }
            .accessibilityHidden(true)

            controls
                .padding(10)
        }
        .frame(width: 304, height: 304)
        .clipped()
        .onAppear { visible = true; update() }
        .onDisappear { visible = false; seek = nil }
        .onReceive(DistributedNotificationCenter.default().publisher(for: .init("com.spotify.client.PlaybackStateChanged"))) { _ in
            if visible { update() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { event in
            if (event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == "com.spotify.client" {
                playback = Playback()
            }
        }
    }

    private var record: some View {
        ZStack {
            Circle().strokeBorder(.primary.opacity(0.75), lineWidth: 18).frame(width: 190, height: 190)
            Circle().strokeBorder(.primary.opacity(0.25), lineWidth: 1).frame(width: 150, height: 150)
            Circle().strokeBorder(.primary.opacity(0.2), lineWidth: 1).frame(width: 130, height: 130)
            Circle().strokeBorder(.primary.opacity(0.7), lineWidth: 3).frame(width: 52, height: 52)
            Circle().fill(.primary.opacity(0.7)).frame(width: 6, height: 6)
        }
        .scaleEffect(0.85)
        .offset(y: -51)
    }

    private func openSpotify() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.spotify.client") {
            NSWorkspace.shared.open(url)
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            Button(action: openSpotify) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(playback.title).font(.headline).lineLimit(1)
                    Text(playback.artist).font(.caption).foregroundStyle(.primary.opacity(0.9))
                        .lineLimit(playback.available ? 1 : 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Open Spotify").accessibilityHint("Open Spotify")

            HStack(spacing: 0) {
                control("shuffle", label: playback.shuffle ? "Turn shuffle off" : "Turn shuffle on",
                        active: playback.shuffle) { update("set shuffling to not shuffling") }
                Spacer()
                control("backward.fill", label: "Previous track", size: 18) { update("previous track") }
                Spacer()
                control(playback.playing ? "pause.fill" : "play.fill",
                        label: playback.playing ? "Pause" : "Play", size: 24) { update("playpause") }
                Spacer()
                control("forward.fill", label: "Next track", size: 18) { update("next track") }
                Spacer()
                Menu {
                    Button("Refresh") { update() }.keyboardShortcut("r")
                    Divider()
                    Button("Quit SpotiSkip") { NSApp.terminate(nil) }.keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 32)
                .accessibilityLabel("SpotiSkip options")
            }
            if playback.duration > 0 { scrubber }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background {
            let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
            let tint = scheme == .dark ? Color.black : Color.white
            if reduceTransparency {
                shape.fill(Color(nsColor: .windowBackgroundColor))
            } else {
                shape.fill(LinearGradient(colors: [tint.opacity(0.55), tint.opacity(0.36), tint.opacity(0.50)],
                                          startPoint: .top, endPoint: .bottom))
                    .overlay(shape.strokeBorder(.white.opacity(0.2), lineWidth: 0.5))
            }
        }
    }

    private var scrubber: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = seek ?? playback.elapsed(at: context.date)
            HStack(spacing: 7) {
                Text(clock(elapsed))
                Slider(value: Binding(get: { elapsed }, set: { seek = $0 }), in: 0...playback.duration) { editing in
                    if !editing, let seek { update("set player position to \(Int(seek))") }
                }
                .controlSize(.small).tint(.primary).accessibilityLabel("Playback position")
                Text("−" + clock(playback.duration - elapsed))
            }.font(.caption2).monospacedDigit()
        }
    }

    private func clock(_ seconds: Double) -> String {
        let value = Int(max(0, seconds))
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private func update(_ command: String = "") {
        Task {
            let next = await Spotify.shared.read(after: command)
            if command.hasPrefix("set player position") || next.title != playback.title { seek = nil }
            playback = next
        }
    }

    private func control(_ symbol: String, label: String, size: CGFloat = 15, active: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .frame(width: 34, height: 34).contentShape(Circle())
        }
        .buttonStyle(.borderless).buttonBorderShape(.circle)
        .disabled(!playback.available).accessibilityLabel(label).help(label)
    }
}
