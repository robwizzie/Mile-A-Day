import SwiftUI

// Shared pieces for the Run Clubs screens. Cards are `DashboardCardSurface`,
// labels are sentence case, and colour lives in content: the same rules as the
// dashboard and profile cards.

/// A club's picture: its photo, the app's own mark for the official club, or
/// its initial. A rounded square, so a club never reads as a person.
struct ClubAvatar: View {
    let club: RunClub
    var size: CGFloat = 52

    private var radius: CGFloat { size * 0.28 }

    var body: some View {
        Group {
            if club.isOfficial, (club.avatar_url ?? "").isEmpty {
                ZStack {
                    Color.black
                    Image("mad-logo")
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.16)
                }
            } else if let path = club.avatar_url, !path.isEmpty,
                      let url = ProfileImageService.fullImageURL(for: path) {
                CachedThumbnailImage(
                    url: url,
                    pointSize: CGSize(width: size, height: size),
                    placeholder: { initial },
                    failure: { initial }
                )
            } else {
                initial
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .accessibilityHidden(true)
    }

    private var initial: some View {
        ZStack {
            MADTheme.Colors.madRed.opacity(0.85)
            Text(String(club.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                .font(.system(size: size * 0.42, weight: .heavy, design: .rounded))
                .foregroundColor(.white)
        }
    }
}

/// "Official" beside the name of the club Mile A Day runs.
struct ClubOfficialBadge: View {
    var body: some View {
        Image(systemName: "checkmark.seal.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(MADTheme.Colors.madRed)
            .accessibilityLabel("Official club")
    }
}

/// A small fact about a club: its style, what it does, a tag.
struct ClubChip: View {
    let text: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .madFont(size: 12, weight: .semibold, design: .rounded, maxScale: 1.3)
                .lineLimit(1)
        }
        .foregroundColor(.white.opacity(0.75))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.white.opacity(0.07)))
    }
}

/// One club in a list: picture, name, how many people, what kind of club.
struct ClubRow: View {
    let club: RunClub
    /// A short status under the name instead of the member line ("Invited you").
    var note: String? = nil

    var body: some View {
        HStack(spacing: 12) {
            ClubAvatar(club: club, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(club.name)
                        .madFont(size: 16, weight: .bold, design: .rounded)
                        .foregroundColor(.white)
                        .madNameLines()
                    if club.isOfficial { ClubOfficialBadge() }
                }
                Text(note ?? "\(club.memberCountText) · \(ClubCopy.style(club.style))")
                    .madFont(size: 13, weight: .medium, design: .rounded)
                    .foregroundColor(note == nil ? .white.opacity(0.6) : MADTheme.Colors.madRed)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.white.opacity(0.3))
                .accessibilityHidden(true)
        }
        .padding(DashboardCardSurface.padding)
        .background(DashboardCardSurface(style: .fun))
        .contentShape(Rectangle())
    }
}

/// A sentence-case section label above a group of cards.
struct ClubSectionLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .madFont(size: 15, weight: .bold, design: .rounded)
            .foregroundColor(.white.opacity(0.85))
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The one red action on a club screen.
struct ClubPrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var isBusy: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            MADHaptics.action()
            action()
        } label: {
            HStack(spacing: 8) {
                if isBusy {
                    ProgressView().tint(.white)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .bold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .madFont(size: 16, weight: .bold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MADTheme.Colors.madRed))
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }
}

/// A quieter action beside or under the red one.
struct ClubSecondaryButton: View {
    let title: String
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button {
            MADHaptics.tap()
            action()
        } label: {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 14, weight: .semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .madFont(size: 15, weight: .semibold, design: .rounded, maxScale: 1.3)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }
}

/// Icon, a line, and a sentence, for a section with nothing in it yet.
struct ClubEmptyState: View {
    let systemImage: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.system(size: 28, weight: .semibold))
                .foregroundColor(.white.opacity(0.5))
                .accessibilityHidden(true)
            Text(title)
                .madFont(size: 17, weight: .bold, design: .rounded)
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
            Text(message)
                .madFont(size: 14, weight: .medium, design: .rounded)
                .foregroundColor(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
    }
}

/// A person in a club list: face, name, an optional role, whatever trails.
struct ClubPersonRow<Trailing: View>: View {
    let person: ClubPerson
    var subtitle: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            AvatarView(name: person.displayName, imageURL: person.profile_image_url, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.displayName)
                    .madFont(size: 15, weight: .semibold, design: .rounded)
                    .foregroundColor(.white)
                    .madNameLines()
                if let subtitle {
                    Text(subtitle)
                        .madFont(size: 12, weight: .medium, design: .rounded)
                        .foregroundColor(.white.opacity(0.55))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            trailing()
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

extension View {
    /// The card every club section sits on.
    func clubCard() -> some View {
        self
            .padding(DashboardCardSurface.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DashboardCardSurface(style: .fun))
    }

    /// One alert for a refusal the server explained.
    func clubFailureAlert(_ failure: Binding<ClubFailure?>) -> some View {
        alert(
            "Couldn't do that",
            isPresented: Binding(get: { failure.wrappedValue != nil }, set: { if !$0 { failure.wrappedValue = nil } }),
            presenting: failure.wrappedValue
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
    }
}
