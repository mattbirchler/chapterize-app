//
//  AppMode.swift
//  ChapterPod
//

import Foundation

/// Top-level app sections: Studio is the editor (the default), Dashboard is
/// the shows overview.
enum AppMode: String, CaseIterable, Identifiable {
    case studio
    case dashboard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .studio: return "Studio"
        case .dashboard: return "Shows"
        }
    }

    /// SF Symbol shown in the sidebar mode switcher.
    var icon: String {
        switch self {
        case .studio: return "waveform"
        case .dashboard: return "airpods.max"
        }
    }
}
