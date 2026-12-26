import SwiftUI
import AppKit

public struct DiagnosticLogView: View {
    @ObservedObject private var log = DiagnosticLogStore.shared

    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button("复制日志") { SmartPaster.copyOnly(log.report()) }
                    .controlSize(.small)
                Button("导出…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "DotSay-diagnostics.txt"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try log.report().write(to: url, atomically: true, encoding: .utf8) }
                    catch { NSAlert(error: error).runModal() }
                }
                .controlSize(.small)
                Button("标记未上屏") {
                    if let session = log.events.last?.session {
                        log.record("user_reported_not_inserted", session: session)
                    }
                }
                .controlSize(.small)
                .disabled(log.events.isEmpty)

                Spacer()

                Text("\(log.events.count) 条")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Button("清空") { log.clear() }
                    .controlSize(.small)
                    .disabled(log.events.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            if log.storageFailed {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                    Text("日志文件读写失败；仍可复制当前内存中的记录。")
                        .font(.caption)
                    Spacer()
                }
                .foregroundStyle(.orange)
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                Divider()
            }

            if log.events.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.system(size: 28, weight: .regular))
                        .foregroundStyle(.tertiary)
                    Text("暂无日志")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Text("使用一次语音输入后会自动记录。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(log.events.reversed()) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(event.date.formatted(date: .omitted, time: .standard))
                                    .foregroundStyle(.secondary)
                                Text(event.stage)
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.primary)
                                Text(String(event.session.uuidString.prefix(8)))
                                    .foregroundStyle(.tertiary)
                            }
                            .font(.system(.caption, design: .monospaced))

                            if !event.details.isEmpty {
                                Text(event.details.keys.sorted().map { "\($0)=\(event.details[$0] ?? "")" }.joined(separator: "  "))
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .textSelection(.enabled)
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.inset)
            }

            Divider()

            HStack {
                Text("仅保存在本机（最近 500 条）· 不记录听写正文、输入框内容、网址或密钥")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }
}
