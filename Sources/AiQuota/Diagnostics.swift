import Foundation
import AiQuotaCore

/// `AIQUOTA_LOG=1` writes one line per refresh to stderr: when, from where, which numbers.
/// Never logs tokens.
enum Diagnostics {
    static let enabled = ProcessInfo.processInfo.environment["AIQUOTA_LOG"] == "1"

    static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        let time = Date().formatted(date: .omitted, time: .standard)
        FileHandle.standardError.write(Data("[\(time)] \(message())\n".utf8))
    }

    static func describe(_ statuses: [Provider: ProviderStatus]) -> String {
        Provider.allCases.map { provider in
            let status = statuses[provider] ?? ProviderStatus()
            var text = provider.rawValue
            if let snapshot = status.snapshot {
                let levels = snapshot.quotas.map { String(Int($0.usedPercent.rounded())) }.joined(separator: "/")
                text += " \(snapshot.isLive ? "live" : "disk") \(levels)"
            } else {
                text += " no data"
            }
            if let issue = status.issue { text += " issue=\(issue)" }
            return text
        }.joined(separator: " | ")
    }
}
