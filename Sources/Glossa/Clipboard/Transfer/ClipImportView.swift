import GlossaClipboard
import GlossaCore
import SwiftUI

struct ClipImportView: View {
    @Bindable var model: ClipImportModel
    let close: () -> Void
    let chooseAnother: () -> Void
    @FocusState private var isTyping: Bool

    var body: some View {
        switch model.stage {
        case .reading:
            ClipTransferPage {
                ClipTransferNotice(title: UIStrings.text("Reading the file…", "正在读取文件…"), detail: model.fileName)
            } buttons: { cancel }
        case .password(let isWrong): password(isWrong)
        case .preview: preview
        case .importing:
            ClipTransferPage {
                ClipTransferNotice(title: UIStrings.text("Importing…", "正在导入…"), detail: model.fileName)
            } buttons: { cancel.disabled(true) }
        case .done(let plan):
            ClipTransferPage {
                ClipTransferNotice(symbol: "checkmark", tone: .success, title: result(plan), detail: detail(plan))
            } buttons: { done }
        case .failed(let message):
            ClipTransferPage {
                ClipTransferNotice(symbol: "exclamationmark.triangle", tone: .danger,
                                   title: UIStrings.text("Nothing was imported", "没有导入任何内容"), detail: message)
            } buttons: {
                Button(UIStrings.Popover.close, action: close).buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
                Button(UIStrings.text("Choose Another File…", "换一个文件…"), action: chooseAnother).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }

    private var cancel: some View {
        Button(UIStrings.Popover.cancel, action: close).buttonStyle(SecondaryButtonStyle()).keyboardShortcut(.cancelAction)
    }

    private var done: some View {
        Button(UIStrings.text("Done", "完成"), action: close).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
    }

    private func password(_ isWrong: Bool) -> some View {
        ClipTransferPage {
            ClipTransferNotice(symbol: "lock", title: UIStrings.text("This backup is locked", "这份备份有密码"), detail: model.fileName)
            VStack(alignment: .leading, spacing: 6) {
                let title = UIStrings.text("Password", "密码")
                SecureField(title, text: $model.password, prompt: Text(UIStrings.text("The password chosen when exporting", "导出时设置的密码")))
                    .labelsHidden()
                    .controlSize(.large)
                    .focused($isTyping)
                    .onAppear { isTyping = true }
                if isWrong {
                    Text(UIStrings.text("The password didn’t open this file. Try again. If you are sure it is right, the file is damaged: use another copy.",
                                        "密码打不开这个文件，请再试一次。如果确定密码没错，就是文件已损坏，请换一份备份。"))
                        .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.dangerText).fixedSize(horizontal: false, vertical: true)
                }
            }
        } buttons: {
            cancel
            Button(UIStrings.text("Unlock", "解锁")) { Task { await model.unlock() } }
                .buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(model.password.isEmpty)
        }
    }

    private var preview: some View {
        ClipTransferPage(hint: UIStrings.text("Nothing is stored until you import.", "点导入之前不会写入任何内容。")) {
            ClipTransferNotice(symbol: "tray.and.arrow.down", title: model.fileName,
                               detail: "\(ClipTransferText.name(model.source)) · \(ClipTransferText.items(model.archive.items.count))")
            if model.hasChanged {
                Text(UIStrings.text("Your library changed while this was open. Check the new numbers, then import.", "这期间资料库有改动。请看一下新的数字，再点导入。"))
                    .font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.warningText).fixedSize(horizontal: false, vertical: true)
            }
            ThemedSection {
                counts
                if let plan = model.plan, !plan.newCategories.isEmpty {
                    Divider().overlay(Theme.border)
                    newCategories(plan.newCategories)
                }
            }
            if !model.samples.isEmpty {
                ThemedSection(UIStrings.text("First items", "前几条")) {
                    ForEach(model.samples) { sample in
                        if sample.id > 0 { Divider().overlay(Theme.border) }
                        row(sample)
                    }
                }
            }
            ThemedSection { options }
        } buttons: {
            cancel
            let changes = model.plan.map(self.changes) ?? 0
            Button(changes == 0 ? UIStrings.text("Import", "导入") : UIStrings.text(changes == 1 ? "Import 1 Item" : "Import \(changes.formatted()) Items", "导入 \(ClipTransferText.items(changes))")) {
                Task { await model.confirm() }
            }
            .buttonStyle(PrimaryButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(model.plan.map { self.changes($0) == 0 && $0.newCategories.isEmpty } ?? true)
        }
    }

    private func changes(_ plan: ClipImportPlan) -> Int { plan.added + updated(plan) }
    private func updated(_ plan: ClipImportPlan) -> Int { model.policy == .replaceSameTitle ? plan.sameTitle : 0 }

    private var counts: some View {
        HStack(alignment: .top, spacing: 0) {
            count(model.plan?.added, UIStrings.text("to add", "条新增"))
            if model.policy == .replaceSameTitle { count(model.plan?.sameTitle, UIStrings.text("to update", "条更新")) }
            count(model.plan?.duplicates, model.policy == .keepBoth ? UIStrings.text("added again", "条重复，也新增") : UIStrings.text("already here, skipped", "条已有，跳过"))
        }
    }

    private func count(_ value: Int?, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value.map { $0.formatted() } ?? "–")
                .font(.system(size: Theme.FontSize.xl, weight: .semibold).monospacedDigit())
                .foregroundStyle(value == 0 ? Theme.mutedForeground : Theme.foreground)
            Text(label).font(.system(size: Theme.FontSize.sm)).foregroundStyle(Theme.mutedForeground)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func newCategories(_ names: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(names.count == 1 ? UIStrings.text("New category", "新分类") : UIStrings.text("\(names.count) new categories", "\(names.count) 个新分类"))
                .font(.system(size: Theme.FontSize.base))
            Spacer(minLength: 8)
            ForEach(names.prefix(3), id: \.self) { ClipTransferTag(category: model.category($0)) }
            if names.count > 3 {
                Text("+\(names.count - 3)").font(.system(size: Theme.FontSize.sm).monospacedDigit()).foregroundStyle(Theme.mutedForeground)
                    .help(names.dropFirst(3).joined(separator: "\n"))
            }
        }
    }

