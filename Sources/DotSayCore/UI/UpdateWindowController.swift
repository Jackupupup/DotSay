import AppKit
import SwiftUI

@MainActor
public final class UpdateWindowController {
    private var window: NSWindow?
    private let updateChecker: UpdateChecker
    private let appUpdater: AppUpdater

    public init(
        updateChecker: UpdateChecker? = nil,
        appUpdater: AppUpdater? = nil
    ) {
        self.updateChecker = updateChecker ?? .shared
        self.appUpdater = appUpdater ?? .shared
    }

    public func show() {
        if let window = window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = UpdateWindowView(
            updateChecker: updateChecker,
            appUpdater: appUpdater,
            onClose: { [weak self] in
                self?.close()
            }
        )
        let hosting = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hosting)
        window.title = "软件更新"
        window.styleMask = [.titled, .closable]
        window.setContentSize(NSSize(width: 460, height: 380))
        window.isReleasedWhenClosed = false
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func showAndCheck() {
        show()
        if case .idle = appUpdater.installState, updateChecker.availableRelease == nil {
            updateChecker.checkForUpdates(userInitiated: true)
        }
    }

    public func showAndStartUpdate(for release: AppReleaseInfo) {
        show()
        appUpdater.startUpdate(for: release)
    }

    public func close() {
        window?.close()
    }
}

private struct UpdateWindowView: View {
    @ObservedObject var updateChecker: UpdateChecker
    @ObservedObject var appUpdater: AppUpdater
    var onClose: () -> Void

    private static let releaseDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    var body: some View {
        VStack(spacing: 0) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 22)
                .padding(.vertical, 20)

            Divider()

            footer
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .frame(width: 460, height: 380)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder
    private var content: some View {
        switch appUpdater.installState {
        case .downloading(let release, let progress, let bytesReceived, let totalBytes):
            downloadingView(
                release: release,
                progress: progress,
                bytesReceived: bytesReceived,
                totalBytes: totalBytes
            )
        case .verifying(let release, let stageDescription):
            verifyingView(release: release, stageDescription: stageDescription)
        case .readyToInstall(let prepared):
            readyToInstallView(prepared: prepared)
        case .installing(let prepared):
            installingView(prepared: prepared)
        case .failed(let release, let message):
            failedView(release: release, message: message)
        case .idle:
            checkerContentView
        }
    }

    @ViewBuilder
    private var checkerContentView: some View {
        switch updateChecker.state {
        case .idle, .checking:
            centeredStatusView(
                title: "正在检查更新…",
                subtitle: "正在连接 GitHub Releases 查询 DotSay 最新版本，请稍候。",
                showSpinner: true,
                icon: nil,
                iconColor: .accentColor
            )
        case .upToDate:
            centeredStatusView(
                title: "当前已是最新版本",
                subtitle: "DotSay \(AppMetadata.formattedVersion) 已是最新发布的版本。",
                showSpinner: false,
                icon: "checkmark.circle.fill",
                iconColor: .green
            )
        case .updateAvailable(let release):
            updateAvailableView(release: release)
        case .failed(let message):
            centeredStatusView(
                title: "检查更新失败",
                subtitle: message,
                showSpinner: false,
                icon: "exclamationmark.triangle.fill",
                iconColor: .orange
            )
        }
    }

