import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

private enum UnifiedDictionaryItem: Identifiable {
    case vocabulary(VocabularyEntry)
    case rule(WordReplacementRule)

    var id: UUID {
        switch self {
        case .vocabulary(let entry): return entry.id
        case .rule(let rule): return rule.id
        }
    }
}

@MainActor
private final class DictionarySettingsViewModel: ObservableObject {
    @Published var searchQuery: String = ""
    @Published var quickAddText: String = ""
    @Published var quickAddFeedback: String? = nil
}

public struct DictionarySettingsView: View {
    @ObservedObject var store: ConfigStore
    @StateObject private var vm = DictionarySettingsViewModel()

    public init(store: ConfigStore) {
        self.store = store
    }

    private var hasActiveCloudLLM: Bool {
        store.config.llmPipeline.enabled
            && store.config.llmPipeline.profiles.contains { $0.enabled && $0.hasValidCredentials }
    }

    private var totalItemCount: Int {
        store.config.dictionary.vocabulary.count + store.config.dictionary.rules.count
    }

    private var totalHitCount: Int {
        store.config.dictionary.vocabulary.reduce(0) { $0 + $1.hitCount }
            + store.config.dictionary.rules.reduce(0) { $0 + $1.hitCount }
    }

    private var summaryLine: String {
        if hasActiveCloudLLM {
            if totalItemCount == 0 {
                return "词典仅保存在本机 · 仅当前句命中候选词或改字审核时借助已开启的 AI 判断，绝不上传整本词典"
            }
            return "本机保存 · 已收录 \(totalItemCount) 条 · 累计纠错 \(totalHitCount) 次 · 仅命中候选词或改字审核时借助已开启的 AI 判断"
        } else {
            if totalItemCount == 0 {
                return "词典仅保存在本机 · 纯本地离线判断与匹配，零上传"
            }
            return "本机保存 · 已收录 \(totalItemCount) 条 · 累计纠错 \(totalHitCount) 次 · 纯本地离线判断与匹配，零上传"
        }
    }

