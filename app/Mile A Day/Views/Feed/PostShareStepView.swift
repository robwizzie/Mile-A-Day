import SwiftUI

/// Step 2 of the composer — Instagram's share screen.
///
/// The whole reason this screen exists: the caption used to be the fifth section of
/// one long scroll, below the entire sticker editor, so on a phone it sat under the
/// fold and people genuinely could not find it. Here it is the first thing on
/// screen, sitting beside a thumbnail of what they just composed, with the
/// destination picker — the control that actually gates Share — immediately below
/// it rather than several scrolls down.
struct PostShareStepView: View {
    @ObservedObject var vm: PostComposerViewModel
    @ObservedObject var friendService: FriendService
    /// Terms accepted AND `vm.canPublish`. Resolved by the composer, which owns the
    /// terms state machine.
    let shareEnabled: Bool
    /// "Share", or "Step 3 of 3 · Share" when this composer is the tail of the
    /// buddy post wizard. Passed in rather than derived here: the composer owns
    /// which flow it's in, and two views deciding that separately is how the
    /// numbering drifts.
    var stepTitle: String = "Share"
    /// Owned by `PostComposerView` — it holds the terms switch, `publish()`,
    /// `onFinished` and `dismiss()`.
    ///
    /// NEVER call `dismiss()` from this view. Inside a `navigationDestination`,
    /// `@Environment(\.dismiss)` POPS the push instead of dismissing the composer,
    /// so a publish that dismissed from here would drop the user back on the edit
    /// step with a post already live. Everything terminal stays in the parent.
    let onShare: () -> Void
    /// Pops back to the edit step (also wired to the thumbnail).
    let onEditMedia: () -> Void

    @FocusState private var captionFocused: Bool
    @State private var showCoauthorPicker = false

