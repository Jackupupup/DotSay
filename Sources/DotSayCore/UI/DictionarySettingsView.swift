import SwiftUI
import AppKit
import Combine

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
}

public struct DictionarySettingsView: View {
    @ObservedObject var store: ConfigStore
    @StateObject private var vm = DictionarySettingsViewModel()

    public init(store: ConfigStore) {
        self.store = store
    }

    private var totalItemCount: Int {
        store.config.dictionary.vocabulary.count + store.config.dictionary.rules.count
    }

    private var totalHitCount: Int {
        store.config.dictionary.vocabulary.reduce(0) { $0 + $1.hitCount }
            + store.config.dictionary.rules.reduce(0) { $0 + $1.hitCount }
    }

    private var summaryLine: String {
        if totalItemCount == 0 {
            return "词典仅保存在本机 · 仅在当前句命中时附带候选词辅助 AI 润色，绝不上传整本词典"
        }
        return "本机保存 · 已收录 \(totalItemCount) 条 · 累计纠错 \(totalHitCount) 次 · 仅命中时辅助 AI 润色"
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
                    Text("上屏后用键盘改错字会自动记住，越用越准")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle("", isOn: dictBinding(\.autoLearnEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            Text(summaryLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .cardStyle()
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
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            store.update { cfg in
                                DictionaryAutoLearner.dismissPending(id: candidate.id, in: &cfg.dictionary)
                            }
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
                        ? "暂无词典记录。正常使用语音输入，遇到错字用键盘改对就会自动收录到这里。"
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
        }
    }

    private func vocabularyRow(_ entry: VocabularyEntry) -> some View {
        HStack(spacing: 10) {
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

                    if !entry.aliases.isEmpty {
                        Text("← \(entry.aliases.joined(separator: ", "))")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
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
                    cfg.dictionary.vocabulary.removeAll { $0.id == entry.id }
                }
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
                    cfg.dictionary.rules.removeAll { $0.id == rule.id }
                }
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
