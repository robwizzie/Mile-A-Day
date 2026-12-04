import SwiftUI

/// Plan home: last week in review (`GET /run-plans/weekly-report`, contract
/// v3 §4). What the week was (miles, easy share, zone-2 speed and
/// decoupling trends, effort vs target, readiness) and what the coach
/// decided because of it, each decision with the rule behind it. Renders
/// nothing until the server has a report (an older server answers 404).
struct RunPlanWeeklyReviewCard: View {
    @State private var report: RunPlanV2WeeklyReport?
    @State private var loadedWeek: String?

    /// Last full week's Monday.
    private var week: String? {
        RunPlanV2Date.addingDays(-7, to: RunPlanV2Store.weekStart(of: RunPlanV2Date.todayKey()))
    }

    var body: some View {
        Group {
            if let report {
                card(report)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task(id: week) { await load() }
    }

    private func load() async {
        guard let week, week != loadedWeek else { return }
        loadedWeek = week
        report = try? await RunPlanV2Service.weeklyReport(week: week)
    }

    private func card(_ r: RunPlanV2WeeklyReport) -> some View {
        RPV2Card {
            RPV2Eyebrow(text: String(localized: "Last week in review"), color: RPV2Colors.gold)
            if let summary = r.summary, !summary.isEmpty {
                Text(summary)
                    .madFont(size: 14, design: .rounded)
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            let rows = metricRows(r.metrics)
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(rows, id: \.label) { row in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(row.label)
                                .madFont(size: 12, weight: .bold, design: .rounded)
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Spacer(minLength: 6)
                            Text(row.value)
                                .madFont(size: 12, weight: .heavy, design: .rounded)
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.trailing)
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 10)
            }
            let decisions = r.decisions.compactMap { d -> (String, String?)? in
                guard let text = d.text, !text.isEmpty else { return nil }
                return (text, d.rule_id)
            }
            if !decisions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(decisions.enumerated()), id: \.offset) { _, d in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .madFont(size: 12, maxScale: 1.15)
                                .foregroundStyle(RPV2Colors.green)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            Text(d.1.map { "\(d.0) (\($0))" } ?? d.0)
                                .madFont(size: 13, design: .rounded)
                                .foregroundStyle(.white.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    private struct MetricRow {
        let label: String
        let value: String
    }

    private func metricRows(_ m: RunPlanV2WeeklyMetrics?) -> [MetricRow] {
        guard let m else { return [] }
        let all: [(String, String?)] = [
            (String(localized: "Miles"), m.miles),
            (String(localized: "Easy share"), m.easy_share_pct.map { $0.hasSuffix("%") ? $0 : $0 + "%" }),
            (String(localized: "Zone-2 speed"), m.z2_speed_trend),
            (String(localized: "Decoupling"), m.decoupling_trend),
            (String(localized: "Effort vs target"), m.rpe_vs_target),
            (String(localized: "Readiness"), m.readiness),
        ]
        return all.compactMap { label, value in
            guard let value, !value.isEmpty else { return nil }
            return MetricRow(label: label, value: value)
        }
    }
}