    private func row(_ sample: ClipImportModel.Sample) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                if let title = sample.title { Text(title).font(.system(size: Theme.FontSize.base, weight: .medium)) }
                Text(body(of: sample))
                    .font(.system(size: sample.title == nil ? Theme.FontSize.base : Theme.FontSize.sm))
                    .foregroundStyle(sample.title == nil ? Theme.foreground : Theme.mutedForeground)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if let category = sample.category { ClipTransferTag(category: category).fixedSize() }
        }
    }

    private func body(of sample: ClipImportModel.Sample) -> String {
        let line = sample.text.split(whereSeparator: \.isNewline).joined(separator: " ")
        return line.isEmpty && sample.kind == .image ? UIStrings.text("Image", "图片") : line
    }

    @ViewBuilder private var options: some View {
        let duplicates = UIStrings.text("Items you already have", "已有的内容")
        ThemedRow(duplicates, help: ClipTransferText.detail(model.policy, sameTitle: model.plan?.sameTitle ?? 0)) {
            ThemedPopUp(duplicates, value: ClipTransferText.name(model.policy), selection: $model.policy) {
                ForEach(ClipDuplicatePolicy.allCases, id: \.self) { Text(ClipTransferText.name($0)).tag($0) }
            }.frame(maxWidth: 170, alignment: .trailing)
        }
        if model.uncategorized > 0 {
            Divider().overlay(Theme.border)
            let title = UIStrings.text("Without a category", "没有分类的")
            let count = ClipTransferText.items(model.uncategorized)
            ThemedRow(title, help: model.destination == .history
                      ? UIStrings.text("\(count). The history deletes them again after a while.", "\(count)。放进历史会按期限自动删除。")
                      : UIStrings.text("\(count). Kept until you delete them.", "\(count)。会一直保留，直到你删除。")) {
                ThemedPopUp(title, value: name(model.destination), selection: $model.destination) {
                    ForEach(model.destinations, id: \.self) { destination in
                        Text(name(destination)).tag(destination)
                    }
                }.frame(maxWidth: 170, alignment: .trailing).help(name(model.destination))
            }
        }
    }

    private func name(_ destination: ClipImportModel.Destination) -> String {
        switch destination {
        case .history: UIStrings.text("Clipboard history", "剪贴板历史")
        case .category(let name): name
        }
    }

    private func result(_ plan: ClipImportPlan) -> String {
        changes(plan) == 0 ? UIStrings.text("Categories imported", "分类已导入")
            : UIStrings.text("Imported \(ClipTransferText.items(changes(plan)))", "已导入 \(ClipTransferText.items(changes(plan)))")
    }

    private func detail(_ plan: ClipImportPlan) -> String? {
        var parts: [String] = []
        if updated(plan) > 0 { parts.append(UIStrings.text("\(updated(plan)) of them updated what you had.", "其中 \(updated(plan)) 条更新了原有内容。")) }
        if plan.duplicates > 0, model.policy != .keepBoth { parts.append(UIStrings.text("\(plan.duplicates) already here and skipped.", "\(plan.duplicates) 条已有，已跳过。")) }
        if !plan.newCategories.isEmpty {
            parts.append(UIStrings.text("New: \(plan.newCategories.joined(separator: ", ")).", "新分类：\(plan.newCategories.joined(separator: "、"))。"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: UIStrings.text(" ", ""))
    }
}
