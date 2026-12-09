import SwiftUI
import UIKit
import AVFoundation
import AVKit
import MediaPlayer
import ImageIO

@main
struct IcecastRadioApp: App {
    @StateObject private var radio = RadioModel()
    var body: some Scene {
        WindowGroup {
            PlayerView(radio: radio).preferredColorScheme(.dark)
        }
    }
}

struct StationConfig: Codable, Equatable {
    var stream = ""
    var status = ""
    var artwork = ""
    static func url(_ string: String) -> URL? {
        guard let u = URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = u.scheme?.lowercased(), scheme == "https",
              u.host != nil, u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else { return nil }
        return u
    }
    var valid: Bool {
        Self.url(stream) != nil && (status.isEmpty || Self.url(status) != nil) &&
        (artwork.isEmpty || Self.url(artwork) != nil)
    }
}

struct Track: Identifiable, Equatable {
    let id = UUID()
    var artist: String
    var song: String
    var time = Date()
    var key: String { artist + " – " + song }
}

private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
    }
}

final class RadioModel: ObservableObject {
    @Published private(set) var config: StationConfig
    @Published private(set) var track: Track?
    @Published private(set) var history: [Track] = []
    @Published private(set) var cover: UIImage?
    @Published private(set) var listeners: Int?
    @Published private(set) var online = false
    @Published private(set) var requested = false
    @Published private(set) var playing = false
    @Published private(set) var message: String?
    private let player = AVPlayer()
    private var playbackObservation: NSKeyValueObservation?
    private var itemObservation: NSKeyValueObservation?
    private var polling: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var generation = UUID()
    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 15
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c, delegate: HTTPSRedirectDelegate(), delegateQueue: nil)
    }()

    init() {
        config = UserDefaults.standard.data(forKey: "public.station.v1")
            .flatMap { try? JSONDecoder().decode(StationConfig.self, from: $0) }
            .flatMap { $0.valid ? $0 : nil } ?? StationConfig()
        player.automaticallyWaitsToMinimizeStalling = true
        playbackObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.syncPlayback() }
        }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.play() }; return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.stop() }; return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            DispatchQueue.main.async { self?.toggle() }; return .success
        }
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
        center.changePlaybackPositionCommand.isEnabled = false
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  AVAudioSession.InterruptionType(rawValue: raw) == .began else { return }
            self?.stop()
        }
    }

    func startPolling() {
        guard polling == nil else { return }
        polling = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
    }

    func apply(_ value: StationConfig) {
        guard value.valid || value == StationConfig() else { return }
        stop(); polling?.cancel(); polling = nil; coverTask?.cancel()
        generation = UUID(); config = value; track = nil; cover = nil; history = []
        online = false; listeners = nil; message = nil
        if let data = try? JSONEncoder().encode(value) { UserDefaults.standard.set(data, forKey: "public.station.v1") }
        startPolling()
    }

    func toggle() { requested ? stop() : play() }
    func play() {
        guard !requested else { return }
        guard let url = StationConfig.url(config.stream) else { message = "Nejprve nastav HTTPS adresu streamu."; return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch { message = "Nelze aktivovat zvuk: \(error.localizedDescription)"; return }
        message = nil; requested = true
        let item = AVPlayerItem(url: url)
        itemObservation = item.observe(\.status, options: [.new]) { [weak self, weak item] _, _ in
            DispatchQueue.main.async {
                guard let self, let item, self.player.currentItem === item, item.status == .failed else { return }
                self.fail("Stream není dostupný.")
            }
        }
        player.replaceCurrentItem(with: item); player.play(); updateNowPlaying()
        timeoutTask?.cancel()
        timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard !Task.isCancelled, let self, self.requested, !self.playing else { return }
            self.fail("Stream se nepodařilo načíst. Zkontroluj síť a adresu serveru.")
        }
    }
    func stop() {
        requested = false; playing = false; timeoutTask?.cancel(); itemObservation = nil
        player.pause(); player.replaceCurrentItem(with: nil)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }
    private func fail(_ reason: String) { stop(); message = reason }
    private func syncPlayback() {
        playing = requested && player.timeControlStatus == .playing
        if playing { timeoutTask?.cancel() }
        updateNowPlaying()
    }
    private func updateNowPlaying() {
        guard requested else { return }
        var info: [String: Any] = [MPMediaItemPropertyTitle: track?.song ?? "Živé vysílání",
            MPMediaItemPropertyArtist: track?.artist ?? "Icecast Radio",
            MPMediaItemPropertyAlbumTitle: "Icecast Radio",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0]
        if let image = cover ?? UIImage(named: "StationCover") {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func fetch(_ url: URL, limit: Int = 1_048_576) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.url?.scheme?.lowercased() == "https",
              response.expectedContentLength <= Int64(limit) else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
    @MainActor func refresh() async {
        let stamp = generation
        guard let url = StationConfig.url(config.status) else { return }
        do {
            let data = try await fetch(url)
            guard !Task.isCancelled, generation == stamp else { return }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw URLError(.cannotParseResponse) }
            var artist = "Icecast Radio", song = "Živé vysílání", count: Int?
            if let current = json["currentSong"] as? String, !current.isEmpty, json["error"] == nil {
                artist = json["currentArtist"] as? String ?? artist; song = current
                count = Self.number(json["listeners"])
            } else {
                let ice = json["icestats"] as? [String: Any]
                let raw = ice?["source"]
                let sources = (raw as? [[String: Any]]) ?? (raw as? [String: Any]).map { [$0] } ?? []
                let path = StationConfig.url(config.stream)?.path ?? "/radio.mp3"
                let source = sources.first { s in
                    let mount = s["mount"] as? String
                    let listen = (s["listenurl"] as? String).flatMap(URL.init(string:))?.path
                    return mount == path || listen == path
                } ?? (sources.count == 1 && sources[0]["mount"] == nil && sources[0]["listenurl"] == nil ? sources[0] : nil)
                guard let source else { throw URLError(.resourceUnavailable) }
                count = Self.number(source["listeners"])
                if let title = source["title"] as? String, !title.isEmpty {
                    if let split = title.range(of: " - ") {
                        artist = String(title[..<split.lowerBound]); song = String(title[split.upperBound...])
                    } else { song = title }
                }
            }
            online = true; listeners = count
            let next = Track(artist: Self.clean(artist), song: Self.clean(song))
            if next.key != track?.key {
                if let old = track, old.song != "Živé vysílání" { history.insert(old, at: 0); history = Array(history.prefix(30)) }
                track = next; cover = nil; updateNowPlaying(); loadCover(next, stamp: stamp)
            }
        } catch {
            guard !Task.isCancelled, generation == stamp else { return }
            online = false; listeners = nil
        }
    }
    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "&apos;", with: "'").replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func number(_ x: Any?) -> Int? { (x as? NSNumber)?.intValue ?? (x as? String).flatMap(Int.init) }
    @MainActor private func loadCover(_ t: Track, stamp: UUID) {
        coverTask?.cancel()
        guard let base = StationConfig.url(config.artwork), var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return }
        parts.queryItems = (parts.queryItems ?? []).filter { $0.name != "term" } + [URLQueryItem(name: "term", value: t.artist + " " + t.song)]
        guard let url = parts.url else { return }
        coverTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let data = try await self.fetch(url)
                let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
                let rows = json?["results"] as? [[String: Any]]
                guard let raw = rows?.first?["artworkUrl100"] as? String,
                      let imageURL = StationConfig.url(raw.replacingOccurrences(of: "100x100bb.jpg", with: "600x600bb.jpg")) else { return }
                let imageData = try await self.fetch(imageURL, limit: 4_194_304)
                guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
                      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 600,
                        kCGImageSourceCreateThumbnailWithTransform: true
                      ] as CFDictionary) else { return }
                guard !Task.isCancelled, self.generation == stamp, self.track?.id == t.id else { return }
                self.cover = UIImage(cgImage: image); self.updateNowPlaying()
            } catch { /* Logo zůstane jako náhradní obal. */ }
        }
    }
}

