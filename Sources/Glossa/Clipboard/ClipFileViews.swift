import GlossaCore
import SwiftUI

struct ClipFilePicture: View {
    let image: CGImage
    let isVideo: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
        Image(decorative: image, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            .frame(width: 44, height: 32)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.border) }
            .overlay {
                // WHY: A frame of a video looks like a photo. Size and length stand in the line below, but the eye goes here first.
                if isVideo {
                    Image(systemName: "play.fill").font(.system(size: Theme.FontSize.xs)).foregroundStyle(Theme.foreground)
                        .padding(4).background(Theme.background.opacity(0.85), in: Circle())
                }
            }
    }
}

// WHY: One view for the panel's preview and the library, so a missing file is reported the same way in both.
struct ClipFileList: View {
    let clip: Clip
    let store: any ClipStoring
    var showPictures: (() -> Void)?
    @ViewState private var look: ClipPanelImages.FileLook?
    @ViewState private var asked = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let picture = look?.picture {
                Image(decorative: picture, scale: 2).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.border) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityHidden(true)
                row(0, clip.fileURLs[0])
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(clip.fileURLs.enumerated()), id: \.offset) { index, url in row(index, url) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if look?.needsPermission == true, let showPictures {
                    HStack(spacing: 10) {
                        Text(UIStrings.text("macOS asks once for each folder.", "macOS 会为每个文件夹询问一次。"))
                            .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                        Spacer(minLength: 8)
                        Button(UIStrings.text("Show File Pictures", "显示文件缩略图")) {
                            showPictures()
                            asked += 1
                        }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
        .task(id: [clip.contentID, Data([UInt8(truncatingIfNeeded: asked)])]) {
            let found = await ClipPanelImages.look(at: clip, from: store, longest: 480)
            if !Task.isCancelled { look = found }
        }
    }

    private func row(_ index: Int, _ url: URL) -> some View {
        let place = look.flatMap { $0.places.indices.contains(index) ? $0.places[index] : nil }, isGone = place != nil && place?.pasteable == nil
        return HStack(spacing: 10) {
            Image(nsImage: ClipPanelImages.file(url)).resizable().frame(width: 32, height: 32).opacity(isGone ? 0.45 : 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(url.lastPathComponent).font(.system(size: Theme.FontSize.base, weight: .medium))
                Text(detail(url, place, isGone)).font(.system(size: Theme.FontSize.sm)).foregroundStyle(isGone ? Theme.warningText : Theme.mutedForeground)
            }
            .lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ url: URL, _ place: ClipFilePlace?, _ isGone: Bool) -> String {
        if isGone { return UIStrings.text("Gone or in the Trash", "已删除或在废纸篓里") }
        if let place, place.current == nil, place.copy != nil { return UIStrings.text("The original is gone. Keyling kept a copy.", "原文件不在了，Keyling 留了一份。") }
        let folder = ClipPanelText.folder(of: place?.current ?? url)
        return clip.fileURLs.count > 1 ? folder
            : ([folder] + [look?.bytes.map(ClipPanelText.bytes), look?.seconds.map(ClipPanelText.time)].compactMap { $0 }).joined(separator: " · ")
    }
}
