import Foundation

/// 一台 VPS 的实时状态（SSH 读 /proc 采集，不在服务器装任何东西）。
struct ServerStatus: Equatable {
    var osName: String = ""
    var uptimeSeconds: Int = 0
    var load1: Double = 0
    var load5: Double = 0
    var load15: Double = 0
    var cores: Int = 0
    var cpuPercent: Double = 0
    var memTotalKB: Int = 0
    var memAvailableKB: Int = 0
    var diskTotalKB: Int = 0
    var diskUsedKB: Int = 0
    var netRxBytesPerSec: Double = 0
    var netTxBytesPerSec: Double = 0
    var netRxTotalBytes: Int64 = 0
    var netTxTotalBytes: Int64 = 0

    var memUsedKB: Int { max(memTotalKB - memAvailableKB, 0) }
    var memPercent: Double {
        memTotalKB > 0 ? Double(memUsedKB) / Double(memTotalKB) * 100 : 0
    }
    var diskPercent: Double {
        diskTotalKB > 0 ? Double(diskUsedKB) / Double(diskTotalKB) * 100 : 0
    }

    /// 采集命令：读两次 /proc/stat 和 /proc/net/dev（间隔 1 秒）算 CPU% 和网速，
    /// 其余一次读完。纯 sh 语法，Alpine/Debian/Ubuntu 都能跑，不装任何东西。
    /// net 用 printf %.0f：Debian 的 mawk 对大累计字节数默认科学计数法输出，解析会失败变 0。
    static let probeCommand = """
    os=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")
    [ -z "$os" ] && os=$(uname -sr)
    echo "os=$os"
    echo "uptime=$(cut -d. -f1 /proc/uptime)"
    echo "load=$(cut -d' ' -f1-3 /proc/loadavg)"
    echo "cores=$(grep -c ^processor /proc/cpuinfo)"
    awk '/^MemTotal:/{t=$2} /^MemAvailable:/{a=$2} END{print "mem=" t " " a}' /proc/meminfo
    df -Pk / | awk 'NR==2{print "disk=" $2 " " $3}'
    echo "cpu1=$(head -1 /proc/stat)"
    awk 'NR>2{gsub(":","",$1); if($1!="lo"){rx+=$2; tx+=$10}} END{printf "net1=%.0f %.0f\\n", rx, tx}' /proc/net/dev
    sleep 1
    echo "cpu2=$(head -1 /proc/stat)"
    awk 'NR>2{gsub(":","",$1); if($1!="lo"){rx+=$2; tx+=$10}} END{printf "net2=%.0f %.0f\\n", rx, tx}' /proc/net/dev
    """

    /// 解析 probeCommand 的 key=value 输出。缺字段时对应值保持 0，不报错。
    static func parse(_ output: String) -> ServerStatus {
        var status = ServerStatus()
        var cpu1: [Int64] = []
        var cpu2: [Int64] = []
        var net1: [Int64] = []
        var net2: [Int64] = []

        for line in output.split(separator: "\n") {
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eq])
            let value = String(line[line.index(after: eq)...])
                .trimmingCharacters(in: .whitespaces)
            let numbers = value.split(separator: " ").compactMap { Double($0) }
            switch key {
            case "os":
                status.osName = value
            case "uptime":
                status.uptimeSeconds = Int(numbers.first ?? 0)
            case "load":
                if numbers.count >= 3 {
                    status.load1 = numbers[0]
                    status.load5 = numbers[1]
                    status.load15 = numbers[2]
                }
            case "cores":
                status.cores = Int(numbers.first ?? 0)
            case "mem":
                if numbers.count >= 2 {
                    status.memTotalKB = Int(numbers[0])
                    status.memAvailableKB = Int(numbers[1])
                }
            case "disk":
                if numbers.count >= 2 {
                    status.diskTotalKB = Int(numbers[0])
                    status.diskUsedKB = Int(numbers[1])
                }
            case "cpu1":
                cpu1 = value.split(separator: " ").dropFirst().compactMap { Int64($0) }
            case "cpu2":
                cpu2 = value.split(separator: " ").dropFirst().compactMap { Int64($0) }
            case "net1":
                net1 = value.split(separator: " ").compactMap { Int64($0) }
            case "net2":
                net2 = value.split(separator: " ").compactMap { Int64($0) }
            default:
                break
            }
        }

        // CPU%：两次采样之间非 idle 时间占比（idle 是第 4 列，iowait 第 5 列也算空闲）
        if cpu1.count >= 5, cpu2.count >= 5 {
            let total1 = cpu1.reduce(0, +)
            let total2 = cpu2.reduce(0, +)
            let idle1 = cpu1[3] + cpu1[4]
            let idle2 = cpu2[3] + cpu2[4]
            let totalDiff = total2 - total1
            if totalDiff > 0 {
                let busy = 1.0 - Double(idle2 - idle1) / Double(totalDiff)
                status.cpuPercent = min(max(busy * 100, 0), 100)
            }
        }

        if net1.count >= 2, net2.count >= 2 {
            status.netRxBytesPerSec = Double(max(net2[0] - net1[0], 0))
            status.netTxBytesPerSec = Double(max(net2[1] - net1[1], 0))
            status.netRxTotalBytes = net2[0]
            status.netTxTotalBytes = net2[1]
        }

        return status
    }

    // MARK: - 显示格式

    static func formatBytes(_ bytes: Double) -> String {
        let units = ["B", "K", "M", "G", "T"]
        var value = bytes
        var unit = 0
        while value >= 1024, unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        if unit == 0 { return "\(Int(value)) B" }
        return value >= 100
            ? "\(Int(value.rounded())) \(units[unit])"
            : String(format: "%.1f %@", value, units[unit])
    }

    static func formatKB(_ kb: Int) -> String {
        formatBytes(Double(kb) * 1024)
    }

    var uptimeText: String {
        let days = uptimeSeconds / 86400
        let hours = (uptimeSeconds % 86400) / 3600
        let minutes = (uptimeSeconds % 3600) / 60
        if days > 0 { return "\(days) 天 \(hours) 小时" }
        if hours > 0 { return "\(hours) 小时 \(minutes) 分" }
        return "\(minutes) 分钟"
    }
}
