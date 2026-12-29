//
//  TierGuideVideoPanel.swift
//  WeightApp
//
//  TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift).
//
//  The video area at the top of every Tier Guide card. Square, inline, no system controls:
//  a bull poster with one very large play button until tapped, then the clip itself with a
//  thin progress bar. Tap to pause/resume; a replay button at the end.
//
//  Inline rather than fullscreen on purpose. The card's checklist and CTA are what the video
//  is about, and a fullscreen player would hide exactly those while it talks about them.
//
//  The whole panel carries the shared `matchedGeometryEffect` id, so when the card goes away
//  the poster flies into the Lift-tab widget's thumbnail (and back out of it on reopen). See
//  `TierGuideWidget`.
//

import AVFoundation
import Observation
import SwiftUI
import UIKit

// MARK: - Shared geometry id

enum TierGuideGeometry {
    static let videoId = "tierGuideVideo"
}

// MARK: - Panel

struct TierGuideVideoPanel: View {
    let clip: TierGuideClip
    let surface: TierGuideSurface
    let namespace: Namespace.ID
    /// Owned by the CARD, not the panel, so the card's exit event can report how much of the
    /// clip was watched in this showing.
    let controller: TierGuidePlayerController
    /// Amber normally; the tier colour on the unlock card.
    var accent: Color = .appAccent
    /// Clip time while playing, nil otherwise (idle, paused, ended).
    var onPlaybackTime: ((Double?) -> Void)? = nil

    @AppStorage(TierGuideWatchStore.key) private var watchedRaw = ""
    @State private var pulse = false

