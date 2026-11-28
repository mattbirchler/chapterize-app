//
//  ToolbarOverflowPriority.swift
//  ChapterPod
//
//  Which toolbar items stay on screen longest when the bar runs out of room.
//  On iPhone Duo's outer display the toolbar is a short vertical bar, and the
//  default overflow order is simply bottom to top, which would push Export
//  out first. `visibilityPriority` only exists from iOS 27 / macOS 26.1 and a
//  toolbar modifier can't sit inside an inline `if #available`, so it is
//  wrapped once here; older systems keep the default order.
//

import SwiftUI

enum ToolbarOverflowPriority {
    /// Stays visible longest: the action the screen exists for.
    case high
    /// First into the overflow menu: occasional actions.
    case low
}

extension ToolbarContent {
    @ToolbarContentBuilder
    func overflowPriority(_ priority: ToolbarOverflowPriority) -> some ToolbarContent {
        if #available(iOS 27.0, macOS 26.1, *) {
            switch priority {
            case .high: self.visibilityPriority(.high)
            case .low: self.visibilityPriority(.low)
            }
        } else {
            self
        }
    }
}
