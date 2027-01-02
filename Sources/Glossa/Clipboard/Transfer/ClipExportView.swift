import AppKit
import GlossaClipboard
import GlossaCore
import SwiftUI

struct ClipExportView: View {
    @Bindable var model: ClipExportModel
    let close: () -> Void
    let export: () -> Void

    var body: some View {
        switch model.stage {
        case .loading:
            ClipTransferPage {
                ClipTransferNotice(title: UIStrings.text("Counting your items…", "正在统计内容…"))
            } buttons: { cancel }
        case .setup: setup
        case .exporting:
            ClipTransferPage {
                ClipTransferNotice(title: UIStrings.text("Exporting…", "正在导出…"), detail: ClipTransferText.items(model.count))
            } buttons: { cancel.disabled(true) }
        case .done(let url, let count, let leftOut):
            ClipTransferPage {
                ClipTransferNotice(symbol: "checkmark", tone: .success,
                                   title: UIStrings.text("Exported \(ClipTransferText.items(count))", "已导出 \(ClipTransferText.items(count))"),
                                   detail: url.lastPathComponent + (leftOut > 0 ? "\n" + omission(leftOut) : ""))
            } buttons: {
                Button(UIStrings.text("Show in Finder", "在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(SecondaryButtonStyle())
                Button(UIStrings.text("Done", "完成"), action: close).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var cancel: some View {
        Button(UIStrings.Popover.cancel, action: close).buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
    }

    private var setup: some View {
        ClipTransferPage(hint: model.obstacle.map(ClipTransferText.hint)) {
            ThemedSection { format }
            ThemedSection(UIStrings.text("What to export", "导出哪些")) { choices }
            if model.format == .encrypted { password } else { warning }
            if let problem = model.problem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.dangerText).fixedSize(horizontal: false, vertical: true)
            }
        } buttons: {
            cancel
            Button(UIStrings.text("Export…", "导出…"), action: export)
                .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(model.obstacle != nil)
        }
    }

    private var format: some View {
        let title = UIStrings.text("Format", "格式")
        return ThemedRow(title, help: ClipTransferText.detail(model.format)) {
            ThemedPopUp(title, value: ClipTransferText.name(model.format), selection: $model.format) {
                ForEach(ClipExportFormat.allCases.filter { !$0.holdsTextOnly }, id: \.self) { Text(ClipTransferText.name($0)).tag($0) }
                Divider()
                ForEach(ClipExportFormat.allCases.filter(\.holdsTextOnly), id: \.self) { Text(ClipTransferText.name($0)).tag($0) }
            }.frame(maxWidth: 170, alignment: .trailing)
        }
    }

    @ViewBuilder private var choices: some View {
        let rows = VStack(alignment: .leading, spacing: 0) { ForEach(model.choices, content: choice) }
        if model.choices.count > 6 { ScrollView { rows }.frame(height: 6.5 * 28).scrollBounceBehavior(.basedOnSize) } else { rows.padding(.vertical, -5) }
        if model.leftOut > 0 {
            Divider().overlay(Theme.border)
            Label(omission(model.leftOut), systemImage: "photo")
                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func choice(_ choice: ClipExportModel.Choice) -> some View {
        Toggle(isOn: Binding(get: { model.selected.contains(choice.id) }, set: { _ in Task { await model.toggle(choice) } })) {
            HStack(spacing: 7) {
                Image(systemName: choice.category?.symbol ?? "clock")
                    .foregroundStyle(choice.category.map { ClipTransferStyle.color($0.tint) } ?? Theme.mutedForeground)
                    .frame(width: 16)
                Text(choice.category?.name ?? UIStrings.text("Clipboard history", "剪贴板历史")).lineLimit(1)
                if choice.isPrivate {
                    HStack(spacing: 4) {
                        Image(systemName: "lock.fill").imageScale(.small)
                        Text(UIStrings.text("Private", "私密"))
                    }
                        .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
                }
                Spacer(minLength: 8)
                Text(choice.count.formatted()).font(.system(size: Theme.FontSize.sm).monospacedDigit()).foregroundStyle(Theme.mutedForeground)
            }
            .font(.system(size: Theme.FontSize.base))
            .padding(.leading, 3)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox)
        .tint(Theme.control)
    }

    private func omission(_ count: Int) -> String {
        UIStrings.text("\(ClipTransferText.items(count)) without text, such as pictures, \(count == 1 ? "is" : "are") left out. A backup keeps them.",
                       "\(ClipTransferText.items(count))没有文字的内容（如图片）不会导出，备份格式会保留它们。")
    }

    private var warning: some View {
        ClipTransferWarning(text: UIStrings.text("Not encrypted. Anyone who gets this file can read it.", "没有加密，任何人拿到这个文件都能读取。"))
    }

    private var password: some View {
        ThemedSection(UIStrings.text("Password", "密码")) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                field(UIStrings.text("Password", "密码"), $model.password)
                field(UIStrings.text("Repeat it", "再输一次"), $model.repeated)
            }
            Text(UIStrings.text("Keyling can’t recover this password. Keep it in your password manager.", "Keyling 无法找回这个密码，请记在密码管理器里。"))
                .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ title: String, _ text: Binding<String>) -> some View {
        GridRow {
            Text(title).font(.system(size: Theme.FontSize.base))
            SecureField(title, text: text, prompt: Text(verbatim: "")).labelsHidden()
        }
    }
}
