import SwiftUI
import PhotosUI

/// Start a club, or edit one you own. One scrolling page: the questions are
/// few, and seeing them together is what makes a club quick to set up.
struct ClubEditorView: View {
    enum Mode {
        case create
        case edit(RunClub)
    }

    let mode: Mode
    /// Edit only: the club was closed from here.
    var onClosed: (() -> Void)? = nil
    let onSaved: (RunClub) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var about: String
    @State private var style: String
    @State private var activity: String
    @State private var joinPolicy: String
    @State private var isListed: Bool
    @State private var membersCanInvite: Bool
    @State private var membersCanPost: Bool
    @State private var tags: Set<String>
    @State private var place: String

    @State private var pickedItem: PhotosPickerItem?
    @State private var pickedImage: UIImage?
    @State private var isSaving = false
    @State private var failure: ClubFailure?
    @State private var confirmClose = false
    @FocusState private var focused: Bool

    init(mode: Mode, onClosed: (() -> Void)? = nil, onSaved: @escaping (RunClub) -> Void) {
        self.mode = mode
        self.onClosed = onClosed
        self.onSaved = onSaved
        let club: RunClub? = { if case .edit(let c) = mode { return c } else { return nil } }()
        _name = State(initialValue: club?.name ?? "")
        _about = State(initialValue: club?.description ?? "")
        _style = State(initialValue: club?.style ?? "anytime")
        _activity = State(initialValue: club?.activity ?? "both")
        _joinPolicy = State(initialValue: club?.join_policy ?? "open")
        _isListed = State(initialValue: (club?.visibility ?? "public") == "public")
        _membersCanInvite = State(initialValue: club?.members_can_invite ?? true)
        _membersCanPost = State(initialValue: club?.members_can_post ?? true)
        _tags = State(initialValue: Set(club?.tags ?? []))
        _place = State(initialValue: club?.home_label ?? "")
    }

