import SwiftUI
import os

/// The menu-bar panel: a live dashboard over coordinator state plus the same
/// controls the right-click menu offers. Hosted in an NSPopover by
/// MenuBarController and recreated on every open, so the 1 s countdown timer
/// lives only while the panel is visible.
struct PanelView: View {
    @ObservedObject var status: StatusPublisher
    let coordinator: AppCoordinator
    let loginItem: LoginItemManager

    /// Idle seconds for the sleep countdown, refreshed every second the panel
    /// is open (one CGEventSource read per tick — negligible).
    @State private var idleSeconds: TimeInterval = 0
    /// Wall clock for the holding elapsed counter; refreshed with the tick.
    @State private var now = Date()
    /// SMAppService state, read on appear and after each toggle attempt.
    @State private var launchAtLogin = false

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private static let relativeFormatter = RelativeDateTimeFormatter()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            countdownCard
            statRows
            Divider()
            controls
        }
        .padding(16)
        .frame(width: 320)
        .onAppear {
            launchAtLogin = loginItem.isEnabled
            idleSeconds = coordinator.clock.secondsSinceLastInput()
        }
        .onReceive(tick) { _ in
            idleSeconds = coordinator.clock.secondsSinceLastInput()
            now = Date()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: status.state.holdsAssertion ? "cup.and.saucer" : "moon")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(stateColor)
                        .frame(width: 8, height: 8)
                    Text(status.state.localizedTitle)
                        .font(.headline)
                }
                Text(stateDescription)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var stateColor: Color {
        switch status.state {
        case .active, .holding: return .green
        case .arming, .checking: return .blue
        case .releasing, .inputOnly: return .orange
        case .idle, .paused, .disabled, .screenOff: return .gray
        }
    }

    private var stateDescription: String {
        let key: String
        switch status.state {
        case .active: key = "panel.desc.active"
        case .arming: key = "panel.desc.arming"
        case .checking: key = "panel.desc.checking"
        case .holding: key = "panel.desc.holding"
        case .releasing: key = "panel.desc.releasing"
        case .idle: key = "panel.desc.idle"
        case .inputOnly: key = "panel.desc.inputOnly"
        case .paused: key = "panel.desc.paused"
        case .disabled: key = "panel.desc.disabled"
        case .screenOff: key = "panel.desc.screenOff"
        }
        return NSLocalizedString(key, comment: "")
    }

    // MARK: - Countdown

    /// One progress card whose meaning follows the state: while holding (a face
    /// was detected and the display is being kept awake) it counts down to the
    /// re-check; otherwise it counts down the system's own display-sleep timer.
    /// Hidden where a countdown is meaningless or unknowable.
    @ViewBuilder
    private var countdownCard: some View {
        if status.state == .holding, let since = status.holdingSince {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(String(format: NSLocalizedString("panel.reassessIn.format", comment: ""),
                                mmss(max(0, coordinator.timing.reassessInterval - now.timeIntervalSince(since)))))
                        .font(.subheadline.monospacedDigit())
                    Spacer()
                    Text(NSLocalizedString("panel.holdingNote", comment: ""))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: progressClamped(now.timeIntervalSince(since) / coordinator.timing.reassessInterval))
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        } else if showsSleepCountdown {
            VStack(alignment: .leading, spacing: 6) {
                Text(String(format: NSLocalizedString("panel.timeToSleep.format", comment: ""),
                            mmss(max(0, status.displaySleepSeconds - idleSeconds))))
                    .font(.subheadline.monospacedDigit())
                ProgressView(value: progressClamped(idleSeconds / status.displaySleepSeconds))
            }
            .padding(12)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var showsSleepCountdown: Bool {
        guard status.displaySleepSeconds > 0 else { return false }
        switch status.state {
        case .paused, .disabled, .screenOff:
            return false
        default:
            return true
        }
    }

    private func progressClamped(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    private func mmss(_ interval: TimeInterval) -> String {
        let seconds = Int(interval.rounded())
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Stats

    private var statRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            statRow("panel.stat.lastCheck", lastCheckValue)
            statRow("panel.stat.displaySleep", displaySleepValue)
            statRow("panel.stat.interceptions", String(status.interceptionCount))
        }
        .font(.subheadline)
    }

    private func statRow(_ labelKey: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(NSLocalizedString(labelKey, comment: ""))
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
    }

    private var lastCheckValue: String {
        guard let date = status.lastCheckDate else {
            return NSLocalizedString("panel.value.none", comment: "")
        }
        let relative = Self.relativeFormatter.localizedString(for: date, relativeTo: now)
        let outcomeKey: String?
        switch status.lastCheckOutcome {
        case .faceDetected: outcomeKey = "lastCheck.faceDetected"
        case .noFace: outcomeKey = "lastCheck.noFace"
        case .inconclusive: outcomeKey = "lastCheck.inconclusive"
        case .none: outcomeKey = nil
        }
        guard let outcomeKey else { return relative }
        return String(format: NSLocalizedString("panel.combined.format", comment: ""),
                      relative, NSLocalizedString(outcomeKey, comment: ""))
    }

    private var displaySleepValue: String {
        let seconds = status.displaySleepSeconds
        if seconds <= 0 { return NSLocalizedString("panel.value.never", comment: "") }
        let minutes = Int(seconds / 60)
        if minutes >= 1 {
            return String(format: NSLocalizedString("panel.value.minutes", comment: ""), minutes)
        }
        return String(format: NSLocalizedString("panel.value.seconds", comment: ""), Int(seconds))
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                coordinator.forceCheck()
            } label: {
                Text(NSLocalizedString("menu.runCheckNow", comment: ""))
                    .frame(maxWidth: .infinity)
            }
            .disabled(!canRunCheck)

            Toggle(NSLocalizedString("panel.checkingToggle", comment: ""), isOn: checkingBinding)
            Toggle(NSLocalizedString("menu.launchAtLogin", comment: ""), isOn: launchAtLoginBinding)
        }
    }

    /// Mirrors the state machine's .forceCheck gating: a manual check only
    /// does something from the pollable states.
    private var canRunCheck: Bool {
        switch status.state {
        case .active, .arming, .holding, .releasing, .idle:
            return true
        case .checking, .inputOnly, .paused, .disabled, .screenOff:
            return false
        }
    }

    private var checkingBinding: Binding<Bool> {
        Binding(
            get: { status.state != .disabled },
            set: { coordinator.setCheckingEnabled($0) }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { launchAtLogin },
            set: { newValue in
                do {
                    try loginItem.setEnabled(newValue)
                } catch {
                    Logger.attention.error("Failed to toggle launch at login: \(error.localizedDescription, privacy: .public)")
                }
                // Reflect the real system status either way (revert on failure).
                launchAtLogin = loginItem.isEnabled
            }
        )
    }
}
