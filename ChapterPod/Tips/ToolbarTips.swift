//
//  ToolbarTips.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/3/26.
//

import TipKit

/// Anchored on the Chapters menu. Kept under its original name; the text
/// changed when the toolbar became menus, and the tip shows again with it.
struct ImportFromTextTip: Tip {
    var id: String { "ChaptersMenuTip" }

    var title: Text {
        Text("Chapters")
    }

    var message: Text? {
        Text("Generate chapters from the transcript, paste timestamps from show notes, or copy the list as text.")
    }

    var image: Image? {
        Image(systemName: "list.bullet")
    }
}

/// Anchored on the Transcript menu.
struct GenerateSubtitlesTip: Tip {
    var id: String { "TranscriptMenuTip" }

    var title: Text {
        Text("Transcript")
    }

    var message: Text? {
        Text("Make a transcript on this device, import an SRT or VTT file, or save the transcript as one.")
    }

    var image: Image? {
        Image(systemName: "captions.bubble")
    }
}

struct ExportTip: Tip {
    var title: Text {
        Text("Export")
    }

    var message: Text? {
        Text("Save your MP3 with embedded chapter markers.")
    }

    var image: Image? {
        Image(systemName: "square.and.arrow.up")
    }
}