    private var editing: RunClub? { if case .edit(let c) = mode { return c } else { return nil } }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { trimmedName.count >= 3 && !isSaving }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    photoAndName
                    section(String(localized: "How does the club run?")) {
                        ForEach(ClubCopy.styles, id: \.self) { value in
                            choice(ClubCopy.style(value), ClubCopy.styleDetail(value), ClubCopy.styleIcon(value),
                                   isOn: style == value) { style = value }
                        }
                        if style == "in_person" { placeField }
                    }
                    section(String(localized: "What do you do?")) {
                        HStack(spacing: 8) {
                            ForEach(ClubCopy.activities, id: \.self) { value in
                                pill(activityTitle(value), isOn: activity == value) { activity = value }
                            }
                        }
                    }
                    section(String(localized: "Who can join?")) {
                        ForEach(ClubCopy.joinPolicies, id: \.self) { value in
                            choice(ClubCopy.joinPolicy(value), ClubCopy.joinPolicyDetail(value), joinIcon(value),
                                   isOn: joinPolicy == value) { joinPolicy = value }
                        }
                        toggle(String(localized: "Show in Find a club"),
                               String(localized: "Off: only people with the link or an invite can find it."),
                               $isListed)
                        toggle(String(localized: "Members can invite friends"),
                               String(localized: "Off: only owners and admins can invite."),
                               $membersCanInvite)
                        toggle(String(localized: "Members can post in Updates"),
                               String(localized: "Off: only owners and admins post. Members can still reply and vote."),
                               $membersCanPost)
                    }
                    section(String(localized: "Who's it for? (up to \(ClubCopy.maxTags))")) {
                        ClubFlowLayout(spacing: 8) {
                            ForEach(ClubCopy.tags, id: \.self) { tag in
                                pill(ClubCopy.tag(tag), isOn: tags.contains(tag)) { toggleTag(tag) }
                                    .opacity(!tags.contains(tag) && tags.count >= ClubCopy.maxTags ? 0.4 : 1)
                            }
                        }
                    }
                    if editing == nil { rulesNote }
                    if let club = editing, club.isOfficial != true { closeButton }
                }
                .padding(.horizontal, MADTheme.Spacing.md)
                .padding(.top, MADTheme.Spacing.sm)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(MADTheme.Colors.appBackgroundGradient.ignoresSafeArea())
            .navigationTitle(editing == nil ? "Start a club" : "Edit club")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView().tint(.white)
                    } else {
                        Button(editing == nil ? "Create" : "Save") { Task { await save() } }
                            .fontWeight(.semibold)
                            .disabled(!canSave)
                    }
                }
            }
            .onChange(of: pickedItem) { _, item in
                Task {
                    guard let data = try? await item?.loadTransferable(type: Data.self),
                          let image = UIImage(data: data) else { return }
                    pickedImage = image
                }
            }
            .confirmationDialog("Close this club?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Close club", role: .destructive) { Task { await close() } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It disappears for every member and can't be reopened from the app.")
            }
            .clubFailureAlert($failure)
        }
        .preferredColorScheme(.dark)
        .madTypeCap(.madCardCap)
        .interactiveDismissDisabled(isSaving)
    }

    // MARK: - Pieces

    private var photoAndName: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                PhotosPicker(selection: $pickedItem, matching: .images) {
                    ZStack(alignment: .bottomTrailing) {
                        photo
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        Image(systemName: "camera.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(MADTheme.Colors.madRed))
                            .padding(.trailing, -4)
                            .padding(.bottom, -4)
                    }
                    .accessibilityLabel("Choose a club photo")
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: $name, prompt: Text("Club name").foregroundColor(.white.opacity(0.4)))
                        .madFont(size: 20, weight: .bold, design: .rounded)
                        .foregroundColor(.white)
                        .textInputAutocapitalization(.words)
                        .focused($focused)
                        .onChange(of: name) { _, value in
                            if value.count > ClubCopy.nameMax { name = String(value.prefix(ClubCopy.nameMax)) }
                        }
                    Text("3 to \(ClubCopy.nameMax) characters")
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.5))
                }
            }
            TextField(
                "", text: $about,
                prompt: Text("What's the club about?").foregroundColor(.white.opacity(0.4)),
                axis: .vertical
            )
            .madFont(size: 15, weight: .medium, design: .rounded)
            .foregroundColor(.white)
            .lineLimit(3...8)
            .onChange(of: about) { _, value in
                if value.count > ClubCopy.descriptionMax { about = String(value.prefix(ClubCopy.descriptionMax)) }
            }
        }
        .clubCard()
    }

    @ViewBuilder private var photo: some View {
        if let pickedImage {
            Image(uiImage: pickedImage).resizable().scaledToFill()
        } else if let club = editing {
            ClubAvatar(club: club, size: 72)
        } else {
            ZStack {
                Color.white.opacity(0.08)
                Image(systemName: "person.3.fill")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
            }
        }
    }

    private var placeField: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("", text: $place, prompt: Text("Area you meet in (optional)").foregroundColor(.white.opacity(0.4)))
                .madFont(size: 15, weight: .medium, design: .rounded)
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .frame(minHeight: 46)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.07)))
            Text("A neighbourhood or park, not an address. Everyone who can see the club sees this.")
                .madFont(size: 12, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var rulesNote: some View {
        Text("Clubs follow the Mile A Day community rules. As the owner you can remove posts and members, and anyone can report a club.")
            .madFont(size: 12, weight: .medium, design: .rounded)
            .foregroundColor(.white.opacity(0.5))
            .fixedSize(horizontal: false, vertical: true)
    }

    private var closeButton: some View {
        Button(role: .destructive) {
            confirmClose = true
        } label: {
            Text("Close club")
                .madFont(size: 15, weight: .semibold, design: .rounded, maxScale: 1.3)
                .foregroundColor(MADTheme.Colors.madRed)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
        }
        .buttonStyle(.plain)
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ClubSectionLabel(title: title)
            content()
        }
    }

    private func choice(
        _ title: String, _ detail: String, _ icon: String, isOn: Bool, action: @escaping () -> Void
    ) -> some View {
        Button {
            MADHaptics.tap()
            focused = false
            action()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(isOn ? MADTheme.Colors.madRed : .white.opacity(0.6))
                    .frame(width: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .madFont(size: 15, weight: .bold, design: .rounded)
                        .foregroundColor(.white)
                    Text(detail)
                        .madFont(size: 13, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundColor(isOn ? MADTheme.Colors.madRed : .white.opacity(0.25))
                    .accessibilityHidden(true)
            }
            .padding(DashboardCardSurface.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardCardSurface(style: .fun))
            .overlay(
                RoundedRectangle(cornerRadius: DashboardCardSurface.radius, style: .continuous)
                    .strokeBorder(isOn ? MADTheme.Colors.madRed.opacity(0.7) : Color.clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func pill(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            Text(title)
                .madFont(size: 14, weight: .semibold, design: .rounded, maxScale: 1.3)
                .lineLimit(1)
                .foregroundColor(isOn ? .white : .white.opacity(0.75))
                .padding(.horizontal, 14)
                .frame(minHeight: 38)
                .background(Capsule().fill(isOn ? MADTheme.Colors.madRed : Color.white.opacity(0.07)))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ title: String, _ detail: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                Text(detail)
                    .madFont(size: 12, weight: .medium, design: .rounded)
                    .foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .tint(MADTheme.Colors.madRed)
        .clubCard()
    }

    private func activityTitle(_ value: String) -> String {
        switch value {
        case "run": return String(localized: "Run")
        case "walk": return String(localized: "Walk")
        default: return String(localized: "Both")
        }
    }

    private func joinIcon(_ value: String) -> String {
        switch value {
        case "request": return "hand.raised.fill"
        case "invite_only": return "envelope.fill"
        default: return "door.left.hand.open"
        }
    }

    private func toggleTag(_ tag: String) {
        if tags.contains(tag) {
            tags.remove(tag)
        } else if tags.count < ClubCopy.maxTags {
            tags.insert(tag)
        }
    }

    // MARK: - Saving

    private var fields: [String: Any] {
        var out: [String: Any] = [
            "name": trimmedName,
            "description": about.trimmingCharacters(in: .whitespacesAndNewlines),
            "style": style,
            "activity": activity,
            "join_policy": joinPolicy,
            "visibility": isListed ? "public" : "unlisted",
            "members_can_invite": membersCanInvite,
            "members_can_post": membersCanPost,
            "tags": ClubCopy.tags.filter(tags.contains),
        ]
        let area = place.trimmingCharacters(in: .whitespacesAndNewlines)
        out["home_label"] = style == "in_person" ? area : ""
        return out
    }

    /// Only what changed: an official club refuses some fields outright, so
    /// sending an untouched one would fail a save that changed something else.
    private func changes(from club: RunClub) -> [String: Any] {
        var out: [String: Any] = [:]
        let all = fields
        if trimmedName != club.name { out["name"] = all["name"] }
        if (all["description"] as? String) != (club.description ?? "") { out["description"] = all["description"] }
        if style != club.style { out["style"] = style }
        if activity != club.activity { out["activity"] = activity }
        if joinPolicy != club.join_policy { out["join_policy"] = joinPolicy }
        if (all["visibility"] as? String) != (club.visibility ?? "public") { out["visibility"] = all["visibility"] }
        if membersCanInvite != (club.members_can_invite ?? true) { out["members_can_invite"] = membersCanInvite }
        if membersCanPost != (club.members_can_post ?? true) { out["members_can_post"] = membersCanPost }
        if Set(club.tags ?? []) != tags { out["tags"] = all["tags"] }
        if (all["home_label"] as? String) != (club.home_label ?? "") { out["home_label"] = all["home_label"] }
        return out
    }

    private func save() async {
        guard canSave else { return }
        focused = false
        isSaving = true
        defer { isSaving = false }
        do {
            var club: RunClub
            if let existing = editing {
                let changed = changes(from: existing)
                club = changed.isEmpty
                    ? existing
                    : try await ClubService.update(clubId: existing.club_id, changed).club
            } else {
                club = try await ClubService.create(fields).club
            }
            if let pickedImage {
                // The club exists either way: a photo that fails to upload
                // must not lose it, so it's reported and the club is kept.
                do {
                    club.avatar_url = try await ClubService.uploadAvatar(clubId: club.club_id, image: pickedImage)
                } catch {
                    onSaved(club)
                    failure = ClubFailure(error)
                    return
                }
            }
            MADHaptics.success()
            onSaved(club)
            dismiss()
        } catch {
            failure = ClubFailure(error)
        }
    }

    private func close() async {
        guard let club = editing else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            try await ClubService.archive(clubId: club.club_id)
            dismiss()
            onClosed?()
        } catch {
            failure = ClubFailure(error)
        }
    }
}

/// Chips that wrap onto as many lines as they need.
struct ClubFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let width = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            for item in row.items {
                subviews[item.index].place(
                    at: CGPoint(x: bounds.minX + item.x, y: bounds.minY + row.y),
                    proposal: ProposedViewSize(item.size)
                )
            }
        }
    }

    private struct Row {
        var items: [(index: Int, x: CGFloat, size: CGSize)] = []
        var y: CGFloat = 0
        var height: CGFloat = 0
        var width: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        var x: CGFloat = 0
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                rows.append(row)
                row = Row(y: row.y + row.height + spacing)
                x = 0
            }
            row.items.append((index, x, size))
            row.height = max(row.height, size.height)
            row.width = x + size.width
            x += size.width + spacing
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