private let accent = Color(red: 0.70, green: 0.18, blue: 0.27)

struct PlayerView: View {
    @ObservedObject var radio: RadioModel
    @State private var settings = false
    @State private var history = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geo in
            let compactHeight = geo.size.height < 780
            let narrowWidth = geo.size.width < 390
            let coverSize = min(max(geo.size.width - (compactHeight ? 120 : 90), compactHeight ? 140 : 150), compactHeight ? 250 : 310)
            let headerSize: CGFloat = narrowWidth ? 18 : 20
            let subtitleSize: CGFloat = narrowWidth ? 8 : 9
            let songFont: Font = compactHeight ? .system(.title3, design: .rounded, weight: .heavy) : .system(.title2, design: .rounded, weight: .heavy)
            let artistFont: Font = compactHeight ? .subheadline : .headline
            let mainSpacing: CGFloat = compactHeight ? 14 : 22
            let playButtonSize: CGFloat = compactHeight ? 72 : 80
            let waveBaseSize: CGFloat = compactHeight ? 72 : 80
            let waveFrameSize: CGFloat = compactHeight ? 110 : 122

            ZStack {
                Image("StudioBackground").resizable().scaledToFill()
                    .frame(width: geo.size.width, height: geo.size.height + 120).clipped().ignoresSafeArea()
                LinearGradient(colors: [.black.opacity(0.35), Color(red: 0.05, green: 0.05, blue: 0.07)], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: mainSpacing) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("ICECAST RADIO").font(.system(size: headerSize, weight: .black, design: .rounded)).tracking(1)
                                Text("LIVE INTERNET RADIO").font(.system(size: subtitleSize, weight: .semibold)).tracking(1.6).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { settings = true } label: {
                                Image(systemName: "gearshape")
                                    .font(.title3)
                                    .frame(width: compactHeight ? 40 : 44, height: compactHeight ? 40 : 44)
                                    .background(.white.opacity(0.09), in: Circle())
                            }
                            .accessibilityLabel("Nastavení")
                        }
                        HStack(spacing: 7) {
                            Circle().fill(radio.online ? Color.green : Color.gray).frame(width: 7, height: 7)
                            Text(radio.online ? "ON AIR" : (radio.config.stream.isEmpty ? "NASTAV STREAM" : (radio.config.status.isEmpty ? "BEZ METADAT" : "SERVER NEDOSTUPNÝ")))
                                .font(.system(size: 11, weight: .bold))
                                .tracking(1.5)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.black.opacity(0.35), in: Capsule())

