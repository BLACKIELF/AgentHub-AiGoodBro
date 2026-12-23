import SwiftUI

enum ResetCountdownPresentation {
    enum Kind { case publicForecast, accountWindow }

    /// Always derive the remaining time from the deadline, including after sleep
    /// or a clock correction. A countdown never changes a quota or confirms a reset.
    static func label(deadline: Date?, now: Date, kind: Kind, language: WidgetLanguage, compact: Bool = false) -> String {
        guard let deadline else { return unknown(kind, language: language) }
        let interval = deadline.timeIntervalSince(now)
        guard interval.isFinite, abs(interval) < Double(Int.max) else {
            return unknown(kind, language: language)
        }
        guard interval > 0 else {
            return kind == .publicForecast
                ? language.text("预告时间已到，等待来源确认", "Forecast time reached; awaiting confirmation")
                : compact
                    ? language.text("待更新", "Awaiting update")
                    : language.text("时间已到，等待额度更新", "Time reached; awaiting quota update")
        }
        let duration = MessageNoticeFormat.remaining(until: deadline, now: now)
        return
            (kind == .publicForecast
            ? language.text("预计重置还有 ", "Expected reset in ")
            : compact ? "" : language.text("重置还有 ", "Resets in ")) + duration
    }

    private static func unknown(_ kind: Kind, language: WidgetLanguage) -> String {
        kind == .publicForecast
            ? language.text("时间待公开来源公布", "Time has not yet been announced by the public source")
            : language.text("重置时间未知", "Reset time unknown")
    }
}

/// Home opts into finer updates near reset. Other labels keep their minute cadence.
struct ResetCountdownSchedule: TimelineSchedule {
    let deadline: Date
    var adaptive = false

    func entries(from startDate: Date, mode: Mode) -> some Sequence<Date> {
        sequence(first: startDate) { current in
            let remaining = deadline.timeIntervalSince(current)
            guard remaining > 0 else { return adaptive ? nil : current.addingTimeInterval(60) }
            let step: TimeInterval = adaptive && remaining < 3_600 ? (remaining < 120 ? 1 : 30) : 60
            return remaining <= step ? deadline : current.addingTimeInterval(step)
        }
    }
}

/// Only this small label ticks. It does not refresh the account or its parent page.
struct ResetCountdownText: View {
    let deadline: Date
    let kind: ResetCountdownPresentation.Kind
    let language: WidgetLanguage
    var compact = false
    @Environment(\.workspacePreviewDate) private var previewDate
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if let previewDate {
                label(now: previewDate)
            } else {
                TimelineView(ResetCountdownSchedule(deadline: deadline)) { context in
                    label(now: context.date)
                }
            }
        }
        .accessibilityIdentifier(kind == .publicForecast ? "public-reset-countdown" : "account-reset-countdown")
    }

    private func label(now: Date) -> some View {
        Text(ResetCountdownPresentation.label(deadline: deadline, now: now, kind: kind, language: language, compact: compact))
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(
                kind == .publicForecast && deadline > now
                    ? FixedVisualPalette.statusWarningForeground(colorScheme) : Color.secondary
            )
            .accessibilityLabel(ResetCountdownPresentation.label(deadline: deadline, now: now, kind: kind, language: language))
    }
}
