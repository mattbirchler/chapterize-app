//
//  ChapterizeShortcuts.swift
//  ChapterPod
//
//  App Shortcuts are the intents Siri and Spotlight offer with no setup, so
//  they are the two things a podcaster is most likely to ask for out loud
//  mid-edit: dropping a chapter at the playhead, and grabbing the chapter
//  list for show notes.
//

import AppIntents

struct ChapterizeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddChapterIntent(),
            phrases: [
                "Add a chapter in \(.applicationName)",
                "Add a chapter with \(.applicationName)",
                "Mark a chapter in \(.applicationName)"
            ],
            shortTitle: "Add Chapter",
            systemImageName: "bookmark.fill"
        )
        AppShortcut(
            intent: GetChaptersAsTextIntent(),
            phrases: [
                "Get chapters from \(.applicationName)",
                "Copy chapters from \(.applicationName)",
                "Get \(.applicationName) chapters"
            ],
            shortTitle: "Get Chapters as Text",
            systemImageName: "text.alignleft"
        )
    }

    static let shortcutTileColor: ShortcutTileColor = .blue
}