                        Group {
                            if let cover = radio.cover { Image(uiImage: cover).resizable() }
                            else { Image("StationCover").resizable() }
                        }
                        .scaledToFill()
                        .frame(width: coverSize, height: coverSize)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.1)))
                        .shadow(color: .black.opacity(0.6), radius: 22, y: 12)
                        .accessibilityHidden(true)

                        VStack(spacing: compactHeight ? 5 : 7) {
                            Text("PRÁVĚ HRAJE")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(2.4)
                                .foregroundStyle(accent.opacity(0.95))
                            Text(radio.track?.song ?? "Živé vysílání")
                                .font(songFont)
                                .multilineTextAlignment(.center)
                                .lineLimit(3)
                                .minimumScaleFactor(0.8)
                            Text(radio.track?.artist ?? "Icecast Radio")
                                .font(artistFont)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity)

                        VStack(spacing: 8) {
                            ZStack {
                                if radio.playing && !reduceMotion {
                                    TimelineView(.animation(minimumInterval: 1.0 / 24)) { ctx in
                                        let time = ctx.date.timeIntervalSinceReferenceDate
                                        ZStack {
                                            ForEach(0..<3) { i in
                                                let phase = (time * 0.6 + Double(i) / 3).truncatingRemainder(dividingBy: 1)
                                                Circle()
                                                    .stroke(accent.opacity((1 - phase) * 0.6), lineWidth: 1.5)
                                                    .frame(width: waveBaseSize + phase * 39, height: waveBaseSize + phase * 39)
                                            }
                                        }
                                    }
                                    .frame(width: waveFrameSize, height: waveFrameSize)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                                }
                                Button { radio.toggle() } label: {
                                    ZStack {
                                        Circle().fill(accent).frame(width: playButtonSize, height: playButtonSize).shadow(color: accent.opacity(0.4), radius: 15)
                                        if radio.requested && !radio.playing { ProgressView().tint(.white).scaleEffect(1.3) }
                                        else {
                                            Image(systemName: radio.playing ? "pause.fill" : "play.fill")
                                                .font(.system(size: compactHeight ? 27 : 30, weight: .bold))
                                                .offset(x: radio.playing ? 0 : 2)
                                        }
                                    }
                                }
                                .accessibilityLabel(radio.requested ? "Zastavit rádio" : "Přehrát rádio")
                            }
                            .frame(height: compactHeight ? 96 : 110)
                            Text(radio.playing ? "PŘEHRÁVÁ SE" : radio.requested ? "PŘIPOJUJI…" : "KLEPNI PRO POSLECH")
                                .font(.system(size: 10, weight: .semibold))
                                .tracking(1.3)
                                .foregroundStyle(.secondary)
                            if let message = radio.message {
                                Text(message).font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                            }
                        }

                        HStack(spacing: 12) {
                            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                            SystemVolume().frame(height: 34).accessibilityLabel("Hlasitost")
                            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                            RoutePicker().frame(width: 44, height: 44).accessibilityLabel("AirPlay")
                        }
                        .padding(.horizontal, 4)

                        Button { history = true } label: {
                            Label("Historie", systemImage: "clock.arrow.circlepath")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(PanelButton())

                        Text("INTERNET RADIO")
                            .font(.system(size: 10, weight: .medium))
                            .tracking(2.2)
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                    .padding(.horizontal, compactHeight ? 18 : 23)
                    .padding(.top, max(geo.safeAreaInsets.top, compactHeight ? 8 : 12))
                    .padding(.bottom, max(geo.safeAreaInsets.bottom, 18))
                    .frame(maxWidth: 520)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: geo.size.height)
                }
                .scrollIndicators(.hidden)
            }
        }
        .foregroundStyle(.white)
        .task { radio.startPolling() }
        .sheet(isPresented: $settings) { SettingsView(radio: radio, draft: radio.config) }
        .sheet(isPresented: $history) { HistoryView(radio: radio) }
    }
}

