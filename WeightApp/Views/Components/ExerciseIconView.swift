//
//  ExerciseIconView.swift
//  WeightApp
//
//  Created by Claude on 2/6/26.
//

import SwiftUI

struct ExerciseIconView: View {
    let exercise: Exercise
    var size: CGFloat = 72

    var body: some View {
        exerciseIconContent
            .frame(width: size, height: size)
    }

    @ViewBuilder
    private var exerciseIconContent: some View {
        let icon = exercise.icon

        if icon.starts(with: "figure.") {
            // SF Symbol
            Image(systemName: icon)
                .font(.system(size: size * 0.8))
        } else if icon == "OverheadPressIcon" {
            // Custom asset with scale adjustment
            Image(icon)
                .resizable()
                .scaledToFit()
                .scaleEffect(1.2)
        } else {
            // Other custom assets (BenchPressIcon, PullUpIcon, etc.)
            Image(icon)
                .resizable()
                .scaledToFit()
        }
    }
}

extension Image {
    /// An exercise's glyph from its stored `icon` string, the same rule as `ExerciseIconView`:
    /// built-ins name an asset, custom lifts may name an SF Symbol ("figure.…").
    ///
    /// For the session surfaces, which drew `Image(icon)` when they only ever showed the five
    /// tier lifts. An All Lifts session can hold any lift, and an asset lookup on a symbol name
    /// draws nothing.
    init(exerciseIcon icon: String) {
        if icon.starts(with: "figure.") {
            self.init(systemName: icon)
        } else {
            self.init(icon)
        }
    }
}
