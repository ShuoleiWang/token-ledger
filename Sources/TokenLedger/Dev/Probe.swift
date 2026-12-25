import Foundation
import LedgerCore

/// `TokenLedger --probe` syncs both accounts once and prints what diagnostics.log gained: status codes and field names, never content.
/// Run it when a provider changed something. Quit the app first, so that both do not write at once.
@MainActor
enum Probe {
    static func run() async {
        guard let store = try? Store() else { return print("cannot open the database") }
        let before = (try? String(contentsOf: Diagnostics.url, encoding: .utf8))?.count ?? 0
        do { try await ClaudeWeb().sync(store: store) { _ in }; print("claude.ai: ok") } catch { print("claude.ai:", error.localizedDescription) }
        do { try await ChatGPTWeb().sync(store: store) { _ in }; print("ChatGPT: ok") } catch { print("ChatGPT:", error.localizedDescription) }
        do { print("Antigravity:", try await AntigravityQuota.refresh(store) ? "ok" : "not running") } catch { print("Antigravity:", error.localizedDescription) }
        print((try? String(contentsOf: Diagnostics.url, encoding: .utf8)).map { String($0.dropFirst(before)) } ?? "")
    }
}
