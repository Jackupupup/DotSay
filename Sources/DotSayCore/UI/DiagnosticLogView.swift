import SwiftUI
import AppKit

public struct DiagnosticLogView: View {
    @ObservedObject private var log = DiagnosticLogStore.shared

    public init() {}

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("遇到未上屏时，复制日志并告诉 AI 大致时间、应用和预期操作。")
                .font(.callout)
            Text("自动保存最近 500 条事件，仅保存在本机；不记录听写正文、输入框内容、网页地址或密钥。发送粘贴不代表已确认上屏。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("复制诊断日志") { SmartPaster.copyOnly(log.report()) }
                Button("导出…") {
                    let panel = NSSavePanel()
                    panel.nameFieldStringValue = "DotSay-diagnostics.txt"
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    do { try log.report().write(to: url, atomically: true, encoding: .utf8) }
                    catch { NSAlert(error: error).runModal() }
                }
                Button("标记刚才未上屏") {
                    if let session = log.events.last?.session {
                        log.record("user_reported_not_inserted", session: session)
                    }
                }.disabled(log.events.isEmpty)
                Spacer()
                Button("清空日志") { log.clear() }
            }
            if log.storageFailed {
                Text("日志文件读写失败；仍可复制当前内存中的记录。")
                    .font(.caption).foregroundStyle(.orange)
            }
            if log.events.isEmpty {
                Spacer()
                Text("暂无日志，使用一次语音输入后会自动记录。")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(log.events.reversed()) { event in
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(event.date.formatted(date: .omitted, time: .standard)) · \(event.stage) · \(event.session.uuidString.prefix(8))")
                                    .font(.system(.caption, design: .monospaced)).bold()
                                Text(event.details.keys.sorted().map { "\($0)=\(event.details[$0] ?? "")" }.joined(separator: "  "))
                                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                            }
                            Divider()
                        }
                    }.textSelection(.enabled)
                }
            }
        }.padding(20)
    }
}