    /// Instagram auto-focuses its caption field. We deliberately don't: `destination`
    /// starts nil on purpose and gates Share, so raising the keyboard on entry would
    /// hide the destination picker — recreating, one screen down, the exact
    /// below-the-fold problem this redesign fixes. The field is already first on
    /// screen, which is the discoverability fix that actually mattered. Flip this
    /// only if the destination ever gains a sensible default.
    private let autoFocusCaption = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: MADTheme.Spacing.lg) {
                    // Adding your slide to the crew's post: your own caption
                    // rides under your own slide (the card shows whichever
                    // slide is showing, Instagram-style), but there is nowhere
                    // else to send it and no route toggle — the card's map
                    // already draws everyone who shared one.
                    if vm.isCrewPhoto {
                        captionRow
                        if !captionMentionCandidates.isEmpty { mentionRail }
                        dualViewsPreview
                        crewPhotoDestinationNote
                    } else {
                        captionRow
                        if !captionMentionCandidates.isEmpty { mentionRail }
                        dualViewsPreview

                        Divider().overlay(Color.white.opacity(0.08))

                        destinationSection
                        // Collabs are a feed concept — only offered once the chosen
                        // destination actually includes the feed. A buddy-walk post
                        // arrives with its crew already settled by the wizard, so it
                        // gets the read-only crew row, never the manual picker.
                        if vm.destination?.toFeed == true {
                            if vm.buddyCoauthorIds.isEmpty {
                                coauthorRow
                            } else {
                                buddyCrewRow
                            }
                        }
                        if vm.hasRoute { routeToggle }
                        if let tag = vm.offeredTrainingTag, vm.destination?.toFeed == true {
                            trainingTagToggle(tag)
                        }
                    }

                    if let notice = vm.crewHandoffNotice {
                        ComposerNoticeBanner(text: notice)
                    }
                    if let block = vm.crewPhotoBlock {
                        CrewPhotoBlockCard(block: block, ask: vm.crewFriendAsk) {
                            MADHaptics.tap()
                            Task { await vm.resolveCrewPhotoBlock() }
                        }
                    }
                    if let error = vm.errorMessage {
                        Text(error)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .foregroundColor(MADTheme.Colors.error)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(MADTheme.Spacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle(stepTitle)
        .navigationBarTitleDisplayMode(.inline)
        // Toolbar background does not reliably inherit across a push — re-declare it
        // or this screen gets a translucent bar while the edit step has a solid one.
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if vm.isPublishing {
                    ProgressView().tint(.white)
                } else {
                    // The button names what it does. "Share" on a screen whose
                    // every other control has just disappeared (no caption, no
                    // destination, no route) reads as the same failed action
                    // being offered a second time.
                    Button(vm.isCrewPhoto ? "Add photo" : "Share", action: onShare)
                        .fontWeight(.bold)
                        .foregroundColor(shareEnabled
                            ? MADTheme.Colors.madRed : .white.opacity(0.3))
                        .disabled(!vm.canPublish)
                }
            }
        }
        .onAppear {
            if autoFocusCaption { captionFocused = true }
        }
    }

    // MARK: - Caption (the fix)

    private var captionRow: some View {
        HStack(alignment: .top, spacing: MADTheme.Spacing.md) {
            thumbnail
            VStack(alignment: .leading, spacing: 6) {
                TextField(
                    "",
                    text: $vm.caption,
                    prompt: Text("Write a caption… (@ to tag a friend)")
                        .foregroundColor(.white.opacity(0.4)),
                    axis: .vertical
                )
                .lineLimit(3...7)
                .focused($captionFocused)
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundColor(.white)
                // No filled box: flat beside the thumbnail, the way Instagram's
                // share screen reads.
                .textInputAutocapitalization(.sentences)

                HStack {
                    // Anchored to the field it dismisses (a keyboard-toolbar Done
                    // floated as a detached pill over the counter on iOS 26) —
                    // Return adds newlines in this multi-line field, so this is
                    // THE way to put the keyboard away.
                    if captionFocused {
                        Button {
                            captionFocused = false
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "keyboard.chevron.compact.down")
                                    .font(.system(size: 11, weight: .bold))
                                Text("Done")
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(MADTheme.Colors.redGradient))
                        }
                        .buttonStyle(.plain)
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                    Spacer()
                    Text("\(vm.caption.count)/280")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundColor(vm.caption.count > 280
                            ? MADTheme.Colors.error : .white.opacity(0.4))
                }
                .animation(.easeInOut(duration: 0.15), value: captionFocused)
            }
        }
        .onChange(of: vm.caption) { _, newValue in
            if newValue.count > 280 { vm.caption = String(newValue.prefix(280)) }
        }
    }

    /// FRONT & BACK: both finished pictures side by side — the one friends see
    /// first and the one a tap swaps to — so per-view stickers (or just the
    /// swap itself) are never a surprise after posting. Both are the SAME
    /// `flatten` renders the upload uses.
    @ViewBuilder
    private var dualViewsPreview: some View {
        if vm.isDualPhoto, let first = vm.previewComposite, let second = vm.previewCompositeSwapped {
            VStack(alignment: .leading, spacing: 10) {
                Text("WHAT FRIENDS SEE")
                    .font(.system(size: 10, weight: .heavy, design: .rounded))
                    .tracking(1.2)
                    .foregroundColor(.white.opacity(0.4))
                HStack(alignment: .top, spacing: MADTheme.Spacing.md) {
                    dualPreviewTile(first, title: "First",
                                    subtitle: vm.dualLeadIsFront ? "Front camera big" : "Back camera big")
                    Image(systemName: "hand.tap.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(.white.opacity(0.35))
                        .frame(maxHeight: .infinity)
                        .accessibilityHidden(true)
                    dualPreviewTile(second, title: "After a tap",
                                    subtitle: vm.dualLeadIsFront ? "Back camera big" : "Front camera big")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func dualPreviewTile(_ image: UIImage, title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(4.0 / 5.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: MADTheme.CornerRadius.small, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: MADTheme.CornerRadius.small, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
            Text(title)
                .font(.system(size: 12, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
                .lineLimit(1)
            Text(subtitle)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundColor(.white.opacity(0.5))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .frame(maxWidth: 150)
        .accessibilityElement(children: .combine)
    }

    /// Shows the FLATTENED composite, so the thumbnail is literally what gets
    /// uploaded — sticker baked in, cropped to 4:5 exactly as the feed will show it.
    private var thumbnail: some View {
        Button {
            MADHaptics.tap()
            onEditMedia()
        } label: {
            Group {
                if let image = vm.previewComposite ?? vm.pickedImage {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Color.white.opacity(0.06)
                }
            }
            .frame(width: 68, height: 85)          // 4:5, matching the canvas
            .clipShape(RoundedRectangle(cornerRadius: MADTheme.CornerRadius.small,
                                        style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MADTheme.CornerRadius.small,
                                 style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "pencil")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white)
                    .padding(4)
                    .background(Circle().fill(.black.opacity(0.65)))
                    .padding(3)
            }
        }
        .buttonStyle(ScaleButtonStyle())
        .accessibilityLabel("Edit photo")
    }

    // MARK: - @mentions

    /// Friends matching an @token being typed at the end of the caption.
    /// Explicit types — inference across filter/prefix chains slows the
    /// type checker to a crawl.
    private var captionMentionCandidates: [BackendUser] {
        guard let token = vm.caption.split(separator: " ").last,
              token.hasPrefix("@") else { return [] }
        let query: String = String(token.dropFirst()).lowercased()
        let matches: [BackendUser] = friendService.friends.filter { friend in
            guard let name = friend.username?.lowercased() else { return false }
            return query.isEmpty || name.hasPrefix(query)
        }
        return Array(matches.prefix(8))
    }

    private func completeCaptionMention(_ friend: BackendUser) {
        var parts = vm.caption.split(separator: " ", omittingEmptySubsequences: false)
        if let last = parts.last, last.hasPrefix("@") { parts.removeLast() }
        vm.caption = (parts + ["@\(friend.username ?? "") "]).joined(separator: " ")
    }

    private var mentionRail: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(captionMentionCandidates, id: \.user_id) { friend in
                    Button {
                        completeCaptionMention(friend)
                    } label: {
                        HStack(spacing: 6) {
                            AvatarView(name: friend.username ?? "?",
                                       imageURL: friend.profile_image_url, size: 22)
                            Text("@\(friend.username ?? "")")
                                .font(.system(size: 13, weight: .bold, design: .rounded))
                                .foregroundColor(.white)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Color.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Destination

    /// Story / Feed / Both — a single deliberate destination choice, so the
    /// story stays the ephemeral moment and the feed stays the curated record.
    /// Nothing is preselected: Share stays disabled until the user picks. That was
    /// always the intent; the problem was that this section used to sit below the
    /// fold, so the reason Share was greyed out was invisible. Here it's the second
    /// thing on the screen.
    private var destinationSection: some View {
        VStack(alignment: .leading, spacing: MADTheme.Spacing.sm) {
            sectionLabel("SHARE TO")
            HStack(spacing: MADTheme.Spacing.sm) {
                ForEach(PostDestination.allCases) { dest in
                    destinationCard(dest, selected: vm.destination == dest)
                }
            }
            if let dest = vm.destination {
                Text(dest.footnote)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Label("Pick where this goes — Share unlocks once you choose.",
                      systemImage: "hand.tap.fill")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundColor(MADTheme.Colors.madRed.opacity(0.9))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(MADTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .fill(Color.white.opacity(0.04))
        )
        // Until a destination is chosen this section is the one thing left to
        // do — a soft accent border pulls the eye to it.
        .overlay(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .strokeBorder(
                    MADTheme.Colors.madRed.opacity(vm.destination == nil ? 0.45 : 0),
                    lineWidth: 1.5
                )
        )
        .animation(.easeInOut(duration: 0.2), value: vm.destination)
    }

    private func destinationCard(_ dest: PostDestination, selected: Bool) -> some View {
        Button {
            MADHaptics.tap()
            withAnimation(.easeInOut(duration: 0.15)) { vm.destination = dest }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: dest.icon)
                    .font(.system(size: 16, weight: .bold))
                Text(dest.title)
                    .font(.system(size: 13, weight: .bold, design: .rounded))
            }
            .foregroundColor(selected ? .white : .white.opacity(0.55))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium, style: .continuous)
                    .fill(selected
                        ? AnyShapeStyle(MADTheme.Colors.redGradient)
                        : AnyShapeStyle(Color.white.opacity(0.06)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium, style: .continuous)
                    .strokeBorder(Color.white.opacity(selected ? 0 : 0.1), lineWidth: 1)
            )
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white, .black.opacity(0.35))
                        .padding(5)
                        .transition(.scale.combined(with: .opacity))
                }
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Co-poster

    /// Buddy-walk posts: the crew was settled on the wizard's first step, so
    /// this row just states who's riding along — no picker, no X buttons.
    /// (Un-crediting someone you walked with belongs to them: they get the
    /// "Remove me" action on the tag notification.)
    private var buddyCrewRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.2.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(MADTheme.Colors.madRed)
            VStack(alignment: .leading, spacing: 2) {
                Text(buddyCrewLine)
                    .font(.system(size: 14, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                // Who it reaches: a crew post goes to every walker's friends,
                // which is the part people didn't expect either way.
                Text("Reaches your friends and the crew's friends.")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                    .foregroundColor(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(MADTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .fill(Color.white.opacity(0.06))
        )
    }

    /// The whole share step when this photo is joining a walk that's already
    /// on the feed. It replaces the caption/destination/route stack rather than
    /// greying it out: none of those are choices here, and a screen of disabled
    /// controls reads as something being broken.
    private var crewPhotoDestinationNote: some View {
        VStack(alignment: .leading, spacing: MADTheme.Spacing.sm) {
            HStack(spacing: 10) {
                Image(systemName: "person.2.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(MADTheme.Colors.madRed)
                Text("Adding to the walk's post")
                    .font(.system(size: 16, weight: .heavy, design: .rounded))
                    .foregroundColor(.white)
                Spacer(minLength: 0)
            }
            Text(
                vm.buddyCrewNames.first.map {
                    "Your photo joins \($0)'s post from this walk — one card, "
                        + "everyone's pictures on it."
                } ?? "Your photo joins this walk's post — one card, everyone's "
                    + "pictures on it."
            )
            .font(.system(size: 13, weight: .medium, design: .rounded))
            .foregroundColor(.white.opacity(0.6))
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MADTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .fill(Color.white.opacity(0.06))
        )
    }

    private var buddyCrewLine: String {
        let names = vm.buddyCrewNames
        switch names.count {
        case 0:
            // Ids without names (shouldn't happen from the wizard) — still
            // say the post is a group one rather than showing a picker.
            return "Posting with your crew"
        case 1:
            return "Posting with \(names[0])"
        case 2:
            return "Posting with \(names[0]) and \(names[1])"
        default:
            return "Posting with \(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    /// "Ran it together?" — credit everyone who was on the walk. They're
    /// tagged on share, the post reaches all their friends, and it lands on
    /// all their profiles.
    ///
    /// Names, not one name: the walk this composer usually opens from had more
    /// than two people on it, and crediting only the first meant the rest
    /// either went uncredited or posted the same walk again themselves. Each
    /// chip removes itself; the row as a whole reopens the picker.
    private var coauthorRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { showCoauthorPicker = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "person.2.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(MADTheme.Colors.madRed)
                    Text(coauthorPrompt)
                        .font(.system(size: 14, weight: vm.coauthors.isEmpty ? .semibold : .bold,
                                      design: .rounded))
                        .foregroundColor(vm.coauthors.isEmpty ? .white.opacity(0.7) : .white)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white.opacity(0.4))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !vm.coauthors.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(vm.coauthors, id: \.user_id) { person in
                            coauthorChip(person)
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(MADTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .fill(Color.white.opacity(0.06))
        )
        .sheet(isPresented: $showCoauthorPicker) {
            CoauthorPickerSheet(
                friends: friendService.friends,
                initialSelection: vm.coauthors,
                maxSelection: PostComposerViewModel.maxCoauthors
            ) { picked in
                vm.coauthors = picked
            }
        }
    }

    private var coauthorPrompt: String {
        switch vm.coauthors.count {
        case 0: return "Ran it together? Add co-posters"
        case 1: return "Co-posting with @\(vm.coauthors[0].username ?? "")"
        default: return "Co-posting with \(vm.coauthors.count) friends"
        }
    }

    private func coauthorChip(_ person: BackendUser) -> some View {
        HStack(spacing: 6) {
            AvatarView(name: person.username ?? "?",
                       imageURL: person.profile_image_url, size: 22)
            Text("@\(person.username ?? "")")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Button {
                MADHaptics.tap()
                vm.coauthors.removeAll { $0.user_id == person.user_id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundColor(.white.opacity(0.45))
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 4)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        // .fixedSize, deliberately: a username is DATA, and a chip row that
        // can publish an unshrinkable minimum width is what pushed a card past
        // the screen once already. The row scrolls instead.
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    // MARK: - Training tag

    /// A HIIT session or plan run is tagged on the feed unless the poster
    /// switches it off; the chip previews exactly what friends will see.
    private func trainingTagToggle(_ tag: PostTrainingTag) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $vm.tagsTraining.animation(.easeInOut)) {
                HStack(spacing: 8) {
                    Text(tag.toggleTitle)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    PostTrainingTagChip(tag: tag)
                        .opacity(vm.tagsTraining ? 1 : 0.35)
                }
            }
            .tint(MADTheme.Colors.madRed)
            Text("A small tag beside your name on this post. Friends see what kind of session it was, nothing more.")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(MADTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .fill(Color.white.opacity(0.04))
        )
    }

    // MARK: - Route

    /// Offer to ride the run's GPS route along with the photo (shown as a
    /// second, swipeable slide on the feed card). Only offered when the linked
    /// workout actually has route data.
    private var routeToggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $vm.includeRoute.animation(.easeInOut)) {
                Label("Include route map", systemImage: "map.fill")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundColor(.white)
            }
            .tint(MADTheme.Colors.madRed)
            Text(routeToggleCaption)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundColor(.white.opacity(0.5))
                .fixedSize(horizontal: false, vertical: true)
            if vm.includeRoute { routePreviewCard }
        }
        .padding(MADTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium)
                .fill(Color.white.opacity(0.04))
        )
        // The coordinates are only fetched here, on the screen that draws
        // them — the edit step just needs to know a route EXISTS.
        .task { await vm.loadRoutePreview() }
    }

    /// The toggle explains itself, and — when the user has set a standing
    /// preference — says so, because otherwise "why is this always off?" has
    /// no answer anywhere on this screen.
    private var routeToggleCaption: String {
        let base = "Friends can swipe to see your mile's path next to the photo."
        switch RouteSharingDefault.current {
        case .ask: return base
        case .always: return base + " You've set new posts to always include it."
        case .never: return base + " You've set new posts to leave it off."
        }
    }

    /// The route slide as friends will actually get it: the same 4:5 frame,
    /// the same map, the same stats band. Shown at a fraction of the width —
    /// this is a "yes, that's my run" check, not a second copy of the post,
    /// and the caption has to stay the first thing on this screen.
    ///
    /// Silent when there's nothing to draw: the toggle's own copy already
    /// explains what it does, and an error card for a map nobody asked to see
    /// would be noise.
    @ViewBuilder
    private var routePreviewCard: some View {
        if let coords = vm.routePreview, coords.count >= 2 {
            RouteArtView(
                coordinates: coords,
                routeColor: ActivityCardView.color(vm.routeWorkoutType),
                authorAvatar: RouteArtAvatar(
                    name: UserManager.shared.currentUser.name,
                    imageURL: UserManager.shared.currentUser.profileImageUrl
                ),
                // Hide start & end: the stretches friends won't get, dimmed —
                // this preview promises "as friends will actually get it".
                privacyHint: RoutePrivacyHint.forOwnRoute(
                    coordinates: coords, workoutId: vm.stats.workoutId)
            )
            .frame(width: routePreviewWidth, height: routePreviewWidth * 5 / 4)
            .overlay {
                // Matches PostCardView's route slide: the band lays out at the
                // baked card's design width, so scaling by width alone
                // reproduces it at any size.
                GeometryReader { geo in
                    RouteStatsOverlayView(stats: vm.stats, workoutType: vm.routeWorkoutType)
                        .scaleEffect(geo.size.width / RunStatsCardView.designSize.width,
                                     anchor: .topLeading)
                }
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium,
                                        style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium,
                                 style: .continuous)
                    .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
            )
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.top, MADTheme.Spacing.sm)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        } else if vm.isLoadingRoutePreview {
            RoundedRectangle(cornerRadius: MADTheme.CornerRadius.medium, style: .continuous)
                .fill(Color.white.opacity(0.05))
                .frame(width: routePreviewWidth, height: routePreviewWidth * 5 / 4)
                .overlay(ProgressView().tint(.white.opacity(0.4)))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.top, MADTheme.Spacing.sm)
        }
    }

    private var routePreviewWidth: CGFloat { 176 }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .tracking(1.2)
            .foregroundColor(.white.opacity(0.4))
    }
}
