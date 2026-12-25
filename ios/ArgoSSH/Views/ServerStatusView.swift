import SwiftUI

/// 服务器实时状态区：App 在前台时每 10 秒自动 SSH 拉一次，
/// 切到桌面/后台立即停（不常驻、省电），回前台自动恢复并立即刷一次。
/// 首页卡片和部署页共用。refreshToken 变化时也会立即重拉（首页一键刷新全部）。
struct ServerStatusSection: View {
    let server: ServerProfile
    var refreshToken: Int = 0
    var detailed: Bool = false

    @Environment(\.scenePhase) private var scenePhase
    @State private var status: ServerStatus?
    @State private var errorMessage: String?
    @State private var loading = false
    @State private var localToken = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let status {
                HStack(spacing: 14) {
                    StatusRing(label: "CPU", percent: status.cpuPercent, colors: [.blue, .cyan])
                    StatusRing(label: "内存", percent: status.memPercent, colors: [.purple, .pink])
                    StatusRing(label: "硬盘", percent: status.diskPercent, colors: [.pink, .orange])
                    Spacer()
                    VStack(alignment: .leading, spacing: 3) {
                        Text("↑ \(ServerStatus.formatBytes(status.netTxBytesPerSec))/s")
                            .font(.subheadline.bold())
                            .foregroundStyle(.pink)
                        Text("↓ \(ServerStatus.formatBytes(status.netRxBytesPerSec))/s")
                            .font(.subheadline.bold())
                            .foregroundStyle(.cyan)
                        Text("网络")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    refreshButton
                }
                Text(detailLine(status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(detailed ? nil : 2)
                if detailed {
                    Text("内存 \(ServerStatus.formatKB(status.memUsedKB)) / \(ServerStatus.formatKB(status.memTotalKB)) · 硬盘 \(ServerStatus.formatKB(status.diskUsedKB)) / \(ServerStatus.formatKB(status.diskTotalKB)) · 累计 ↑\(ServerStatus.formatBytes(Double(status.netTxTotalBytes))) ↓\(ServerStatus.formatBytes(Double(status.netRxTotalBytes)))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let errorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                    Spacer()
                    refreshButton
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("正在读取服务器状态…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .task(id: "\(refreshToken + localToken)-\(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                let start = ContinuousClock.now
                await load()
                let elapsed = ContinuousClock.now - start
                let wait = Duration.seconds(10) - elapsed
                if wait > .zero {
                    try? await Task.sleep(for: wait)
                }
            }
        }
    }

    private var refreshButton: some View {
        Button {
            localToken += 1
        } label: {
            if loading {
                ProgressView()
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .buttonStyle(.glass)
        .accessibilityLabel("刷新状态")
    }

    private func detailLine(_ status: ServerStatus) -> String {
        var parts: [String] = []
        if !status.osName.isEmpty { parts.append(status.osName) }
        if status.cores > 0 { parts.append("\(status.cores) 核") }
        parts.append("运行 \(status.uptimeText)")
        parts.append(String(format: "负载 %.2f / %.2f / %.2f", status.load1, status.load5, status.load15))
        return parts.joined(separator: " · ")
    }

    private func load() async {
        guard let password = KeychainStore.password(for: server.id), !password.isEmpty else {
            errorMessage = "没存 SSH 密码，编辑这台服务器填上密码后就能看状态。"
            return
        }
        loading = true
        defer { loading = false }
        do {
            status = try await SSHService.fetchStatus(server: server, password: password)
            errorMessage = nil
        } catch let error as SSHService.StatusError {
            if status == nil { errorMessage = error.message }
        } catch {
            if status == nil { errorMessage = "读取状态失败：\(error.localizedDescription)" }
        }
    }
}

/// 百分比圆环：液态玻璃光晕同色系渐变（蓝青/紫粉/粉橙），
/// 占用 ≥90% 时切红橙渐变提醒，其余时候不搞红绿灯那套。
struct StatusRing: View {
    let label: String
    let percent: Double
    let colors: [Color]

    private var gradient: AngularGradient {
        let stops = percent >= 90 ? [Color.red, Color.orange] : colors
        return AngularGradient(colors: stops + [stops[0]], center: .center)
    }

    var body: some View {
        VStack(spacing: 3) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.12), lineWidth: 6)
                Circle()
                    .trim(from: 0, to: min(max(percent / 100, 0), 1))
                    .stroke(gradient, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: (percent >= 90 ? Color.red : colors[0]).opacity(0.45), radius: 4)
                Text("\(Int(percent.rounded()))%")
                    .font(.caption.bold())
            }
            .frame(width: 52, height: 52)
            .animation(.easeInOut(duration: 0.4), value: percent)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
