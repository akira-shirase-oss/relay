import SwiftUI
import RelayCore

/// A round avatar for a session: the agent's mark (Relay's own simple
/// designs, not the vendors' logos), or an icon for a shell, an SSH host or
/// a sandbox, with a status badge in the corner. Static: no endless motion.
struct AgentAvatar: View {
    let session: Session
    var size: CGFloat = 24

    private struct Look { let fill: Color; let ink: Color; let mark: Mark }
    private enum Mark { case text(String), symbol(String) }

    private var agent: Agent? {
        session.activity.agent ?? session.focusedPane?.blocks.last?.agent
    }

    private var look: Look {
        switch agent?.command {
        case "claude": return Look(fill: Color(red: 0.85, green: 0.47, blue: 0.34), ink: .white, mark: .symbol("asterisk"))
        case "codex": return Look(fill: Color(white: 0.06), ink: .white, mark: .symbol("hexagon"))
        case "gemini": return Look(fill: Color(red: 0.30, green: 0.55, blue: 0.96), ink: .white, mark: .symbol("sparkle"))
        case "devin": return Look(fill: Color(red: 0.12, green: 0.62, blue: 0.56), ink: .white, mark: .text("D"))
        case "opencode": return Look(fill: Color(white: 0.85), ink: .black, mark: .text("oc"))
        case "aider": return Look(fill: Color(red: 0.30, green: 0.69, blue: 0.40), ink: .white, mark: .text("Ai"))
        case "cursor-agent": return Look(fill: Color(white: 0.2), ink: .white, mark: .symbol("cursorarrow"))
        case "copilot": return Look(fill: Color(red: 0.55, green: 0.36, blue: 0.86), ink: .white, mark: .text("Co"))
        case "amp", "goose", "qwen": return Look(fill: Color(red: 0.42, green: 0.45, blue: 0.95), ink: .white, mark: .text(agent?.badge ?? "A"))
        default:
            if session.sandboxName != nil { return Look(fill: Color(red: 0.36, green: 0.30, blue: 0.22), ink: .white, mark: .symbol("shippingbox.fill")) }
            if session.remoteHost != nil { return Look(fill: Color(red: 0.20, green: 0.33, blue: 0.42), ink: .white, mark: .symbol("globe")) }
            return Look(fill: Color(white: 0.34), ink: Color(white: 0.92), mark: .symbol("terminal.fill"))
        }
    }

    var body: some View {
        let look = look
        ZStack {
            Circle().fill(look.fill)
            Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            switch look.mark {
            case .text(let t):
                Text(t).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(look.ink)
            case .symbol(let name):
                Image(systemName: name).font(.system(size: size * 0.46, weight: .semibold)).foregroundStyle(look.ink)
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) { badge.offset(x: size * 0.12, y: size * 0.12) }
        .accessibilityLabel(Text("\(agent?.name ?? "Shell"): \(session.activity.label)"))
    }

    /// ✓ done or idle · partial ring working · ! needs you · × failed.
    @ViewBuilder private var badge: some View {
        let d = size * 0.5
        let ring = Color(nsColor: Theme.background)
        // Checks after the last turn take the badge while they matter.
        if session.checksRunning, !isBusy {
            ZStack {
                Circle().fill(Color(white: 0.12))
                Circle().trim(from: 0, to: 0.68)
                    .stroke(Color(nsColor: Theme.accent), style: StrokeStyle(lineWidth: d * 0.2, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(d * 0.2)
            }
            .frame(width: d, height: d).overlay(Circle().stroke(ring, lineWidth: 1.5))
            .help("Running checks")
        } else if let check = session.lastCheck, !isBusy {
            badgeCircle(check.passed ? Color(red: 0.50, green: 0.82, blue: 0.54) : Color(red: 0.94, green: 0.44, blue: 0.42),
                        symbol: check.passed ? "checkmark" : "xmark", d: d)
                .help(check.passed ? "Checks passed" : "Checks failed: \(check.name)")
        } else {
            activityBadge(d: d, ring: ring)
        }
    }

    private var isBusy: Bool {
        switch session.activity { case .agentWorking, .running: true; default: false }
    }

    @ViewBuilder private func activityBadge(d: CGFloat, ring: Color) -> some View {
        switch session.activity {
        case .agentWorking, .running:
            ZStack {
                Circle().fill(Color(white: 0.12))
                Circle().trim(from: 0, to: 0.68)
                    .stroke(session.activity.tint, style: StrokeStyle(lineWidth: d * 0.2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(d * 0.2)
            }
            .frame(width: d, height: d).overlay(Circle().stroke(ring, lineWidth: 1.5))
        case .agentWaiting:
            badgeCircle(Color(red: 0.93, green: 0.73, blue: 0.30), symbol: "exclamationmark", d: d)
        case .agentDone:
            badgeCircle(Color(white: 0.12), symbol: "checkmark", d: d, ink: Color(red: 0.50, green: 0.82, blue: 0.54))
        case .exited:
            badgeCircle(Color(white: 0.4), symbol: "xmark", d: d)
        case .idle:
            if let code = session.focusedPane?.blocks.last?.exitCode, code != 0 {
                badgeCircle(Color(red: 0.94, green: 0.44, blue: 0.42), symbol: "xmark", d: d)
            } else if session.focusedPane?.blocks.isEmpty == false {
                badgeCircle(Color(white: 0.12), symbol: "checkmark", d: d, ink: Color(red: 0.50, green: 0.82, blue: 0.54))
            }
        }
    }

    private func badgeCircle(_ fill: Color, symbol: String, d: CGFloat, ink: Color = .black) -> some View {
        Circle().fill(fill)
            .overlay(Image(systemName: symbol).font(.system(size: d * 0.55, weight: .heavy)).foregroundStyle(ink))
            .frame(width: d, height: d)
            .overlay(Circle().stroke(Color(nsColor: Theme.background), lineWidth: 1.5))
    }
}