    var body: some View {
        ZStack {
            poster
                .opacity(controller.phase == .idle ? 1 : 0)

            if controller.phase != .idle {
                TierGuidePlayerLayerView(player: controller.player)
                    .transition(.opacity)
                    .contentShape(Rectangle())
                    .onTapGesture { controller.togglePause() }
            }

            centerControl
        }
        .aspectRatio(1, contentMode: .fit)
        .overlay(alignment: .bottom) { progressBar }
        .overlay(alignment: .bottomTrailing) { durationChip }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(accent.opacity(0.25), lineWidth: 1)
        )
        .matchedGeometryEffect(id: TierGuideGeometry.videoId, in: namespace)
        .task(id: clip) {
            controller.load(clip: clip)
            await controller.loadDuration()
        }
        .onAppear { pulse = true }
        .onDisappear { controller.teardown() }
        .onChange(of: controller.currentTime) { _, t in
            onPlaybackTime?(controller.phase == .playing ? t : nil)
        }
        .onChange(of: controller.phase) { _, phase in
            if phase != .playing { onPlaybackTime?(nil) }
        }
    }

    // MARK: Poster

    /// The More-tab bull bust on the same gold glow `PremiumMembership` uses. A still poster,
    /// not a frame of the clip, so it reads the same whether or not the media is bundled.
    private var poster: some View {
        ZStack {
            Color.black
            RadialGradient(
                colors: [accent.opacity(0.45), accent.opacity(0.08), .clear],
                center: .init(x: 0.5, y: 0.42),
                startRadius: 4,
                endRadius: 190
            )
            Image("BullGoldBust")
                .resizable()
                .scaledToFit()
                .padding(.horizontal, 26)
                .padding(.top, 18)
                .offset(y: 10)
        }
    }

    // MARK: Controls

    @ViewBuilder
    private var centerControl: some View {
        switch controller.phase {
        case .idle:
            Button(action: start) {
                ZStack {
                    // A soft ring that breathes outward while nothing has been played.
                    Circle()
                        .stroke(accent.opacity(0.6), lineWidth: 2.5)
                        .frame(width: 88, height: 88)
                        .scaleEffect(pulse ? 1.28 : 1.0)
                        .opacity(pulse ? 0 : 0.9)
                        .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: pulse)

                    // Near-opaque dark disc plus a drop shadow, so the amber button separates
                    // from the gold bull behind it instead of sitting tone-on-tone.
                    Circle()
                        .fill(Color.black.opacity(0.82))
                        .frame(width: 88, height: 88)
                        .overlay(Circle().strokeBorder(accent, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.6), radius: 14, y: 4)

                    Image(systemName: "play.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(accent)
                        .offset(x: 4)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play video")

        case .paused:
            controlGlyph("play.fill")
                .allowsHitTesting(false)

        case .ended:
            Button { controller.replay() } label: {
                controlGlyph("arrow.counterclockwise")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Replay video")

        case .playing:
            EmptyView()
        }
    }

    private func controlGlyph(_ systemName: String) -> some View {
        Circle()
            .fill(Color.black.opacity(0.55))
            .frame(width: 56, height: 56)
            .overlay(
                Image(systemName: systemName)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(accent)
            )
    }

    @ViewBuilder
    private var progressBar: some View {
        if controller.phase != .idle {
            GeometryReader { geo in
                Rectangle()
                    .fill(accent)
                    .frame(width: geo.size.width * controller.progress, height: 3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white.opacity(0.12))
            }
            .frame(height: 3)
        }
    }

    @ViewBuilder
    private var durationChip: some View {
        if controller.phase == .idle {
            if controller.mediaMissing {
                chip("Video soon")
            } else if controller.duration > 0 {
                chip(Self.format(controller.duration))
            }
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(.white.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.6), in: Capsule())
            .padding(10)
    }

    // MARK: Actions

    private func start() {
        watchedRaw = TierGuideWatchStore.adding(clip, to: watchedRaw)
        AmplitudeService.shared.track(.tierGuideVideoStarted(clip: clip.rawValue, surface: surface.rawValue))
        // Nothing to play yet (placeholder not bundled): still counts as watched, so the CTA
        // lights and nobody is stuck behind a button that does nothing.
        guard !controller.mediaMissing else { return }
        // Stop any Strength Insight audio so it doesn't talk over the video.
        AudioPlayerManager.shared.stop()
        withAnimation(.easeOut(duration: 0.2)) {
            controller.play()
        }
    }

    static func format(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

// MARK: - Player controller

@Observable
final class TierGuidePlayerController {
    enum Phase { case idle, playing, paused, ended }

    private(set) var phase: Phase = .idle
    private(set) var progress: Double = 0
    /// Seconds into the clip; drives the journey card's lift highlights.
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var mediaMissing = false

    // Per-showing engagement, reset on `load`, read by the card's `Tier Guide Card Choice`.
    /// Played at all in this showing.
    private(set) var hasStarted = false
    /// Furthest point reached, in seconds — not total time, so a replay doesn't double-count.
    private(set) var maxSecondsWatched: Double = 0
    /// Reached the end at least once in this showing.
    private(set) var didComplete = false

    let player = AVPlayer()

    @ObservationIgnored private var clip: TierGuideClip?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    func load(clip: TierGuideClip) {
        guard self.clip != clip else { return }
        teardown()
        self.clip = clip
        phase = .idle
        progress = 0
        hasStarted = false
        maxSecondsWatched = 0
        didComplete = false
        guard let url = clip.bundleURL else {
            mediaMissing = true
            return
        }
        mediaMissing = false
        let item = AVPlayerItem(url: url)
        player.replaceCurrentItem(with: item)

        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main
        ) { [weak self] time in
            guard let self else { return }
            self.currentTime = time.seconds
            if self.phase == .playing { self.maxSecondsWatched = max(self.maxSecondsWatched, time.seconds) }
            guard self.duration > 0 else { return }
            self.progress = min(1, max(0, time.seconds / self.duration))
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.phase = .ended
            self.progress = 1
            self.didComplete = true
            self.maxSecondsWatched = max(self.maxSecondsWatched, self.duration)
            AmplitudeService.shared.track(.tierGuideVideoCompleted(
                clip: clip.rawValue, videoDuration: (self.duration * 10).rounded() / 10
            ))
        }
    }

    func loadDuration() async {
        guard let url = clip?.bundleURL else { return }
        if let d = try? await AVURLAsset(url: url).load(.duration), d.seconds.isFinite {
            await MainActor.run { duration = d.seconds }
        }
    }

    func play() {
        do {
            // `.playback`, so a muted ringer doesn't silence a video the user just asked for.
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("TierGuide: audio session error \(error)")
        }
        player.play()
        phase = .playing
        hasStarted = true
    }

    func togglePause() {
        switch phase {
        case .playing:
            player.pause()
            phase = .paused
        case .paused:
            play()
        default:
            break
        }
    }

    func replay() {
        player.seek(to: .zero)
        progress = 0
        currentTime = 0
        play()
    }

    func teardown() {
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player.replaceCurrentItem(with: nil)
        clip = nil
        if phase != .idle { phase = .idle }
    }
}

// MARK: - Card analytics

extension TierGuidePlayerController {
    /// `Tier Guide Card Choice` for one exit from a card, carrying this showing's video
    /// engagement. Every way out of both cards sends one: the CTA, Not yet / Undo / X, or a
    /// tap on the backdrop.
    func trackChoice(_ choice: String, clip: TierGuideClip, surface: TierGuideSurface, liftsLogged: Int) {
        AmplitudeService.shared.track(.tierGuideCardChoice(
            choice: choice, clip: clip.rawValue, surface: surface.rawValue, liftsLogged: liftsLogged,
            videoPlayed: hasStarted,
            // 0-100, of the furthest point reached; 0 when the duration never loaded.
            percentWatched: duration > 0 ? min(100, Int((maxSecondsWatched / duration * 100).rounded())) : 0,
            videoDuration: (duration * 10).rounded() / 10,
            videoCompleted: didComplete
        ))
    }
}

// MARK: - AVPlayerLayer host

/// A bare `AVPlayerLayer`: no transport controls, aspect-fill to the square panel.
struct TierGuidePlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerUIView {
        let view = PlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resizeAspectFill
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: PlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }

    final class PlayerUIView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}
