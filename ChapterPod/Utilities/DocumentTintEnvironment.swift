//
//  DocumentTintEnvironment.swift
//  ChapterPod
//

import SwiftUI

extension EnvironmentValues {
    /// The resolved artwork tint for the current document. Defaults to the
    /// accent color so views outside the editor (or episodes without artwork)
    /// keep the standard appearance.
    @Entry var documentTint: Color = .accentColor
}
