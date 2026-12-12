import AppKit
import ImageIO
import MiQatCore
import SwiftUI
import UniformTypeIdentifiers

/// An image shown inline, or a file card that opens the file. Incomplete files show progress.
struct AttachmentView: View {
    @Environment(AppModel.self) private var model
    let attachment: Attachment
    let url: URL
    let onTint: Bool

    private var isImage: Bool { UTType(attachment.type)?.conforms(to: .image) ?? false }
    private var active: Bool { model.activeDownloads.contains(attachment.id) }
    private var waiting: Bool { model.waitingDownloads.contains(attachment.id) }
    private var size: String {
        ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file)
    }

    var body: some View {
        if attachment.isComplete, isImage, let image = Thumbnails.image(at: url) {
            Image(nsImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 280)
                .clipShape(.rect(cornerRadius: 10))
                .onTapGesture { NSWorkspace.shared.open(url) }
                .help(attachment.name)
        } else {
            Button {
                if attachment.isComplete {
                    NSWorkspace.shared.open(url)
                } else {
                    Task { await model.download(attachment) }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(for: UTType(attachment.type) ?? .data))
                        .resizable()
                        .frame(width: 32, height: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(attachment.name).lineLimit(1).truncationMode(.middle)
                        if attachment.isComplete {
                            Text(size).font(.caption).opacity(0.7)
                        } else if onTint {
                            Text("On the sending Mac · \(size)").font(.caption)
                        } else if active {
                            ProgressView(value: attachment.progress)
                                .frame(width: 140)
                            Text("Downloading · \(attachment.progress.formatted(.percent)) of \(size)").font(.caption)
                        } else if waiting {
                            Text("Waiting for sender · \(size)").font(.caption)
                        } else {
                            Label(attachment.received > 0 ? "Resume · \(size)" : "Download · \(size)",
                                  systemImage: "arrow.down.circle").font(.callout).foregroundStyle(.tint)
                        }
                    }
                }
                .padding(8)
                .background(onTint ? Color.white.opacity(0.15) : Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
            }
            .buttonStyle(.plain)
            .disabled(!attachment.isComplete && (onTint || active || waiting))
            .contextMenu {
                if attachment.isComplete {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
        }
    }
}

/// Downsampled image thumbnails, cached, so a chat full of photos stays light on memory.
@MainActor
enum Thumbnails {
    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 80
        return cache
    }()

    static func image(at url: URL, maxPixels: Int = 560) -> NSImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width / 2, height: cgImage.height / 2))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

struct LinkPreviewCard: View {
    let preview: LinkPreview
    let onTint: Bool

    var body: some View {
        Link(destination: preview.url) {
            VStack(alignment: .leading, spacing: 3) {
                Text(preview.title).font(.callout.bold()).lineLimit(2)
                if let summary = preview.summary {
                    Text(summary).font(.caption).lineLimit(3).opacity(0.8)
                }
                Text(preview.url.host() ?? preview.url.absoluteString).font(.caption2).opacity(0.6)
            }
            .frame(maxWidth: 300, alignment: .leading)
            .padding(8)
            .overlay(alignment: .leading) {
                Rectangle().fill(onTint ? Color.white.opacity(0.6) : Color.accentColor).frame(width: 3)
            }
            .background(onTint ? Color.white.opacity(0.12) : Color.primary.opacity(0.04), in: .rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}
