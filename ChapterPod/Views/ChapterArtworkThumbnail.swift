//
//  ChapterArtworkThumbnail.swift
//  ChapterPod
//
//  Shared thumbnail for chapter artwork rows and sheets. Renders from the
//  ArtworkThumbnailStore cache when the bytes have been decoded before,
//  otherwise shows a neutral fill for the frame or two the background decode
//  takes. Callers apply their own frame and clip shape.
//

import SwiftUI

struct ChapterArtworkThumbnail: View {
    let imageData: Data

    @State private var decoded: PlatformImage?

    var body: some View {
        Group {
            if let thumbnail {
                Image(platformImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Color.secondary.opacity(0.2)
            }
        }
        .task(id: imageData) {
            if thumbnail == nil {
                decoded = await ArtworkThumbnailStore.thumbnail(for: imageData)
            }
        }
    }

    private var thumbnail: PlatformImage? {
        ArtworkThumbnailStore.cachedThumbnail(for: imageData) ?? decoded
    }
}
