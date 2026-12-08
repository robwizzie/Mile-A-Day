//
//  Mile_A_DayApp.swift
//  Mile A Day
//
//  Created by Robert Wiscount on 6/7/25.
//

import SwiftUI
import UIKit

@main
struct Mile_A_DayApp: App {
    
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // The Start My Mile intent (Siri / Shortcuts / Action Button / Control
        // Center) performs in this process but is compiled into the widget
        // extension too, so it can't name DeepLinkRouter itself — it hands off
        // through this hook. Installed in init, i.e. before an
        // `openAppWhenRun` launch performs the intent; an earlier request is
        // parked and delivered here.
        StartMileLaunch.handler = { request in
            DeepLinkRouter.shared.requestOpenTracker(activity: request.activity)
        }
        // Everyone is on the Fun dashboard for now — move a stored "modern"
        // over before any view reads the style.
        DashboardStylePreference.enforceOffered()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .duoSpreadHost()
                .preferredColorScheme(.dark)
                .task {
                    await verifyAppleCredentialIfNeeded()
                }
                .task {
                    // Run Plans v2: keep the Watch's copy of the week's plan
                    // days in step with the plan store (idempotent).
                    PlanRunWatchSync.start()
                }
                .task {
                    // Flamey's wardrobe as data: pick up skins added on the
                    // server since this build (no-op until the set changes).
                    await FlameySkinSync.syncIfNeeded()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                    // Schedule background refresh when app enters background
                    MADBackgroundService.shared.appDidEnterBackground()
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                    // Handle app returning to foreground
                    MADBackgroundService.shared.appWillEnterForeground()
                    // Re-check Apple Sign In credential — if the user revoked
                    // access while the app was backgrounded, sign them out.
                    Task { await verifyAppleCredentialIfNeeded() }
                    // Register for push notifications (handles first-time + token rotation)
                    if AppStateManager.shared.isAuthenticated {
                        Task {
                            // Proactively refresh the access token if it's within
                            // 1 day of expiry. This avoids first-request races on
                            // cold start (where the token check passes but the
                            // server has the token marked stale).
                            await refreshTokenIfNeededOnForeground()
                            await MADNotificationService.shared.requestAuthorization()
                            MADNotificationService.shared.registerForRemoteNotifications()
                            await MADNotificationService.shared.syncDailyReminderPrefsToBackend()
                            // Alert switches the server never confirmed (a
                            // failed or interrupted save) go now: the server
                            // decides which pushes are sent.
                            await NotificationPreferences.retryPendingAlertSync()
                            // HIIT history: back up, or restore on a new phone.
                            HIITSync.syncSoon()
                            await DailyStepsSyncService.shared.syncNow(force: true)
                            // Streak-tokens enrollment stamp (idempotent; covers
                            // users who authed on an older build).
                            StreakFeatureService.enrollIfNeeded()
                            // Mile A Day+: post anything StoreKit left
                            // unfinished and re-read entitlement.
                            await PlusStore.shared.refresh()
                            await FlameySkinSync.syncIfNeeded()
                            // 10k-step days count for the streak: the whole
                            // step history once per account, then a recent
                            // window once a day (a no-op otherwise). Last, so
                            // a long first read never delays the rest.
                            await DailyStepsSyncService.shared.syncStepGoalHistory()
                        }
                    }
                }
                .onOpenURL { url in
                    // Shared post links (mileaday.run/p/<id> and its in-app
                    // scheme). Parked, not presented here, for the same reason
                    // as profile links: on a cold launch nothing that can show
                    // a post is mounted yet. MainTabView presents it.
                    if PostDeepLink.shared.handle(url) { return }

                    // In-app profile links (mileaday://u/<username>) park their
                    // username on DeepLinkRouter so the Friends tab can resolve
                    // it whenever it's ready — covers cold launches where the
                    // tab UI doesn't exist yet.
                    // Buddy Walk invite links (mileaday://b/<CODE>, or the web
                    // form). Parked like the others — a cold launch has no
                    // Dashboard yet, and the Dashboard drains this in both
                    // .task and .onReceive.
                    if DeepLinkRouter.shared.handleBuddyLink(url) {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 0]
                        )
                        return
                    }

                    // A club link: the Clubs page (Community tab) resolves it.
                    if ClubDeepLink.shared.handle(url) {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 3]
                        )
                        return
                    }

                    if DeepLinkRouter.shared.handleProfileLink(url) {
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 3]
                        )
                        return
                    }

                    // Handle deep links from Live Activities / widgets
                    guard url.scheme == "mileaday" else { return }
                    switch url.host {
                    case "dashboard":
                        // mileaday://dashboard — passive widget tap
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 0]
                        )
                    case "year":
                        // mileaday://year or mileaday://year/2026 — Year in
                        // Miles. Parked on its center, which the tab view
                        // presents from once it is mounted (cold launch too).
                        let year = url.pathComponents.first { $0 != "/" }.flatMap { Int($0) }
                        Task { @MainActor in YearInMilesCenter.shared.open(year: year) }
                    case "workout":
                        // Covers mileaday://workout (Live Activity tap) and
                        // mileaday://workout/start (widget Start Mile button).
                        // Parked on the router rather than posted: a cold
                        // launch from a widget has no Dashboard yet, and a
                        // bare notification was dropped. The consumer reopens
                        // a workout in progress, so the Live Activity tap
                        // lands exactly where it always did.
                        DeepLinkRouter.shared.requestOpenTracker()
                    case "buddy":
                        // mileaday://buddy/<CODE> — a shared join code. Switch to
                        // the dashboard first, since that's where the buddy flow
                        // is hosted, then hand the code over.
                        let code = url.pathComponents
                            .first { $0 != "/" }?
                            .uppercased()
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 0]
                        )
                        if let code, !code.isEmpty {
                            DeepLinkRouter.shared.requestOpenBuddySession(code: code)
                        }
                    case "buddy-session":
                        // mileaday://buddy-session/<id> — the buddy walk's
                        // lock-screen card. The walk this user is already on,
                        // so it opens by id (the lobby hands off to tracking).
                        let sessionId = url.pathComponents.first { $0 != "/" }
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 0]
                        )
                        if let sessionId, !sessionId.isEmpty {
                            DeepLinkRouter.shared.requestOpenBuddySession(sessionId: sessionId)
                        }
                    case "flamey-closet":
                        // mileaday://flamey-closet — parked on the link and
                        // presented by MainTabView's root host whenever it's
                        // mounted (a cold launch has no tabs yet). Fun-only.
                        // `?item=<id>` opens ON that item, its card up.
                        let itemId = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                            .queryItems?.first { $0.name == "item" }?.value
                        if let item = itemId.flatMap(FlameyItem.init(rawValue:)), !item.isMoodProp {
                            FlameyClosetLink.shared.open(focus: item, openDetail: true)
                        } else {
                            FlameyClosetLink.shared.open()
                        }
                    case "compete":
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 1]
                        )
                    case "friends":
                        // mileaday://friends — Daily Leaderboard widget tap
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 3]
                        )
                    case "competition":
                        // mileaday://competition/<id> — land on that comp's detail
                        NotificationCenter.default.post(
                            name: NSNotification.Name("MAD_SwitchTab"),
                            object: nil,
                            userInfo: ["tab": 1]
                        )
                        let id = url.lastPathComponent
                        if !id.isEmpty, id != "competition" {
                            NotificationCenter.default.post(
                                name: NSNotification.Name("MAD_OpenCompetition"),
                                object: nil,
                                userInfo: ["competitionId": id]
                            )
                        }
                    default:
                        break
                    }
                }
        }
    }

    /// Apple requires Sign in with Apple apps to detect when the user has
    /// revoked their credential (Settings → Apple ID → Password & Security
    /// → Apps Using Apple ID → Mile A Day → Stop Using). If revoked, sign
    /// them out so they're returned to the auth screen on next launch.
    private func verifyAppleCredentialIfNeeded() async {
        guard AppStateManager.shared.isAuthenticated else { return }

        // Catch a wrong-account session before any request goes out. Note this
        // is NOT redundant with the credential check below: two people sharing
        // one Apple account both report `.authorized` for the same Apple id, so
        // `getCredentialState` can never tell their sessions apart — only the
        // token's `sub` can.
        if await MainActor.run(body: { SessionIdentity.enforce() }) { return }

        guard let appleId = UserManager.shared.currentUser.appleId,
              !appleId.isEmpty
        else { return }

        let isValid = await AppleSignInManager.isCredentialValid(forUserID: appleId)
        if !isValid {
            await MainActor.run {
                AppStateManager.shared.signOut()
            }
        }
    }
}

/// On foreground, refresh the access token if it's within 1 day of expiry.
/// 30-day access tokens mean this rarely fires, but it ensures the first
/// post-foreground API call doesn't race a stale token against the server.
@MainActor
private func refreshTokenIfNeededOnForeground() async {
    guard let access = TokenStore.accessToken else { return }
    // 86_400s = 1 day buffer — refresh if expiring within this window.
    guard TokenUtils.isTokenExpired(access, bufferSeconds: 86_400) else { return }
    guard let refresh = TokenStore.refreshToken else { return }
    do {
        let (newAccess, newRefresh) = try await TokenRefreshService.refreshAccessToken(refreshToken: refresh)
        UserManager.shared.setTokens(accessToken: newAccess, refreshToken: newRefresh)
        MADWatchBridge.shared.pushSnapshotIfReady()
        print("[Mile_A_DayApp] ✅ Foreground token refresh succeeded")
    } catch {
        print("[Mile_A_DayApp] ⚠️ Foreground token refresh failed: \(error). Will rely on next request to retry/sign out.")
    }
}