    private var unifiedItems: [UnifiedDictionaryItem] {
        let q = vm.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let vocabItems = store.config.dictionary.vocabulary.filter { entry in
            guard !q.isEmpty else { return true }
            return entry.word.lowercased().contains(q)
                || entry.aliases.contains { $0.lowercased().contains(q) }
                || entry.excludeContexts.contains { $0.lowercased().contains(q) }
        }.map { UnifiedDictionaryItem.vocabulary($0) }

        let ruleItems = store.config.dictionary.rules.filter { rule in
            guard !q.isEmpty else { return true }
            return rule.source.lowercased().contains(q) || rule.target.lowercased().contains(q)
        }.map { UnifiedDictionaryItem.rule($0) }

        return vocabItems + ruleItems
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                autoLearnCard

                if !store.config.dictionary.pendingAutoLearn.isEmpty {
                    pendingCard
                }

                quickAddBar

                dictionaryListSection
            }
            .padding(18)
        }
    }

    // MARK: - Block 1: Auto-Learn Card

    private var autoLearnCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动学习")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text("上屏后用键盘改专有名词会自动记住，日常错字与改句自动忽略")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("", isOn: dictBinding(\.autoLearnEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            if store.config.dictionary.autoLearnEnabled {
                Divider()

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("学会新词时显示提醒")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("关闭后完全静默学习，不弹出底部提示胶囊")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Toggle("", isOn: dictBinding(\.autoLearnNotificationsEnabled))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }
            }

            Divider()

            Text(summaryLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()

            learnLogRow
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .cardStyle()
    }

    private var learnLogRow: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("学习日志")
                    .font(.system(size: 12.5, weight: .medium))
                Text("记录自动学习、撤销、AI 判定与命中，仅保存在本机")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("导出日志…") { exportLearnLog() }
                .controlSize(.small)
        }
    }

    private func exportLearnLog() {
        let events = DictionaryLearnEventLog.shared.readAll()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canCreateDirectories = true
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmm"
        panel.nameFieldStringValue = "dotsay-dictionary-learn-\(formatter.string(from: Date())).csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try DictionaryLearnExport.writeCSV(events: events, to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                let alert = NSAlert()
                alert.messageText = "导出失败"
                alert.informativeText = LogSanitizer.safeErrorSummary(error)
                alert.alertStyle = .warning
                alert.runModal()
            }
        }
    }

    // MARK: - Block 2.5: Quick Add Bar

    private var quickAddBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("快速添加专词（逗号分隔）或替换规则（如 错词 -> 正确词）", text: $vm.quickAddText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .onSubmit {
                        submitQuickAdd()
                    }

                Button("添加") {
                    submitQuickAdd()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(vm.quickAddText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let feedback = vm.quickAddFeedback {
                Text(feedback)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .cardStyle()
    }

    private func submitQuickAdd() {
        let raw = vm.quickAddText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return }
        var addedCount = 0
        store.update { cfg in
            addedCount = DictionaryAutoLearner.addManualInput(raw, into: &cfg.dictionary)
        }
        if addedCount > 0 {
            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(action: .manualAdd, count: addedCount, note: "quick-add"))
            vm.quickAddText = ""
            vm.quickAddFeedback = "已添加 \(addedCount) 条记录"
        } else {
            vm.quickAddFeedback = "未添加（可能已存在或格式无效）"
        }
    }

    // MARK: - Block 2: Pending Candidates (Only when non-empty)

    private var pendingCard: some View {
        let items = store.config.dictionary.pendingAutoLearn
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("观察中 (\(items.count))")
                    .font(.system(size: 12, weight: .semibold))
                Text("重复改写后自动加入")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
            }

            VStack(spacing: 6) {
                ForEach(items) { candidate in
                    HStack(spacing: 8) {
                        Text(candidate.source)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Image(systemName: "arrow.right")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        Text(candidate.target)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        Text("\(candidate.count)/\(store.config.dictionary.autoLearnRepeatThreshold)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4)
                                    .fill(Color.secondary.opacity(0.11))
                            )

                        Spacer()

                        Button("记住") {
                            store.update { cfg in
                                DictionaryAutoLearner.promotePending(id: candidate.id, in: &cfg.dictionary)
                            }
                            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                                action: .promoted, source: candidate.source, target: candidate.target
                            ))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            store.update { cfg in
                                DictionaryAutoLearner.dismissPending(id: candidate.id, in: &cfg.dictionary)
                            }
                            DictionaryLearnEventLog.shared.record(DictionaryLearnEvent(
                                action: .dismissed, source: candidate.source, target: candidate.target
                            ))
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("忽略")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.75))
                    )
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .cardStyle()
    }

    // MARK: - Block 3: Unified Dictionary List

    private var dictionaryListSection: some View {
        let items = unifiedItems
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("我的词典")
                    .font(.system(size: 13, weight: .semibold))

                if totalItemCount > 0 {
                    Text("\(totalItemCount)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.secondary.opacity(0.12))
                        )
                }

                Spacer()

                if totalItemCount > 0 {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        TextField("搜索", text: $vm.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                        if !vm.searchQuery.isEmpty {
                            Button {
                                vm.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .controlBackgroundColor))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
                    )
                    .frame(width: 170)
                }
            }

            if items.isEmpty {
                emptyCard(
                    text: totalItemCount == 0
                        ? "暂无词典记录。正常使用语音输入，遇到专有名词改对后会自动收录到这里，也可在上方快速添加。"
                        : "没有匹配的词条。"
                )
            } else {
                VStack(spacing: 8) {
                    ForEach(items) { item in
                        switch item {
                        case .vocabulary(let entry):
                            vocabularyRow(entry)
                        case .rule(let rule):
                            replacementRow(rule)
                        }
                    }
                }
            }

            if !store.config.dictionary.suppressedAutoLearn.isEmpty {
                HStack(spacing: 6) {
                    Text("已记住 \(store.config.dictionary.suppressedAutoLearn.count) 条不再自动收录的词")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button("清空") {
                        store.update { cfg in
                            DictionaryAutoLearner.clearSuppressedAutoLearn(in: &cfg.dictionary)
                        }
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.top, 2)
                .padding(.horizontal, 4)
            }
        }
    }

    private func vocabularyRow(_ entry: VocabularyEntry) -> some View {
        let contextOnlyLower = Set(entry.contextOnlyAliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        let allAliasesContextOnly = !entry.aliases.isEmpty
            && !contextOnlyLower.isEmpty
            && entry.aliases.allSatisfy { contextOnlyLower.contains($0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
        let someAliasesContextOnly = !allAliasesContextOnly && !contextOnlyLower.isEmpty

        return HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { entry.enabled },
                set: { isOn in
                    store.update { cfg in
                        if let idx = cfg.dictionary.vocabulary.firstIndex(where: { $0.id == entry.id }) {
                            cfg.dictionary.vocabulary[idx].enabled = isOn
                        }
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.word)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(entry.enabled ? .primary : .secondary)
                        .lineLimit(1)

                    if entry.autoLearned {
                        autoBadge()
                    }

                    if !entry.aliases.isEmpty {
                        Text("← \(entry.aliases.joined(separator: ", "))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if allAliasesContextOnly {
                        subtleTag("仅语境提示")
                    } else if someAliasesContextOnly {
                        subtleTag("部分仅语境提示")
                    }
                }

                if !entry.excludeContexts.isEmpty || !entry.phoneticEnabled {
                    HStack(spacing: 6) {
                        if !entry.excludeContexts.isEmpty {
                            Text("排除 \(entry.excludeContexts.joined(separator: "、"))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange.opacity(0.85))
                                .lineLimit(1)
                        }
                        if !entry.phoneticEnabled {
                            Text("仅精确匹配")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }

            Spacer()

            if entry.hitCount > 0 {
                Text("×\(entry.hitCount)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help("已自动纠错 \(entry.hitCount) 次")
            }

            Button {
                store.update { cfg in
                    DictionaryAutoLearner.deleteVocabularyEntry(id: entry.id, in: &cfg.dictionary)
                }
                DictionaryLearnEventLog.shared.recordRemoval(of: entry)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("删除")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .cardStyle()
    }

    private func replacementRow(_ rule: WordReplacementRule) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: Binding(
                get: { rule.enabled },
                set: { isOn in
                    store.update { cfg in
                        if let idx = cfg.dictionary.rules.firstIndex(where: { $0.id == rule.id }) {
                            cfg.dictionary.rules[idx].enabled = isOn
                        }
                    }
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)

            HStack(spacing: 6) {
                Text(rule.source)
                    .font(rule.isRegex ? .system(size: 12.5, design: .monospaced) : .system(size: 13))
                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                    .lineLimit(1)

                Image(systemName: "arrow.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.tertiary)

                Text(rule.target)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(rule.enabled ? .primary : .secondary)
                    .lineLimit(1)

                if rule.autoLearned {
                    autoBadge()
                }
                if rule.isRegex {
                    subtleTag("正则")
                }
                if rule.caseSensitive {
                    subtleTag("大小写")
                }
                if !rule.appDisplayNames.isEmpty {
                    subtleTag("仅 \(rule.appDisplayNames.joined(separator: "、"))")
                }
            }

            Spacer()

            if rule.hitCount > 0 {
                Text("×\(rule.hitCount)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help("已自动纠错 \(rule.hitCount) 次")
            }

            Button {
                store.update { cfg in
                    DictionaryAutoLearner.deleteRule(id: rule.id, in: &cfg.dictionary)
                }
                DictionaryLearnEventLog.shared.recordRemoval(of: rule)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .help("删除")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .cardStyle()
    }

    // MARK: - Helpers

    private func autoBadge() -> some View {
        HStack(spacing: 2) {
            Image(systemName: "sparkles")
                .font(.system(size: 8.5, weight: .medium))
            Text("自动")
                .font(.system(size: 9.5, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.accentColor.opacity(0.10))
        )
        .lineLimit(1)
    }

    private func dictBinding<T>(_ keyPath: WritableKeyPath<DictionaryConfig, T>) -> Binding<T> {
        Binding(
            get: { store.config.dictionary[keyPath: keyPath] },
            set: { newValue in
                store.update { cfg in
                    cfg.dictionary[keyPath: keyPath] = newValue
                }
            }
        )
    }

    private func subtleTag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.12))
            )
            .lineLimit(1)
    }

    private func emptyCard(text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4]))
                    .foregroundStyle(Color.secondary.opacity(0.35))
            )
    }
}

private extension View {
    func cardStyle() -> some View {
        self
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
            )
    }
}
