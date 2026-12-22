//
//  NotificationRouter.swift
//  WeightApp
//
//  Carries a "where should we land" request from `AppDelegate` into the SwiftUI view
//  tree. `AppDelegate` receives notification taps but has no reference to the view
//  hierarchy, so it publishes a destination here and `ContentView` consumes it.
//
//  Same shape as `TutorialPresenter`, which exists for the same reason.
//

import SwiftUI
import Combine

final class NotificationRouter: ObservableObject {
    static let shared = NotificationRouter()

    /// Equatable so `ContentView` can observe it with `onChange(of:)`.
    enum Destination: Equatable {
        case liftTab
    }

    /// Set by the notification tap handler, cleared by whoever acts on it.
    @Published var pendingDestination: Destination?

    private init() {}

    /// Where a tapped BACKEND push lands.
    ///
    /// READ FROM THE PAYLOAD, NOT ASSUMED, so a push can choose its own landing later. The backend
    /// would add a top-level `destination` string beside `aps` (it sends none today); a new value
    /// becomes a new `Destination` case here, handled where `.liftTab` is (`ContentView`, and the
    /// post-onboarding paywall note in `WeightAppApp`).
    ///
    /// Missing or unknown → the Lift tab. That is right for the tier nudge ("log one set per
    /// lift"), and it means a build too old to know a future value still lands somewhere sensible.
    static func destination(forRemotePayload userInfo: [AnyHashable: Any]) -> Destination {
        switch userInfo["destination"] as? String {
        case "lift": return .liftTab
        default: return .liftTab
        }
    }
}
