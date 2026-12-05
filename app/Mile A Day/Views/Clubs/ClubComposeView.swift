import PhotosUI
import SwiftUI

/// What the composer opens as.
enum ClubComposePreset: Identifiable, Hashable {
    case message
    /// `notice`: nil, "cancelled" or "changed".
    case announcement(String?)
    case poll

    var id: String {
        switch self {
        case .message: return "message"
        case .announcement(let notice): return "announcement-\(notice ?? "")"
        case .poll: return "poll"
        }
    }
}

/// Write to the club: a message, or (owners and admins) an announcement or a
/// poll. A photo can go with any of them, or stand alone as a flyer.
struct ClubComposeView: View {
    let club: RunClub
    let canAnnounce: Bool
    let onPosted: (ClubMessage) -> Void

    private enum Kind: String, Hashable { case message, announcement, poll }
    private enum Closing: String, CaseIterable, Identifiable {
        case never, day, threeDays, week
        var id: String { rawValue }
        var title: String {
            switch self {
            case .never: return String(localized: "Stays open")
            case .day: return String(localized: "1 day")
            case .threeDays: return String(localized: "3 days")
            case .week: return String(localized: "1 week")
            }
        }
        var date: Date? {
            switch self {
            case .never: return nil
            case .day: return Date().addingTimeInterval(86_400)
            case .threeDays: return Date().addingTimeInterval(3 * 86_400)
            case .week: return Date().addingTimeInterval(7 * 86_400)
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var kind: Kind
    @State private var notice: String?
    @State private var text = ""
    @State private var options: [String] = ["", ""]
    @State private var allowsSeveral = false
    @State private var closing: Closing = .never
    @State private var pickedItem: PhotosPickerItem?
    @State private var image: UIImage?
    @State private var isPosting = false
    @State private var failure: ClubFailure?
    @FocusState private var textFocused: Bool

    private static let messageMax = 1000
    private static let questionMax = 300
    private static let optionMax = 60
    private static let maxOptions = 6

    init(club: RunClub, preset: ClubComposePreset, canAnnounce: Bool, onPosted: @escaping (ClubMessage) -> Void) {
        self.club = club
        self.canAnnounce = canAnnounce
        self.onPosted = onPosted
        switch preset {
        case .message:
            _kind = State(initialValue: .message)
            _notice = State(initialValue: nil)
        case .announcement(let notice):
            _kind = State(initialValue: canAnnounce ? .announcement : .message)
            _notice = State(initialValue: canAnnounce ? notice : nil)
        case .poll:
            _kind = State(initialValue: canAnnounce ? .poll : .message)
            _notice = State(initialValue: nil)
        }
    }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filledOptions: [String] {
        options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private var textMax: Int { kind == .poll ? Self.questionMax : Self.messageMax }

    private var canPost: Bool {
        guard !isPosting else { return false }
        switch kind {
        case .poll:
            let unique = Set(filledOptions.map { $0.lowercased() })
            return !trimmedText.isEmpty && filledOptions.count >= 2 && unique.count == filledOptions.count
        case .message, .announcement:
            return !trimmedText.isEmpty || image != nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if canAnnounce {
                        MADPillPicker(
                            selection: $kind,
                            options: [
                                .init(id: Kind.message, title: String(localized: "Message")),
                                .init(id: Kind.announcement, title: String(localized: "Announce")),
                                .init(id: Kind.poll, title: String(localized: "Poll")),
                            ]
                        )
                    }
                    if kind == .announcement { noticeChoices }
                    writing
                    if kind == .poll { pollEditor }
                    photo
                    Text(footnote)
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, MADTheme.Spacing.md)
                .padding(.top, MADTheme.Spacing.sm)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isPosting {
                        ProgressView().tint(.white)
                    } else {
                        Button("Post") { Task { await post() } }
                            .fontWeight(.semibold)
                            .disabled(!canPost)
                    }
                }
            }
            .onChange(of: pickedItem) { _, item in
                Task {
                    guard let data = try? await item?.loadTransferable(type: Data.self),
                          let picked = UIImage(data: data) else { return }
                    image = picked
                }
            }
            .onChange(of: kind) { _, new in
                if new != .announcement { notice = nil }
                if text.count > textMax { text = String(text.prefix(textMax)) }
            }
            .onAppear { textFocused = true }
            .interactiveDismissDisabled(isPosting)
            .clubFailureAlert($failure)
        }
        .preferredColorScheme(.dark)
        .madTypeCap(.madCardCap)
    }

    private var title: String {
        switch kind {
        case .message: return String(localized: "New message")
        case .announcement: return String(localized: "New announcement")
        case .poll: return String(localized: "New poll")
        }
    }

    // MARK: Parts

    /// What the announcement is about. One tap marks a run cancelled or changed.
    private var noticeChoices: some View {
        ClubFlowLayout(spacing: 8) {
            noticeChip(String(localized: "General"), "megaphone.fill", nil)
            noticeChip(String(localized: "Run cancelled"), "xmark.octagon.fill", "cancelled")
            noticeChip(String(localized: "Run changed"), "arrow.triangle.2.circlepath", "changed")
        }
    }

