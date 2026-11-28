//
//  EditorArrangement.swift
//  ChapterPod
//
//  The editor's scrolling content over its fixed controls (add row, player).
//  On iOS 27.1 this is an ArrangementView, so when iPhone Duo is part folded
//  with the fold running across the editor, the list takes the half above the
//  fold and the controls the half below instead of the fold cutting through
//  the list. Flat, the controls keep their natural height and it lays out
//  exactly like the VStack every other system gets.
//

import SwiftUI

struct EditorArrangement<Content: View, Controls: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var controls: Controls

    var body: some View {
        #if os(iOS)
        if #available(iOS 27.1, *) {
            ArrangementView {
                content
            } secondary: {
                controls
                    .splitArrangementFixedLayoutSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
            }
            // Vertical only: beside the list is the controls column's job, and
            // that is decided by the window's shape, not by the fold.
            .arrangementViewStyle(.split.axes(.vertical))
        } else {
            stack
        }
        #else
        stack
        #endif
    }

    private var stack: some View {
        VStack(spacing: 0) {
            content
            controls
        }
    }
}
