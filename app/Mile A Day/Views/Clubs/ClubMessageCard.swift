import SwiftUI

/// What a message's ⋯ menu and footer can ask its host to do.
enum ClubMessageAction {
    case openThread, openAuthor, openImage
    case pin(Bool), delete, report, block
}

/// One update on a club's page: who said it, what kind of thing it is, the
/// words, a picture, a poll, and the way into its replies.
struct ClubMessageCard: View {
    let message: ClubMessage
    /// Inside the thread the card is the header: no "Reply" footer.
    var showsFooter = true
    var isVoting = false
    let onVote: ([String]) -> Void
    let onAction: (ClubMessageAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if let label = kindLabel { label }
            if !message.body.isEmpty {
                Text(message.body)
                    .madFont(size: message.isPoll ? 17 : 15, weight: message.isPoll ? .bold : .regular, design: .rounded)
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            if let url = message.imageURL { picture(url) }
            if let poll = message.poll, message.isPoll {
                ClubPollView(poll: poll, isVoting: isVoting, onVote: onVote)
            }
            if showsFooter { footer }
        }
        .clubCard()
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button { onAction(.openAuthor) } label: {
                HStack(spacing: 10) {
                    AvatarView(name: message.author.person.displayName, imageURL: message.author.profile_image_url, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(message.author.person.displayName)
                                .madFont(size: 15, weight: .semibold, design: .rounded)
                                .foregroundColor(.white)
                                .lineLimit(1)
                            if let role = staffRole {
                                Text(role)
                                    .madFont(size: 11, weight: .bold, design: .rounded, maxScale: 1.2)
                                    .foregroundColor(.white.opacity(0.8))
                                    .lineLimit(1)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.white.opacity(0.1)))
                                    .fixedSize()
                            }
                        }
                        Text(RelativeTime.short(from: message.created_at))
                            .madFont(size: 12, weight: .medium, design: .rounded)
                            .foregroundColor(.white.opacity(0.5))
                            .lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(message.author.person.displayName), \(RelativeTime.short(from: message.created_at))")
            .accessibilityHint("Opens their profile")
            Spacer(minLength: 4)
            if message.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white.opacity(0.5))
                    .accessibilityLabel("Pinned")
            }
            menu
        }
    }

    private var staffRole: String? {
        switch message.author.role {
        case "owner": return String(localized: "Owner")
        case "admin": return String(localized: "Admin")
        default: return nil
        }
    }

    private var menu: some View {
        Menu {
            if message.can_pin {
                Button { onAction(.pin(!message.pinned)) } label: {
                    Label(message.pinned ? String(localized: "Unpin") : String(localized: "Pin to top"),
                          systemImage: message.pinned ? "pin.slash" : "pin")
                }
            }
            if !message.is_self {
                Button { onAction(.report) } label: { Label("Report", systemImage: "flag") }
                Button(role: .destructive) { onAction(.block) } label: {
                    Label("Block \(message.author.person.firstName)", systemImage: "hand.raised")
                }
            }
            if message.can_delete {
                Button(role: .destructive) { onAction(.delete) } label: {
                    Label(message.is_self ? String(localized: "Delete") : String(localized: "Remove from club"),
                          systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(.white.opacity(0.6))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel("More")
        }
    }

    // MARK: Kind

    /// A line saying what this is, when it's more than a member's message.
    private var kindLabel: AnyView? {
        let spec: (String, String, Color)?
        if message.isPoll {
            spec = (String(localized: "Poll"), "chart.bar.fill", .white.opacity(0.7))
        } else if message.isAnnouncement {
            switch message.notice {
            case "cancelled": spec = (String(localized: "Run cancelled"), "xmark.octagon.fill", MADTheme.Colors.madRed)
            case "changed": spec = (String(localized: "Run changed"), "arrow.triangle.2.circlepath", .orange)
            default: spec = (String(localized: "Announcement"), "megaphone.fill", .white.opacity(0.7))
            }
        } else {
            spec = nil
        }
        guard let (title, icon, color) = spec else { return nil }
        return AnyView(
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .bold))
                    .accessibilityHidden(true)
                Text(title)
                    .madFont(size: 13, weight: .bold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
            }
            .foregroundColor(color)
        )
    }

    // MARK: Picture

    private func picture(_ url: URL) -> some View {
        // A very tall flyer is cropped in the list; a tap shows all of it.
        let aspect = min(max(message.image_aspect ?? 1, 0.7), 2.2)
        return Button { onAction(.openImage) } label: {
            Color.white.opacity(0.06)
                .aspectRatio(aspect, contentMode: .fit)
                .overlay(
                    CachedThumbnailImage(
                        url: url,
                        placeholder: { Color.clear },
                        failure: {
                            Image(systemName: "photo")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundColor(.white.opacity(0.4))
                        }
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Photo")
        .accessibilityHint("Opens it full screen")
    }

    // MARK: Footer

    private var footer: some View {
        Button {
            MADHaptics.tap()
            onAction(.openThread)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityHidden(true)
                Text(replyText)
                    .madFont(size: 13, weight: .semibold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundColor(.white.opacity(0.7))
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var replyText: String {
        switch message.reply_count {
        case 0: return String(localized: "Reply")
        case 1: return String(localized: "1 reply")
        default: return String(localized: "\(message.reply_count) replies")
        }
    }
}

/// A poll's options. Tap to vote; results show once you've voted or it closed,
/// so the first votes aren't steered by the count.
struct ClubPollView: View {
    let poll: ClubMessage.Poll
    var isVoting = false
    let onVote: ([String]) -> Void

    private var showsResults: Bool { poll.closed || poll.viewerHasVoted }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(poll.options) { option in
                Button {
                    MADHaptics.tap()
                    onVote(selection(tapping: option))
                } label: { row(option) }
                .buttonStyle(.plain)
                .disabled(poll.closed || isVoting)
                .accessibilityLabel(accessibilityLabel(option))
                .accessibilityAddTraits(option.viewer_voted ? .isSelected : [])
            }
            Text(caption)
                .madFont(size: 12, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.55))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The vote this tap asks for: tapping your own choice takes it back.
    private func selection(tapping option: ClubMessage.Poll.Option) -> [String] {
        let mine = poll.options.filter(\.viewer_voted).map(\.option_id)
        if option.viewer_voted { return mine.filter { $0 != option.option_id } }
        return poll.multi ? mine + [option.option_id] : [option.option_id]
    }

    private func share(_ option: ClubMessage.Poll.Option) -> Double {
        let total = poll.totalVotes
        return total > 0 ? Double(option.votes) / Double(total) : 0
    }

    private func row(_ option: ClubMessage.Poll.Option) -> some View {
        HStack(spacing: 10) {
            Image(systemName: option.viewer_voted
                  ? (poll.multi ? "checkmark.square.fill" : "checkmark.circle.fill")
                  : (poll.multi ? "square" : "circle"))
                .font(.system(size: 17, weight: .semibold))
                .foregroundColor(option.viewer_voted ? MADTheme.Colors.madRed : .white.opacity(0.45))
                .accessibilityHidden(true)
            Text(option.label)
                .madFont(size: 15, weight: .semibold, design: .rounded)
                .foregroundColor(.white)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            if showsResults {
                Text("\(Int((share(option) * 100).rounded()))%")
                    .madFont(size: 14, weight: .bold, design: .rounded, maxScale: 1.3, monospacedDigit: true)
                    .foregroundColor(.white.opacity(0.85))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .padding(.vertical, 6)
        .background(
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Color.white.opacity(0.06)
                    if showsResults {
                        (option.viewer_voted ? MADTheme.Colors.madRed.opacity(0.35) : Color.white.opacity(0.1))
                            .frame(width: geo.size.width * share(option))
                    }
                }
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
    }

    private var caption: String {
        var parts: [String] = []
        parts.append(poll.voters == 1 ? String(localized: "1 person voted") : String(localized: "\(poll.voters) people voted"))
        if poll.closed {
            parts.append(String(localized: "Closed"))
        } else {
            if let closes = poll.closes_at, let date = RelativeTime.date(from: closes) {
                parts.append(String(localized: "Closes \(Self.closing.localizedString(for: date, relativeTo: Date()))"))
            }
            if poll.multi { parts.append(String(localized: "Pick any")) }
            if !poll.viewerHasVoted { parts.append(String(localized: "Vote to see results")) }
        }
        return parts.joined(separator: " · ")
    }

    private static let closing: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private func accessibilityLabel(_ option: ClubMessage.Poll.Option) -> String {
        guard showsResults else { return option.label }
        return String(localized: "\(option.label), \(Int((share(option) * 100).rounded())) percent")
    }
}

/// A message's picture, whole, with pinch to zoom.
struct ClubImageViewer: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image.resizable().scaledToFit()
                        .scaleEffect(min(max(scale * pinch, 1), 5))
                        .gesture(
                            MagnificationGesture()
                                .updating($pinch) { value, state, _ in state = value }
                                .onEnded { scale = min(max(scale * $0, 1), 5) }
                        )
                        .onTapGesture(count: 2) { withAnimation(.easeOut(duration: 0.2)) { scale = scale > 1 ? 1 : 2.5 } }
                case .failure:
                    Image(systemName: "photo")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundColor(.white.opacity(0.5))
                default:
                    ProgressView().tint(.white)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.white.opacity(0.18)))
                    .accessibilityLabel("Close")
            }
            .padding(.trailing, 16)
            .padding(.top, 8)
        }
        .preferredColorScheme(.dark)
    }
}

/// An image URL as a sheet item.
struct ClubImageItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
