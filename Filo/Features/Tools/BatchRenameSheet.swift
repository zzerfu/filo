import FiloCore
import SwiftUI

struct BatchRenameSheet: View {
    let urls: [URL]
    let onCompleted: (Int) -> Void
    let onClose: () -> Void

    @State private var rules: [RenameRule] = [
        RenameRule(kind: .replace(find: "", replaceWith: "", caseSensitive: false, useRegex: false))
    ]
    @State private var errorMessage: String?

    private var previewRows: [BatchRenamePreviewRow] {
        BatchRenameEngine.preview(urls: urls, rules: rules)
    }

    private var changedCount: Int {
        previewRows.filter { $0.isChanged && $0.error == nil }.count
    }

    private var conflictCount: Int {
        previewRows.filter { $0.error != nil }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Label("批量重命名（\(urls.count) 个项目）", systemImage: "textformat.abc")
                    .font(FiloFont.title)
                Spacer()
                Menu("添加规则", systemImage: "plus") {
                    Button("查找并替换") {
                        rules.append(RenameRule(kind: .replace(find: "", replaceWith: "", caseSensitive: false, useRegex: false)))
                    }
                    Button("添加前缀") {
                        rules.append(RenameRule(kind: .affix(text: "", position: .prefix)))
                    }
                    Button("添加后缀") {
                        rules.append(RenameRule(kind: .affix(text: "", position: .suffix)))
                    }
                    Button("添加序号") {
                        rules.append(RenameRule(kind: .sequence(start: 1, step: 1, padding: 3, separator: "_", position: .suffix)))
                    }
                    Button("大小写转换") {
                        rules.append(RenameRule(kind: .changeCase(mode: .lowercase)))
                    }
                    Button("添加日期") {
                        rules.append(RenameRule(kind: .dateStamp(format: "yyyyMMdd", separator: "_", position: .prefix, useModificationDate: true)))
                    }
                    Button("修改扩展名") {
                        rules.append(RenameRule(kind: .changeExtension(newExtension: "")))
                    }
                }
                .controlSize(.small)
            }
            .padding(14)

            Divider()

