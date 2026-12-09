//
//  AppTab.swift
//  WeightApp
//
//  The app's top-level tab bar, as a type rather than a bare index.
//
//  Replaces the raw `Int` selection ContentView used when there were three tabs. That
//  version paired the index with hardcoded `["Progress", "Lift", "More"][newTab]`
//  lookups for the Sentry breadcrumb and the Amplitude event — which would trap out of
//  bounds the moment a fourth tab existed. Keeping the title and icon on the case makes
//  that class of bug unrepresentable, and makes the compiler find every call site if
//  the set of tabs ever changes again.
//

import Foundation

enum AppTab: Int, CaseIterable, Hashable {
    case strength = 0
    case session = 1
    case lift = 2
    case analytics = 3
    case more = 4

    /// The 3D muscle map. Raw value 5 rather than slotting in at 3 so no existing case shifts —
    /// these values are not persisted anywhere today, but a silent renumbering is the kind of thing
    /// that becomes a bug the moment one of them is.
    ///
    /// NOT IN THE TAB BAR ALONGSIDE ANALYTICS — it replaces it. See `BodyTabView`'s header.
    case body = 5

    /// The value reported to Sentry and Amplitude — NOT the tab bar label any more.
    ///
    /// AN ANALYTICS IDENTITY, SO IT DOES NOT MOVE. Changing one of these renames the tab in
    /// analytics and splits its history at the release boundary. `.body` is displayed as "Body Map"
    /// and still reports "Body" for exactly that reason; see `label`.
    var analyticsName: String {
        switch self {
        case .strength: return "Strength"
        case .session: return "Session"
        case .lift: return "Lift"
        case .analytics: return "Analytics"
        case .more: return "More"
        case .body: return "Body"
        }
    }

    /// What the tab bar shows.
    ///
    /// SPLIT FROM `analyticsName` so a tab can be renamed without breaking its history. Every case
    /// but one returns the same string; Body reads "Body Map", which says what the tab contains —
    /// the figure is a map of the body, and "Body" alone had been read as a body-measurements tab.
    /// It is also a character shorter than "Analytics", the tab it replaces, so the bar is unchanged
    /// in width.
    var label: String {
        switch self {
        case .body: return "Body Map"
        default:    return analyticsName
        }
    }

    /// Where a tab's icon comes from.
    ///
    /// NEEDED BECAUSE ONE TAB IS NOT AN SF SYMBOL. Body uses the app's own anatomical figure from
    /// the asset catalogue, and `Label(_:systemImage:)` cannot render that — so the kind has to
    /// travel with the name rather than being inferred at the call site.
    enum Icon {
        case system(String)
        case asset(String)
    }

    var icon: Icon {
        switch self {
        case .strength: return .system("bolt.fill")
        case .session: return .system("sparkles")
        case .lift: return .system("plus.circle")
        case .analytics: return .system("chart.line.uptrend.xyaxis")
        case .more: return .system("arrow.forward.square")
        // THE FIGURE ITSELF, not `figure.stand`. The tab renders this exact mesh, and the asset is
        // a silhouette of it — so the icon is a miniature of the destination rather than a generic
        // stand-in for one. Template-rendered in the catalogue, which is what lets the tab bar tint
        // it selected and unselected exactly as it does an SF Symbol.
        case .body: return .asset("BullFigureIcon")
        }
    }

    /// The SF Symbol name, or nil for a tab whose icon is an asset. Kept for the handful of places
    /// outside the tab bar that borrow a tab's glyph.
    var systemImage: String? {
        if case .system(let name) = icon { return name }
        return nil
    }
}