    private func appHeader(title: String, subtitle: String, badgeIcon: String? = nil, badgeColor: Color = .green) -> some View {
        HStack(spacing: 14) {
            ZStack(alignment: .bottomTrailing) {
                if let icon = AppMetadata.appIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 52, height: 52)
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(width: 52, height: 52)
                }
                if let badgeIcon {
                    Image(systemName: badgeIcon)
                        .font(.system(size: 16))
                        .foregroundStyle(badgeColor)
                        .background(
                            Circle()
                                .fill(Color(nsColor: .windowBackgroundColor))
                                .padding(1)
                        )
                        .offset(x: 3, y: 3)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
    }

    private func centeredStatusView(
        title: String,
        subtitle: String,
        showSpinner: Bool,
        icon: String?,
        iconColor: Color
    ) -> some View {
        VStack(spacing: 14) {
            Spacer()
            if showSpinner {
                ProgressView()
                    .controlSize(.large)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: 42))
                    .foregroundStyle(iconColor)
            }
            Text(title)
                .font(.system(size: 16, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            Spacer()
        }
    }

    private func updateAvailableView(release: AppReleaseInfo) -> some View {
        let metaParts = makeReleaseMetaParts(for: release)
        return VStack(alignment: .leading, spacing: 14) {
            appHeader(
                title: "发现新版本 DotSay v\(release.version)",
                subtitle: metaParts.joined(separator: " · ")
            )

            releaseNotesCard(release.releaseNotes)
        }
    }

    private func downloadingView(
        release: AppReleaseInfo,
        progress: Double?,
        bytesReceived: Int64,
        totalBytes: Int64?
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            appHeader(
                title: "正在下载 DotSay v\(release.version)…",
                subtitle: "下载完成后将自动校验文件完整性与代码签名。"
            )

            VStack(alignment: .leading, spacing: 10) {
                if let progress {
                    ProgressView(value: progress, total: 1.0)
                        .progressViewStyle(.linear)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }

                HStack {
                    Text(formatBytesProgress(bytesReceived: bytesReceived, totalBytes: totalBytes))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let progress {
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
            )

            Text("下载期间可以关闭此窗口，更新任务会在后台继续，随时可从菜单栏重新打开查看进度。")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()
        }
    }

    private func verifyingView(release: AppReleaseInfo, stageDescription: String) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            appHeader(
                title: "正在准备更新…",
                subtitle: "DotSay v\(release.version) 下载已完成，正在执行安全检查。"
            )

            HStack(spacing: 12) {
                ProgressView()
                    .controlSize(.small)
                Text(stageDescription)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.secondary.opacity(0.16), lineWidth: 1)
            )

            Spacer()
        }
    }

    private func readyToInstallView(prepared: PreparedUpdate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            appHeader(
                title: "DotSay v\(prepared.release.version) 已准备就绪",
                subtitle: "安装包已通过完整性与签名检查，点击下方按钮立即替换并重启。",
                badgeIcon: "checkmark.circle.fill",
                badgeColor: .green
            )

            releaseNotesCard(prepared.release.releaseNotes)

            noticeCard(for: prepared)
        }
    }

    private func installingView(prepared: PreparedUpdate) -> some View {
        VStack(spacing: 14) {
            Spacer()
            ProgressView()
                .controlSize(.large)
            Text("正在安装并重启 DotSay…")
                .font(.system(size: 16, weight: .semibold))
            Text("正在将应用更新至 v\(prepared.release.version)，稍后会自动重新打开。")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Spacer()
        }
    }

    private func failedView(release: AppReleaseInfo?, message: String) -> some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text(release.map { "更新至 v\($0.version) 失败" } ?? "更新失败")
                .font(.system(size: 16, weight: .semibold))
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Spacer()
        }
    }

    private func releaseNotesCard(_ notes: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("更新内容")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            ScrollView {
                Text(notes.isEmpty ? "包含性能改进与问题修复。" : notes)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.secondary.opacity(0.07))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.12), lineWidth: 1)
            )
        }
    }

    @ViewBuilder
    private func noticeCard(for prepared: PreparedUpdate) -> some View {
        let notice: (icon: String, color: Color, text: String) = {
            switch prepared.signatureCompatibility {
            case .preserved:
                return (
                    "checkmark.shield.fill",
                    .green,
                    "签名身份一致，更新后系统权限将自动保留。"
                )
            case .upgradedToSigned:
                return (
                    "checkmark.shield.fill",
                    .accentColor,
                    "此版本已升级为正式开发者签名，更新重启后只需确认一次权限，后续版本即可自动保留。"
                )
            case .requiresPermissionRegrant(let reason):
                return (
                    "exclamationmark.circle.fill",
                    .orange,
                    "\(reason) 重启后若权限失效，DotSay 会自动弹出引导窗口协助恢复。"
                )
            }
        }()

        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: notice.icon)
                    .font(.system(size: 12.5))
                    .foregroundStyle(notice.color)
                    .padding(.top, 1)
                Text(notice.text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if prepared.requiresLocationSwitchToApplications {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "folder.badge.gearshape")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.top, 1)
                    Text("将自动安装到「\(prepared.targetAppURL.path)」。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(notice.color.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(notice.color.opacity(0.22), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var footer: some View {
        switch appUpdater.installState {
        case .downloading, .verifying:
            HStack {
                Spacer()
                Button("取消") {
                    appUpdater.cancelUpdate()
                }
            }
        case .readyToInstall:
            HStack {
                Button("稍后") {
                    onClose()
                }
                Spacer()
                Button("安装并重启应用") {
                    appUpdater.installAndRelaunch()
                }
                .buttonStyle(.borderedProminent)
            }
        case .installing:
            HStack {
                Spacer()
                Button("安装中…") {}
                    .disabled(true)
            }
        case .failed(let release, _):
            HStack(spacing: 8) {
                Button("前往 GitHub 下载") {
                    if let release {
                        updateChecker.openReleasePage(for: release)
                    } else {
                        NSWorkspace.shared.open(AppMetadata.releasesURL)
                    }
                }
                Spacer()
                Button("关闭") {
                    appUpdater.discardPreparedUpdate()
                    onClose()
                }
                if let release, release.downloadURL != nil, release.assetFormat != nil {
                    Button("重试") {
                        appUpdater.startUpdate(for: release)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        case .idle:
            idleFooter
        }
    }

    @ViewBuilder
    private var idleFooter: some View {
        switch updateChecker.state {
        case .idle, .checking:
            HStack {
                Spacer()
                Button("关闭") {
                    onClose()
                }
            }
        case .upToDate:
            HStack {
                Spacer()
                Button("好") {
                    onClose()
                }
                .buttonStyle(.borderedProminent)
            }
        case .updateAvailable(let release):
            HStack(spacing: 8) {
                Button("查看发布页") {
                    updateChecker.openReleasePage(for: release)
                }
                Spacer()
                Button("稍后") {
                    onClose()
                }
                if release.downloadURL != nil, release.assetFormat != nil {
                    Button("立即更新") {
                        appUpdater.startUpdate(for: release)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("前往下载") {
                        updateChecker.openDownloadOrReleasePage(for: release)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        case .failed:
            HStack(spacing: 8) {
                Button("打开 GitHub Releases") {
                    NSWorkspace.shared.open(AppMetadata.releasesURL)
                }
                Spacer()
                Button("关闭") {
                    onClose()
                }
                Button("重试") {
                    updateChecker.checkForUpdates(userInitiated: true)
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private func makeReleaseMetaParts(for release: AppReleaseInfo) -> [String] {
        var parts = ["当前 \(AppMetadata.formattedVersion) → 最新 v\(release.version)"]
        if let size = release.formattedAssetSize {
            parts.append(size)
        }
        if let publishedAt = release.publishedAt {
            parts.append("发布于 \(Self.releaseDateFormatter.string(from: publishedAt))")
        }
        return parts
    }

    private func formatBytesProgress(bytesReceived: Int64, totalBytes: Int64?) -> String {
        let receivedText = ByteCountFormatter.string(fromByteCount: max(0, bytesReceived), countStyle: .file)
        if let totalBytes, totalBytes > 0 {
            let totalText = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(receivedText) / \(totalText)"
        }
        return "已下载 \(receivedText)"
    }
}
