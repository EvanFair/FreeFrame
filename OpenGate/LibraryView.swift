import AVFoundation
import ImageIO
import SwiftUI
import UIKit

/// Grid of videos and photos saved in the app. Tap one to reframe and export it.
struct LibraryView: View {
    @EnvironmentObject private var store: TakeStore
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 4)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 4) {
                    ForEach(store.takes) { take in
                        NavigationLink(value: take) {
                            TakeThumbnail(take: take, clipName: store.meta(for: take).clipName)
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                store.delete(take)
                            } label: {
                                Label(take.kind == .photo ? "Delete photo" : "Delete take", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(4)
            }
            .overlay {
                if store.takes.isEmpty {
                    ContentUnavailableView("No takes yet",
                                           systemImage: "video",
                                           description: Text("Record a video or take a photo and it shows up here."))
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Take.self) { take in
                ReframeView(take: take)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Camera") { dismiss() }
                }
            }
        }
        .onAppear { store.reload() }
    }
}

/// Square thumbnail with the take's length in the corner.
struct TakeThumbnail: View {
    let take: Take
    var clipName: String?
    @State private var image: UIImage?
    @State private var duration: Double = 0

    var body: some View {
        Color.gray.opacity(0.25)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
            .overlay(alignment: .topLeading) {
                if let clipName {
                    Text(clipName)
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.6))
                        .padding(3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                Text(take.kind == .photo ? "Photo" : Self.clock(duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.6))
                    .padding(4)
            }
            .task(id: take.url) {
                if take.kind == .photo {
                    image = Self.photoThumbnail(take.url)
                    return
                }
                let asset = AVURLAsset(url: take.url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 300, height: 300)
                if let result = try? await generator.image(at: .zero) {
                    image = UIImage(cgImage: result.image)
                }
                if let length = try? await asset.load(.duration) {
                    duration = length.seconds
                }
            }
    }

    /// A small, upright thumbnail of a photo without loading the whole picture.
    static func photoThumbnail(_ url: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 300,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