            HSplitView {
                // Left rules list
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach($rules) { $rule in
                            ruleCard(rule: $rule)
                        }
                    }
                    .padding(12)
                }
                .frame(minWidth: 300, idealWidth: 330)

                // Right live preview table
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("实时预览")
                            .font(FiloFont.label)
                        Spacer()
                        if conflictCount > 0 {
                            Label("\(conflictCount) 个冲突", systemImage: "exclamationmark.triangle.fill")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.statusFailed)
                        } else {
                            Text("将修改 \(changedCount) 项")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textSecondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 10)

                    List(previewRows) { row in
                        HStack(spacing: 8) {
                            Text(row.originalName)
                                .font(FiloFont.body)
                                .foregroundStyle(FiloTheme.textSecondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "arrow.right")
                                .font(FiloFont.caption)
                                .foregroundStyle(FiloTheme.textTertiary)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(row.proposedName)
                                    .font(.system(size: 12, weight: row.isChanged ? .semibold : .regular))
                                    .foregroundStyle(row.error != nil ? .red : (row.isChanged ? FiloTheme.accent : .primary))
                                    .lineLimit(1)
                                if let err = row.error {
                                    Text(err)
                                        .font(FiloFont.caption)
                                        .foregroundStyle(FiloTheme.statusFailed)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 2)
                    }
                    .listStyle(.inset)
                }
                .frame(minWidth: 360)
            }

            Divider()

            HStack {
                if let errorMessage {
                    Text(errorMessage)
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.statusFailed)
                }
                Spacer()
                Button("取消", action: onClose)
                    .filoButton()
                Button("应用重命名（\(changedCount) 项）") {
                    applyChanges()
                }
                .disabled(changedCount == 0 || conflictCount > 0)
                .keyboardShortcut(.defaultAction)
                .filoButton(prominent: true)
            }
            .padding(12)
        }
        .frame(width: 780, height: 520)
        .background(FiloTheme.canvas)
    }

    @ViewBuilder
    private func ruleCard(rule: Binding<RenameRule>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle(rule.wrappedValue.title, isOn: rule.isEnabled)
                    .font(FiloFont.label)
                Spacer()
                Button {
                    rules.removeAll { $0.id == rule.wrappedValue.id }
                } label: {
                    Image(systemName: "trash")
                        .font(FiloFont.caption)
                        .foregroundStyle(FiloTheme.textSecondary)
                }
                .buttonStyle(.plain)
            }

            switch rule.wrappedValue.kind {
            case .replace(let find, let replaceWith, let caseSensitive, let useRegex):
                TextField("查找内容", text: Binding(
                    get: { find },
                    set: { rule.wrappedValue.kind = .replace(find: $0, replaceWith: replaceWith, caseSensitive: caseSensitive, useRegex: useRegex) }
                ))
                .textFieldStyle(.roundedBorder)
                TextField("替换为", text: Binding(
                    get: { replaceWith },
                    set: { rule.wrappedValue.kind = .replace(find: find, replaceWith: $0, caseSensitive: caseSensitive, useRegex: useRegex) }
                ))
                .textFieldStyle(.roundedBorder)
                HStack {
                    Toggle("区分大小写", isOn: Binding(
                        get: { caseSensitive },
                        set: { rule.wrappedValue.kind = .replace(find: find, replaceWith: replaceWith, caseSensitive: $0, useRegex: useRegex) }
                    ))
                    .controlSize(.small)
                    Toggle("正则表达式", isOn: Binding(
                        get: { useRegex },
                        set: { rule.wrappedValue.kind = .replace(find: find, replaceWith: replaceWith, caseSensitive: caseSensitive, useRegex: $0) }
                    ))
                    .controlSize(.small)
                }

            case .affix(let text, let position):
                Picker("位置", selection: Binding(
                    get: { position },
                    set: { rule.wrappedValue.kind = .affix(text: text, position: $0) }
                )) {
                    ForEach(RenameAffixPosition.allCases) { p in Text(p.title).tag(p) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                TextField("添加文本", text: Binding(
                    get: { text },
                    set: { rule.wrappedValue.kind = .affix(text: $0, position: position) }
                ))
                .textFieldStyle(.roundedBorder)

            case .sequence(let start, let step, let padding, let separator, let position):
                Picker("位置", selection: Binding(
                    get: { position },
                    set: { rule.wrappedValue.kind = .sequence(start: start, step: step, padding: padding, separator: separator, position: $0) }
                )) {
                    ForEach(RenameAffixPosition.allCases) { p in Text(p.title).tag(p) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                HStack {
                    Stepper("起始 \(start)", value: Binding(
                        get: { start },
                        set: { rule.wrappedValue.kind = .sequence(start: $0, step: step, padding: padding, separator: separator, position: position) }
                    ), in: 0...9999)
                    .controlSize(.small)
                    Stepper("位数 \(padding)", value: Binding(
                        get: { padding },
                        set: { rule.wrappedValue.kind = .sequence(start: start, step: step, padding: $0, separator: separator, position: position) }
                    ), in: 1...6)
                    .controlSize(.small)
                }
                HStack {
                    Stepper("步长 \(step)", value: Binding(
                        get: { step },
                        set: { rule.wrappedValue.kind = .sequence(start: start, step: $0, padding: padding, separator: separator, position: position) }
                    ), in: 1...100)
                    .controlSize(.small)
                    TextField("分隔符", text: Binding(
                        get: { separator },
                        set: { rule.wrappedValue.kind = .sequence(start: start, step: step, padding: padding, separator: $0, position: position) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 64)
                }

            case .changeCase(let mode):
                Picker("转换模式", selection: Binding(
                    get: { mode },
                    set: { rule.wrappedValue.kind = .changeCase(mode: $0) }
                )) {
                    ForEach(RenameCaseMode.allCases) { m in Text(m.title).tag(m) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)

            case .dateStamp(let format, let separator, let position, let useMod):
                Picker("位置", selection: Binding(
                    get: { position },
                    set: { rule.wrappedValue.kind = .dateStamp(format: format, separator: separator, position: $0, useModificationDate: useMod) }
                )) {
                    ForEach(RenameAffixPosition.allCases) { p in Text(p.title).tag(p) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                HStack {
                    TextField("格式（如 yyyyMMdd）", text: Binding(
                        get: { format },
                        set: { rule.wrappedValue.kind = .dateStamp(format: $0, separator: separator, position: position, useModificationDate: useMod) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    TextField("分隔符", text: Binding(
                        get: { separator },
                        set: { rule.wrappedValue.kind = .dateStamp(format: format, separator: $0, position: position, useModificationDate: useMod) }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 54)
                }
                Toggle("使用文件修改日期（关闭则用今天）", isOn: Binding(
                    get: { useMod },
                    set: { rule.wrappedValue.kind = .dateStamp(format: format, separator: separator, position: position, useModificationDate: $0) }
                ))
                .controlSize(.small)

            case .changeExtension(let newExt):
                TextField("新扩展名（不含点，如 jpg）", text: Binding(
                    get: { newExt },
                    set: { rule.wrappedValue.kind = .changeExtension(newExtension: $0) }
                ))
                .textFieldStyle(.roundedBorder)
            }
        }
        .padding(10)
        .filoCard(cornerRadius: FiloTheme.radiusCard)
    }

    private func applyChanges() {
        do {
            let count = try BatchRenameEngine.apply(rows: previewRows)
            onCompleted(count)
            onClose()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
