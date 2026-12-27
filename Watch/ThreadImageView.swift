import ImageIO
import SwiftUI
import WatchKit

/// Keep a stable selection even if a new reply arrives while the sheet is open.
struct ImageGallery: Identifiable {
    let environmentId: String
    let threadId: String
    let images: [ThreadImage]
    var index: Int
    var image: ThreadImage { images[index] }
    var id: ThreadImageRequest { request }
    var request: ThreadImageRequest {
        ThreadImageRequest(environmentId: environmentId, threadId: threadId, source: image.source)
    }

    init(thread: WatchThread, images: [ThreadImage], index: Int) {
        environmentId = thread.environmentId
        threadId = thread.threadId
        self.images = images
        self.index = index
    }
}

struct ThreadImageView: View {
    let gallery: ImageGallery
    let cache: ThreadImageCache
    let open: () -> Void
    @State private var visible = false

    var body: some View {
        ImagePreview(gallery: gallery, cache: cache, visible: visible, pixels: 320) { image in
            Button(action: open) {
                Image(decorative: image, scale: 1)
                    .resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 3) {
                            if gallery.images.count > 1 {
                                Text("\(gallery.index + 1)/\(gallery.images.count)")
                            }
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.72), in: Capsule())
                        .padding(3)
                    }
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Open image, \(gallery.image.label)")
            .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 110)
        .background(T3Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
    }
}

private struct ImagePreview<Content: View>: View {
    let gallery: ImageGallery
    let cache: ThreadImageCache
    let visible: Bool
    let pixels: Int
    @ViewBuilder let content: (CGImage) -> Content
    @State private var image: CGImage?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        ZStack {
            if let image {
                content(image)
            } else if let failure {
                Button { attempt += 1 } label: {
                    VStack(spacing: 3) {
                        Text(gallery.image.label).lineLimit(1)
                        Text(failure).foregroundStyle(.secondary).lineLimit(2)
                        Label("Retry", systemImage: "arrow.clockwise").foregroundStyle(T3Theme.primary)
                    }
                    .font(.caption2)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retry image, \(gallery.image.label)")
            } else {
                ProgressView().accessibilityLabel("Loading image")
            }
        }
        .task(id: visible ? attempt : nil) {
            guard visible else { image = nil; return }
            failure = nil
            do {
                // Avoid starting transfers for pictures scrolled straight past.
                if pixels == 320 { try await Task.sleep(for: .milliseconds(140)) }
                let request = gallery.request
                let data = try await cache.load(request) {
                    if DemoData.isEnabled { return try demoPreview() }
                    return try await WatchSyncBridge.shared.relayImage(request)
                }
                try Task.checkCancellation()
                guard let decoded = await decodePreview(data, pixels: pixels) else {
                    cache.discard(request)
                    throw PreviewError.unavailable
                }
                try Task.checkCancellation()
                image = decoded
            } catch {
                guard !Task.isCancelled else { return }
                if let previewError = error as? PreviewError { failure = previewError.localizedDescription }
                else if case RPCError.serverFailure(let message) = error { failure = message }
                else { failure = "Check iPhone connection" }
            }
        }
    }

    private func demoPreview() throws -> Data {
        if ProcessInfo.processInfo.environment["WRISTTHREADS_SCREEN"] == "image-offline", attempt == 0 {
            throw PreviewError.unavailable
        }
        let name = gallery.image.label == "First" ? "provider-claude" : "provider-gemini"
        guard let data = UIImage(named: name)?.pngData() else { throw PreviewError.unavailable }
        return data
    }
}

struct ImageViewer: View {
    @State var gallery: ImageGallery
    let cache: ThreadImageCache
    @State private var zoom = 1.0
    @State private var offset: CGSize = .zero
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        VStack(spacing: 2) {
            GeometryReader { bounds in
                ImagePreview(gallery: gallery, cache: cache, visible: true, pixels: 896) { image in
                    Image(image, scale: 1, label: Text(gallery.image.label))
                        .resizable().scaledToFit()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .scaleEffect(zoom)
                        .offset(clamped(drag, image: image, in: bounds.size))
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2) { zoom = zoom > 1 ? 1 : 2 }
                        .gesture(DragGesture(minimumDistance: 6)
                            .updating($drag) { value, state, _ in state = value.translation }
                            .onEnded { value in
                                if zoom > 1 {
                                    offset = clamped(value.translation, image: image, in: bounds.size)
                                } else if abs(value.translation.width) > max(24, abs(value.translation.height)) {
                                    move(value.translation.width < 0 ? 1 : -1)
                                }
                            })
                        .accessibilityValue("\(Int((zoom * 100).rounded()))%")
                        .accessibilityHint("Turn the Digital Crown to zoom. Drag to pan while zoomed.")
                }
                .id(gallery.request)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            }
            if gallery.images.count > 1 {
                HStack {
                    Button("Previous image", systemImage: "chevron.left") { move(-1) }
                        .disabled(gallery.index == 0)
                    Text("\(gallery.index + 1) / \(gallery.images.count)")
                        .font(.caption.monospacedDigit())
                        .fixedSize()
                    Button("Next image", systemImage: "chevron.right") { move(1) }
                        .disabled(gallery.index + 1 == gallery.images.count)
                }
                .labelStyle(.iconOnly)
                .controlSize(.small)
            }
        }
        .focusable()
        .digitalCrownRotation($zoom, from: 1, through: 4, by: 0.1, sensitivity: .medium,
                              isContinuous: false, isHapticFeedbackEnabled: false)
        .onChange(of: zoom) { if zoom <= 1 { offset = .zero } }
    }

    private func move(_ step: Int) {
        guard gallery.images.indices.contains(gallery.index + step) else { return }
        zoom = 1
        offset = .zero
        gallery.index += step
    }

    private func clamped(_ translation: CGSize, image: CGImage, in size: CGSize) -> CGSize {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let scale = min(size.width / width, size.height / height) * zoom
        let dx = max(0, (width * scale - size.width) / 2)
        let dy = max(0, (height * scale - size.height) / 2)
        return CGSize(width: min(dx, max(-dx, offset.width + translation.width)),
                      height: min(dy, max(-dy, offset.height + translation.height)))
    }
}

private func decodePreview(_ data: Data, pixels: Int) async -> CGImage? {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceShouldCacheImmediately: true,
        kCGImageSourceThumbnailMaxPixelSize: pixels
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}
