import SwiftUI

// MARK: - Ask Flamey

/// The plan home chat. On a flexible plan Flamey plans the day here: a
/// `flex_pick` he proposes shows under his reply with Apply / Keep, and a
/// pattern or day note he suggests shows with Save / No thanks. Nothing is
/// saved until the runner taps Save (contract §5, §7).
struct RunPlanChatView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var messages: [RunPlanChatMessage] = []
    /// What each Flamey reply brought, by message id.
    @State private var extras: [UUID: Extras] = [:]
    /// Suggestions left from the check-in, shown under the opening line.
    @State private var opening: [RunPlanCoachSuggestion] = []
    /// Proposal / suggestion id → what the runner chose.
    @State private var decided: [String: Decision] = [:]
    @State private var busyId: String?
    @State private var errorText: String?
    @State private var draft = ""
    @State private var sending = false
    @ObservedObject private var store = RunPlanV2Store.shared

    private struct Extras {
        var proposals: [RunPlanV2Proposal]
        var suggestions: [RunPlanCoachSuggestion]
    }

    private enum Decision { case applied, kept, saved, dismissed }

    private var openingLine: String {
        store.isFlexible
            ? String(localized: "Tell me how you feel and what your week looks like, and I'll plan today.")
            : String(localized: "Ask me anything about your plan: why a run is there, moving a day, how a run went. If something should change, I'll suggest it and you decide.")
    }

    private var shownProposalIds: Set<String> {
        Set(extras.values.flatMap { $0.proposals.map(\.id) })
    }

    private var shownSuggestionIds: Set<String> {
        Set(opening.map(\.id) + extras.values.flatMap { $0.suggestions.map(\.id) })
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        FlameyNote(text: openingLine)
                        ForEach(opening) { s in suggestionCard(s) }
                        ForEach(messages) { m in
                            VStack(alignment: .leading, spacing: 10) {
                                bubble(m)
                                if let extra = extras[m.id] {
                                    ForEach(extra.proposals) { p in proposalCard(p) }
                                    ForEach(extra.suggestions) { s in suggestionCard(s) }
                                }
                            }
                            .id(m.id)
                        }
                        if sending {
                            HStack(spacing: 8) { FlameyAvatar(size: 22); ProgressView().tint(.white) }
                        }
                        if let errorText {
                            RPV2Notice(icon: "exclamationmark.triangle.fill", text: errorText,
                                       tint: RPV2Colors.orange, fill: RPV2Colors.orange.opacity(0.1))
                        }
                        if store.pendingProposals.contains(where: { !shownProposalIds.contains($0.id) }) {
                            RPV2Notice(icon: "sparkles", text: String(localized: "Suggested changes wait on your plan. Nothing changes until you decide."),
                                       tint: RPV2Colors.gold, fill: RPV2Colors.gold.opacity(0.1))
                        }
                    }
                    .padding(16)
                }
                .onChange(of: messages.count) { _, _ in
                    if let last = messages.last { withAnimation { proxy.scrollTo(last.id, anchor: .bottom) } }
                }
            }
            .safeAreaInset(edge: .bottom) { composer }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(String(localized: "Ask Flamey"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(String(localized: "Done")) { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { opening += AppleCoach.shared.takeSuggestions() }
    }

    private func bubble(_ m: RunPlanChatMessage) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if m.role == .flamey { FlameyAvatar(size: 22) } else { Spacer(minLength: 40) }
            Text(m.text)
                .madFont(size: 14, design: .rounded)
                .foregroundStyle(.white)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(m.role == .user ? RPV2Colors.red.opacity(0.35) : Color.white.opacity(0.07)))
                .fixedSize(horizontal: false, vertical: true)
            if m.role == .flamey { Spacer(minLength: 24) }
        }
    }

    // MARK: Cards

    /// A pending `flex_pick`: one of the code's options, picked by Flamey.
    @ViewBuilder
    private func proposalCard(_ p: RunPlanV2Proposal) -> some View {
        let outcome = decided[p.id]
        let pending = store.pendingProposals.contains { $0.id == p.id }
        if outcome != nil || pending {
            RPV2Card(stroke: RPV2Colors.gold.opacity(0.4), radius: 18, padding: 14) {
                Text(p.title ?? String(localized: "Flamey's pick for today"))
                    .madFont(size: 15, weight: .black, design: .rounded)
                    .foregroundStyle(.white)
                    .madBodyLines(3)
                if let reason = p.reason, !reason.isEmpty {
                    Text(reason)
                        .madFont(size: 13, design: .rounded)
                        .foregroundStyle(.white.opacity(0.65))
                        .madBodyLines(5)
                        .padding(.top, 6)
                }
                if !p.changes.isEmpty {
                    VStack(spacing: 6) {
                        ForEach(Array(p.changes.enumerated()), id: \.offset) { _, change in
                            RPV2ChangeRow(change: change)
                        }
                    }
                    .padding(.top, 10)
                }
                if let outcome {
                    outcomeLine(outcome == .applied ? String(localized: "Applied to your plan.")
                                                    : String(localized: "Kept your plan as it was."))
                } else {
                    HStack(spacing: 8) {
                        RPV2Button(title: String(localized: "Apply"), isBusy: busyId == p.id) {
                            Task { await decide(p, apply: true) }
                        }
                        RPV2SecondaryButton(title: String(localized: "Keep")) {
                            Task { await decide(p, apply: false) }
                        }
                    }
                    .disabled(busyId != nil)
                    .padding(.top, 12)
                }
            }
        }
    }

    /// "Save every Thursday as a short, easy day?" — written only on Save.
    private func suggestionCard(_ s: RunPlanCoachSuggestion) -> some View {
        RPV2Card(stroke: RPV2Colors.orange.opacity(0.35), radius: 18, padding: 14) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: s.isPattern ? "repeat" : "calendar")
                    .madFont(size: 14, weight: .bold, maxScale: 1.15)
                    .foregroundStyle(RPV2Colors.orange)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(s.question)
                        .madFont(size: 15, weight: .black, design: .rounded)
                        .foregroundStyle(.white)
                        .madBodyLines(3)
                    if let note = s.note {
                        Text(note)
                            .madFont(size: 13, weight: .medium, design: .rounded)
                            .foregroundStyle(.white.opacity(0.75))
                            .madBodyLines(2)
                    }
                    Text(s.meaning)
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundStyle(.white.opacity(0.55))
                        .madBodyLines(3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let outcome = decided[s.id] {
                outcomeLine(outcome == .saved
                            ? (s.isPattern ? String(localized: "Saved. You can change it in plan settings.")
                                           : String(localized: "Saved for that day."))
                            : String(localized: "Not saved."))
            } else {
                HStack(spacing: 8) {
                    RPV2Button(title: String(localized: "Save"), isBusy: busyId == s.id) {
                        Task { await save(s) }
                    }
                    RPV2SecondaryButton(title: String(localized: "No thanks")) {
                        decided[s.id] = .dismissed
                    }
                }
                .disabled(busyId != nil)
                .padding(.top, 12)
            }
        }
    }

    private func outcomeLine(_ text: String) -> some View {
        Text(text)
            .madFont(size: 13, weight: .bold, design: .rounded)
            .foregroundStyle(.white.opacity(0.6))
            .madBodyLines(2)
            .padding(.top, 10)
    }

    private func decide(_ p: RunPlanV2Proposal, apply: Bool) async {
        busyId = p.id
        errorText = nil
        defer { busyId = nil }
        do {
            if apply { try await store.apply(p) } else { try await store.decline(p) }
            decided[p.id] = apply ? .applied : .kept
            MADHaptics.success()
        } catch let e as RunPlanV2Error {
            errorText = e.message
            if e == .staleProposal { await store.refresh() }
        } catch {
            errorText = RunPlanV2Error.offline.message
        }
    }

    private func save(_ s: RunPlanCoachSuggestion) async {
        busyId = s.id
        errorText = nil
        defer { busyId = nil }
        do {
            try await RunPlanCoach.save(s)
            decided[s.id] = .saved
            MADHaptics.success()
        } catch let e as RunPlanV2Error {
            errorText = e.message
        } catch {
            errorText = RunPlanV2Error.offline.message
        }
    }

    // MARK: Composer

    private var composer: some View {
        HStack(spacing: 8) {
            TextField(String(localized: "Ask Flamey about your plan…"), text: $draft, axis: .vertical)
                .madFont(size: 14, design: .rounded)
                .lineLimit(1...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            Button { send() } label: {
                Circle().fill(RPV2Colors.red).frame(width: 34, height: 34)
                    .overlay(Image(systemName: "paperplane.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(.white))
            }
            .accessibilityLabel(String(localized: "Send"))
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black)
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        let history = messages
        messages.append(RunPlanChatMessage(role: .user, text: text))
        sending = true
        Task {
            let reply = await RunPlanCoach.ask(text, history: history)
            sending = false
            let message = RunPlanChatMessage(role: .flamey, text: reply.text
                ?? String(localized: "I can't answer right now. Your plan is still on, and the rules keep it safe."))
            let shown = shownSuggestionIds
            let picks = reply.proposals.filter { $0.kind == "flex_pick" }
            let offers = reply.suggestions.filter { !shown.contains($0.id) }
            if !picks.isEmpty || !offers.isEmpty {
                extras[message.id] = Extras(proposals: picks, suggestions: offers)
            }
            messages.append(message)
        }
    }
}

// MARK: - Suggestion copy

private extension RunPlanCoachSuggestion {
    var isPattern: Bool {
        if case .pattern = self { return true }
        return false
    }

    var kind: String {
        switch self {
        case .pattern(let p): return p.kind
        case .dayNote(let n): return n.kind
        }
    }

    var note: String? {
        let raw: String?
        switch self {
        case .pattern(let p): raw = p.note
        case .dayNote(let n): raw = n.note
        }
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEMMMd")
        return f
    }()

    /// Contract weekday (0 = Monday) → the phone's weekday name.
    static func weekdayName(_ weekday: Int) -> String {
        let symbols = Calendar.current.standaloneWeekdaySymbols
        guard (0..<7).contains(weekday), symbols.count == 7 else { return "" }
        return symbols[(weekday + 1) % 7]
    }

    var question: String {
        switch self {
        case .pattern(let p):
            let day = Self.weekdayName(p.weekday)
            switch p.kind {
            case "rest": return String(localized: "Save every \(day) as a rest day?")
            case "no_hard": return String(localized: "Save every \(day) as a day without hard runs?")
            default: return String(localized: "Save every \(day) as a short, easy day?")
            }
        case .dayNote(let n):
            let day = RunPlanV2Date.date(from: n.local_date).map { Self.dayFormatter.string(from: $0) } ?? n.local_date
            switch n.kind {
            case "rest": return String(localized: "Make \(day) a rest day?")
            case "no_hard": return String(localized: "Keep hard runs off \(day)?")
            default: return String(localized: "Keep \(day) short and easy?")
            }
        }
    }

    var meaning: String {
        switch kind {
        case "rest": return String(localized: "No run that day. A walk keeps your streak.")
        case "no_hard": return String(localized: "No hard session and no long run.")
        default: return String(localized: "Easy only, 30 minutes at most.")
        }
    }
}
