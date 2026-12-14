//
//  PremiumMembership.swift
//  WeightApp
//
//  What a subscriber sees at the top of the More tab, and the page it opens.
//
//  THE CARD IS `MorePremiumCard(style: .member)`, not a type of its own — it shares the free
//  card's bull and every dimension. This file is the page that card opens.
//
//  THE PAGE LISTS THE SAME SIX FEATURES THE PAYWALL SELLS, in the same order with the same promises
//  (see `BMPremiumStackList`). A subscriber who reads it should recognise exactly what they bought.
//  When that list changes, change both.
//

import SwiftUI

/// When a premium membership began: the earliest premium grant's start. Nil when there is no
/// grant to read — the staging Premium override, or records not yet synced — and the UI then
/// simply leaves the line out rather than showing a placeholder.
func premiumMemberSince(_ grants: [EntitlementGrant]) -> Date? {
    grants
        .filter { $0.entitlementName.hasPrefix("com.weightapp.premium") }
        .map(\.startUtc)
        .min()
}

// MARK: - Page

/// Everything premium includes, for someone who already has it.
///
/// A RECEIPT, NOT A PITCH. Every row is ticked; nothing on the page asks for anything — not even
/// subscription management, which lives in iOS Settings and has no business at the foot of a page
/// about what you have.
struct PremiumMembershipView: View {
    let memberSince: Date?

    private static let gold = Color.appAccent

    private struct Feature: Identifiable {
        let name: String
        let desc: String
        let glyph: Glyph
        /// The feature's own colour — its tile, border and glyph.
        let tint: Color
        var id: String { name }
    }

    private enum Glyph {
        case symbol(String)
        case asset(String)
        /// Four bars, longest to shortest, green to red: the lagging lift is the short red one.
        case balanceBars
        /// A small grid of set-effort tiles, in the app's effort colours.
        case effortGrid
    }

    /// Same six, same order, same promises as the paywall's list — see the file header.
    ///
    /// EACH IN ITS OWN COLOUR, taken from where the feature lives in the app rather than chosen
    /// for variety: teal is the Body Map's gap colour, green is progress, the effort grid and the
    /// balance bars use the set-effort palette they are drawn from. Gold stays for the ticks, which
    /// are the one thing every row shares.
    private let features: [Feature] = [
        Feature(name: "Smart Sessions",
                desc: "Every session built for you, with the reason why.",
                glyph: .symbol("dumbbell.fill"), tint: .appAccent),
        Feature(name: "Body Map",
                desc: "See what\u{2019}s due and where your gaps are.",
                glyph: .asset("BullFigureIcon"), tint: .setModerate),
        Feature(name: "Strength Balance",
                desc: "Find the one lift that\u{2019}s holding the others back.",
                glyph: .balanceBars, tint: .setNearMax),
        Feature(name: "Advanced Analytics",
                desc: "Watch your maxes climb, week by week.",
                glyph: .symbol("chart.line.uptrend.xyaxis"), tint: .setEasy),
        Feature(name: "Set Plan Catalog",
                desc: "Proven set schemes to break a plateau.",
                glyph: .effortGrid, tint: Self.lavender),
        Feature(name: "Progress Cards",
                desc: "Your PRs and tier in one image, ready to share.",
                glyph: .symbol("square.and.arrow.up"), tint: .setPR),
    ]

    /// `setHard` lifted for legibility on black — the same lift the paywall applies to it.
    private static let lavender = Color(red: 0xA7/255, green: 0x8B/255, blue: 0xFA/255)

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                featureList
                    .padding(.horizontal, 16)
                    .padding(.top, 26)
                    .padding(.bottom, 40)
            }
        }
        .scrollIndicators(.hidden)
        .background(Color.black.ignoresSafeArea())
        // NO TITLE. The hero says PREMIUM MEMBER directly beneath the bar; a title saying it too
        // was the same word twice in one glance. The bar stays for the back button.
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .preferredColorScheme(.dark)
    }

    // MARK: Hero

    private var hero: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                RadialGradient(
                    stops: [
                        .init(color: Self.gold.opacity(0.32), location: 0),
                        .init(color: Self.gold.opacity(0.08), location: 0.5),
                        .init(color: .clear, location: 1),
                    ],
                    center: UnitPoint(x: 0.5, y: 0.45),
                    startRadius: 0,
                    endRadius: 200
                )

                Image("BullGoldBust")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 210)
                    .accessibilityHidden(true)

                // Fades the torso into the page, so the figure rises out of it rather than
                // ending in a hard horizontal cut.
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                    .frame(height: 80)
            }
            .frame(height: 230)

            HStack(spacing: 5) {
                Image(systemName: "crown.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("PREMIUM MEMBER")
                    .font(.system(size: 11, weight: .heavy))
                    .tracking(1.6)
            }
            .foregroundStyle(Self.gold)

            Text("EVERYTHING UNLOCKED")
                .font(.bebasNeue(size: 40))
                .foregroundStyle(.white)
                .padding(.top, 6)

            if let memberSince {
                Text("Member since \(memberSince.formatted(.dateTime.month(.wide).year()))")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.5))
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Features

    private var featureList: some View {
        VStack(spacing: 0) {
            ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                if index > 0 {
                    Rectangle()
                        .fill(Self.gold.opacity(0.08))
                        .frame(height: 1)
                        .padding(.leading, 64)
                }
                row(feature)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(
            LinearGradient(
                colors: [Self.gold.opacity(0.07), Color(white: 0.07)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Self.gold.opacity(0.22), lineWidth: 1)
        )
    }

    private func row(_ feature: Feature) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(feature.tint.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(feature.tint.opacity(0.35), lineWidth: 1)
                    )
                glyph(feature.glyph, tint: feature.tint)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(feature.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text(feature.desc)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            // EVERY ROW TICKED. On the paywall these rows are promises; here each one is a thing
            // already yours, and the tick is what says the difference.
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(Self.gold)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(feature.name), included. \(feature.desc)")
    }

    @ViewBuilder
    private func glyph(_ glyph: Glyph, tint: Color) -> some View {
        switch glyph {
        case .symbol(let name):
            Image(systemName: name)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
        case .asset(let name):
            // Tall and narrow, so it gets a larger box to read at the same weight as the symbols.
            Image(name)
                .resizable()
                .scaledToFit()
                .frame(width: 26, height: 26)
                .foregroundStyle(tint)
        case .balanceBars:
            VStack(alignment: .leading, spacing: 2.5) {
                bar(24, .setEasy)
                bar(18, .setModerate)
                bar(12, .appAccent)
                bar(6, .setNearMax)
            }
            .frame(width: 24, alignment: .leading)
        case .effortGrid:
            VStack(spacing: 2.5) {
                HStack(spacing: 2.5) {
                    tile(.setModerate); tile(Self.lavender); tile(.setPR)
                }
                HStack(spacing: 2.5) {
                    tile(Self.lavender); tile(.setModerate); tile(.setEasy)
                }
            }
        }
    }

    private func bar(_ width: CGFloat, _ color: Color) -> some View {
        Capsule().fill(color).frame(width: width, height: 4)
    }

    private func tile(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
    }
}
