//
//  ClipboardManager.swift
//  ChapterPod
//
//  Ported from the Podcast Dashboard project.
//

import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum ClipboardManager {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