struct PanelButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.semibold)).padding(.vertical, 15)
            .background(.white.opacity(configuration.isPressed ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 15))
    }
}
struct SystemVolume: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: .zero); v.showsRouteButton = false; v.tintColor = UIColor(accent); return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView(); v.tintColor = .white; v.activeTintColor = UIColor(accent); return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
struct SettingsView: View {
    @ObservedObject var radio: RadioModel
    @State var draft: StationConfig
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                Section("Stream a metadata") {
                    field("Adresa streamu", text: $draft.stream)
                    field("Icecast JSON nebo vlastní API", text: $draft.status)
                }
                Section("Volitelné služby") {
                    field("iTunes proxy", text: $draft.artwork)
                }
                Section {
                    Button("Vymazat adresy") { draft = StationConfig() }
                } footer: {
                    Text("Používej HTTPS s důvěryhodným certifikátem. Metadata a iTunes proxy jsou volitelné. Adresy se ukládají do zařízení; nepřidávej hesla ani tokeny. Uložení zastaví aktuální stream.")
                }
                if !draft.valid && draft != StationConfig() { Text("Zadej platné HTTPS adresy bez přihlašovacích údajů a parametrů.").foregroundStyle(.orange) }
            }.navigationTitle("Nastavení")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Zrušit") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Uložit") { radio.apply(draft); dismiss() }.disabled(!draft.valid && draft != StationConfig()) }
                }
        }.preferredColorScheme(.dark)
    }
    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("https://…", text: text).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().font(.footnote)
        }.padding(.vertical, 4)
    }
}
struct HistoryView: View {
    @ObservedObject var radio: RadioModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                if radio.history.isEmpty { Text("Zatím žádné předchozí skladby. Historie se vytváří během používání aplikace.").foregroundStyle(.secondary) }
                ForEach(radio.history) { t in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(t.song).font(.headline)
                        Text(t.artist).foregroundStyle(.secondary)
                        Text(t.time, style: .time).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }.navigationTitle("Historie skladeb").toolbar { ToolbarItem(placement: .confirmationAction) { Button("Hotovo") { dismiss() } } }
        }.preferredColorScheme(.dark)
    }
}