    private func noticeChip(_ label: String, _ icon: String, _ value: String?) -> some View {
        let isOn = notice == value
        return Button {
            MADHaptics.tap()
            notice = value
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .accessibilityHidden(true)
                Text(label)
                    .madFont(size: 13, weight: .semibold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
            }
            .foregroundColor(.white.opacity(isOn ? 1 : 0.75))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(Capsule().fill(isOn ? MADTheme.Colors.madRed : Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var placeholder: String {
        switch kind {
        case .poll: return String(localized: "Ask a question. Where should we meet Saturday?")
        case .announcement:
            switch notice {
            case "cancelled": return String(localized: "Which run is off, and why?")
            case "changed": return String(localized: "What's changing? The new time or place.")
            default: return String(localized: "What does the club need to know?")
            }
        case .message: return String(localized: "Say something to the club")
        }
    }

    private var writing: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField(placeholder, text: $text, axis: .vertical)
                .lineLimit(kind == .poll ? 2...5 : 4...12)
                .focused($textFocused)
                .madFont(size: 16, weight: .regular, design: .rounded)
                .foregroundColor(.white)
                .tint(MADTheme.Colors.madRed)
                .onChange(of: text) { _, value in
                    if value.count > textMax { text = String(value.prefix(textMax)) }
                }
            if text.count > textMax - 100 {
                Text("\(text.count)/\(textMax)")
                    .madFont(size: 12, weight: .medium, design: .rounded, monospacedDigit: true)
                    .foregroundColor(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .clubCard()
    }

    private var pollEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(options.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    TextField(String(localized: "Option \(index + 1)"), text: Binding(
                        get: { options[index] },
                        set: { options[index] = String($0.prefix(Self.optionMax)) }
                    ))
                    .madFont(size: 15, weight: .medium, design: .rounded)
                    .foregroundColor(.white)
                    .tint(MADTheme.Colors.madRed)
                    .submitLabel(.next)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.07)))
                    if options.count > 2 {
                        Button {
                            options.remove(at: index)
                        } label: {
                            Image(systemName: "minus.circle.fill")
                                .font(.system(size: 20))
                                .foregroundColor(.white.opacity(0.45))
                                .frame(width: 36, height: 44)
                                .accessibilityLabel("Remove option \(index + 1)")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if options.count < Self.maxOptions {
                Button {
                    MADHaptics.tap()
                    options.append("")
                } label: {
                    Label("Add an option", systemImage: "plus")
                        .madFont(size: 14, weight: .semibold, design: .rounded)
                        .foregroundColor(.white.opacity(0.85))
                        .frame(minHeight: 40)
                }
                .buttonStyle(.plain)
            }
            Divider().overlay(Color.white.opacity(0.08))
            Toggle(isOn: $allowsSeveral) {
                Text("Let people pick more than one")
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .tint(MADTheme.Colors.madRed)
            HStack {
                Text("Voting closes")
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                Spacer(minLength: 8)
                Picker("Voting closes", selection: $closing) {
                    ForEach(Closing.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
                .tint(.white.opacity(0.85))
            }
        }
        .clubCard()
    }

    @ViewBuilder private var photo: some View {
        if let image {
            ZStack(alignment: .topTrailing) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 320)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel("Photo to post")
                Button {
                    self.image = nil
                    pickedItem = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.black.opacity(0.65)))
                        .accessibilityLabel("Remove photo")
                }
                .buttonStyle(.plain)
                .padding(8)
            }
            .clubCard()
        } else {
            PhotosPicker(selection: $pickedItem, matching: .images) {
                HStack(spacing: 8) {
                    Image(systemName: "photo.badge.plus")
                        .font(.system(size: 15, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(kind == .message ? String(localized: "Add a photo") : String(localized: "Add a photo or flyer"))
                        .madFont(size: 15, weight: .semibold, design: .rounded, maxScale: 1.3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(.plain)
        }
    }

    private var footnote: String {
        switch kind {
        case .message:
            return String(localized: "Everyone in \(club.name) can see and reply to this, including members who aren't your friends.")
        case .announcement:
            return String(localized: "Every member is notified, unless they've muted the club.")
        case .poll:
            return String(localized: "Every member is notified and can vote. People see the results after they vote.")
        }
    }

    // MARK: Posting

    private func post() async {
        guard canPost else { return }
        isPosting = true
        defer { isPosting = false }
        var draft = ClubMessageDraft()
        draft.kind = kind.rawValue
        draft.notice = kind == .announcement ? notice : nil
        draft.body = trimmedText
        draft.image = image
        if kind == .poll {
            draft.pollOptions = filledOptions
            draft.pollMulti = allowsSeveral
            draft.pollClosesAt = closing.date
        }
        do {
            let posted = try await ClubService.postMessage(clubId: club.club_id, draft: draft)
            MADHaptics.success()
            onPosted(posted)
            dismiss()
        } catch {
            failure = ClubFailure(error)
        }
    }
}
