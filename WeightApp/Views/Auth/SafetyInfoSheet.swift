//
//  SafetyInfoSheet.swift
//  WeightApp
//
//  The safety disclosure, as a sheet reachable from the sign-up screen.
//
//  WAS A GATE, IS NOW A REFERENCE. This content shipped as `SafetyDisclaimerView` — a full screen
//  between the welcome screen and sign-up that everyone had to dismiss before they could make an
//  account. It now opens from "Safety info" in the legal line under the sign-up form, and nobody
//  has to open it at all.
//
//  THE RISK STATEMENT LIVES HERE. `AuthView`'s legal line acknowledges it BY REFERENCE — "and
//  acknowledge the Safety info" — so this sheet is what that reference points at. If the sentence
//  is not here it is nowhere in the app.
//
//  Phrased as a statement rather than the old "By continuing, you acknowledge…": nothing is
//  continued from a sheet that only closes, and a conditional reads as a gate.
//
//  NO FADE-IN. The old screen staggered its title, then each row, then the footer over about
//  0.9s, which reads as ceremony on a screen you were made to sit through. A sheet is already an
//  entrance; everything here is on screen in the first frame.
//

import SwiftUI

struct SafetyInfoSheet: View {
    @Environment(\.dismiss) private var dismiss

    /// Unchanged from the screen this replaces — same four points, same wording, same order.
    private let safetyPoints: [(icon: String, label: String, description: String)] = [
        ("shield.checkered", "Consult Your Doctor",
         "This app is not a substitute for professional medical advice. Consult a physician before starting or modifying any exercise program."),
        ("figure.strengthtraining.traditional", "Know Your Limits",
         "You are solely responsible for selecting appropriate weights and exercises. Stop immediately if you experience pain or discomfort."),
        ("exclamationmark.triangle", "Risk of Injury",
         "Weightlifting carries inherent risk of injury. Always use proper form, appropriate equipment, and a spotter when needed."),
        ("info.circle", "Not Professional Guidance",
         "Suggestions and calculations provided by this app are estimates only and do not replace qualified coaching or training.")
    ]

    /// Puts "Got it" where the welcome screen's "Get Started" sits.
    ///
    /// MEASURED FROM THAT SCREEN, not guessed. `WelcomeViewV2` places its button at 742 on an
    /// 874pt canvas that ignores the safe area, so its lower edge is 92pt above the bottom of the
    /// screen. This view lives inside the sheet's safe area, which on a home-indicator phone
    /// takes up 34 of those 92 — leaving 58 to pad.
    ///
    /// Both buttons are otherwise identical already: 40 tall, corner radius 10, gold, and inset
    /// 32 each side, which on a 402pt screen is the same 338 wide.
    private static let buttonBottomInset: CGFloat = 58

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(white: 0.12), Color.black],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            // THE BUTTON IS PINNED, THE CONTENT SCROLLS. Both were inside the scroll view when
            // this was converted from a full screen, so the button rode the end of the content
            // and sat directly under the last row — well up the sheet, since four rows do not
            // fill it. Only the part that can overflow belongs in the `ScrollView`.
            VStack(spacing: 0) {
                ScrollView {
                    VStack(spacing: 0) {
                        Text("Your Safety Comes First")
                            .font(.bebasNeue(size: 34))
                            .foregroundStyle(.white)
                            .padding(.top, 28)

                        Spacer().frame(height: 36)

                        VStack(spacing: 24) {
                            ForEach(Array(safetyPoints.enumerated()), id: \.offset) { _, point in
                                SafetyPointRow(
                                    icon: point.icon,
                                    label: point.label,
                                    description: point.description
                                )
                            }
                        }
                        .padding(.horizontal, 32)

                        Spacer().frame(height: 24)
                    }
                }

                // Outside the scroll view deliberately: this is the sentence the sign-up screen
                // points at, so it should not be something a reader can fail to scroll to.
                Text("You use this app at your own risk.")
                    .font(.inter(size: 12))
                    .foregroundStyle(.white.opacity(0.62))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 40)
                    .padding(.bottom, 20)

                // CLOSES THE SHEET AND NOTHING ELSE. It is not a consent button — whatever they
                // typed on the sign-up form is still there when they land back on it, and not
                // opening this at all is a perfectly good way to use the app.
                Button {
                    dismiss()
                } label: {
                    Text("Got it")
                        .font(.interSemiBold(size: 14))
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Color.appAccent)
                        .foregroundStyle(.black)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(.horizontal, 32)
                .padding(.bottom, Self.buttonBottomInset)
            }
        }
    }
}

// MARK: - Safety Point Row

private struct SafetyPointRow: View {
    let icon: String
    let label: String
    let description: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(Color.appAccent)
                .frame(width: 32, alignment: .center)

            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                    .font(.interSemiBold(size: 15))
                    .foregroundStyle(.white)

                Text(description)
                    .font(.inter(size: 14))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
    }
}
