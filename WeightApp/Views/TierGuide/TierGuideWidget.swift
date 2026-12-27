//
//  TierGuideWidget.swift
//  WeightApp
//
//  TIER GUIDE EXPERIMENT — see `TierGuideExperiment` (APIConfig.swift).
//
//  The Lift-tab widget that keeps the current Tier Guide video one tap away until the
//  starting tier unlocks. Sits in the session rail's slot at the top of the tab, at the
//  rail's size and in its visual language (`SessionNavigator`), and is hidden while a smart
//  session is live — the rail owns that slot then.
//
//  THE THUMBNAIL IS THE CARD'S VIDEO, SHRUNK. It shares the `matchedGeometryEffect` id with
//  `TierGuideVideoPanel`, but only claims it while no card is up (`cardShowing == false`). So
//  in the transaction that removes a card, the id hands over from the panel to this
//  thumbnail and the poster flies down into the widget; reopening flies it back out. That
//  association — "the video I just saw lives here" — is the point of the widget.
//

import SwiftUI

struct TierGuideWidget: View {
    let loggedCount: Int
    let namespace: Namespace.ID
    /// True while a Tier Guide card is on screen; the thumbnail yields the geometry id then.
    let cardShowing: Bool
    let onTap: () -> Void

    @AppStorage(TierGuideWatchStore.key) private var watchedRaw = ""

    private var clip: TierGuideClip { .forLoggedCount(loggedCount) }
    private var watched: Bool { TierGuideWatchStore.contains(clip, in: watchedRaw) }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                thumbnail

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("UNLOCK YOUR STARTING TIER")
                            .font(.system(size: 8, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(.white.opacity(0.55))
                        pips
                    }
                    HStack(spacing: 8) {
                        Text(clip.title)
                            .font(.bebasNeue(size: 19))
                            .foregroundStyle(.white)
                        Text("\(loggedCount) OF 5")
                            .font(.system(size: 9, weight: .bold))
                            .tracking(1)
                            .foregroundStyle(Color.appAccent)
                    }
                }

                Spacer(minLength: 4)

                playButton
            }
            .padding(.leading, 8)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
            .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 14))
            .overlay(
                RoundedRectangle(cornerRadius: 14)
                    .strokeBorder(Color.appAccent.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play guide video, \(loggedCount) of 5 lifts logged")
    }

    /// The bull on its gold glow — the same poster the card's video panel shows.
    private var thumbnail: some View {
        ZStack {
            Color.black
            RadialGradient(colors: [Color.appAccent.opacity(0.45), .clear],
                           center: .init(x: 0.5, y: 0.42), startRadius: 1, endRadius: 30)
            Image("BullGoldBust")
                .resizable()
                .scaledToFit()
                .padding(4)
                .offset(y: 2)
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.appAccent.opacity(0.25), lineWidth: 1))
        .matchedGeometryEffect(id: cardShowing ? "tierGuideVideo.parked" : TierGuideGeometry.videoId,
                               in: namespace)
    }

    private var pips: some View {
        HStack(spacing: 3) {
            ForEach(0..<5, id: \.self) { i in
                Circle()
                    .fill(i < loggedCount ? Color.appAccent : Color.white.opacity(0.22))
                    .frame(width: 5, height: 5)
            }
        }
    }

    /// Loud until this step's clip has been played, then a quieter outline.
    private var playButton: some View {
        ZStack {
            Circle()
                .fill(watched ? Color.clear : Color.appAccent)
                .overlay(Circle().strokeBorder(Color.appAccent, lineWidth: watched ? 1.5 : 0))
                .frame(width: 40, height: 40)
            Image(systemName: "play.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(watched ? Color.appAccent : .black)
                .offset(x: 1.5)
        }
    }
}
