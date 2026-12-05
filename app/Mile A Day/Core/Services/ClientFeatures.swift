import Foundation

/// What this build tells the server it can handle, sent with every device-token
/// registration (`POST /devices/register`, `client_features`).
///
/// The server deploys weeks before an App Store release and some users never
/// update at all, so "is the new API live?" can't answer "is it safe to send
/// this payload to this phone?". Only the phone can. Anything the server has
/// no declaration for is treated as a legacy client forever, which is the safe
/// default — see `backend/src/services/clientFeatures.ts`, which must stay in
/// sync with this list.
enum ClientFeatures {
    /// This build clears its own app-icon badge (launch, foreground, and on
    /// every change to the pending-request count) and registers the
    /// FRIEND_REQUEST notification category, so Accept/Decline actions render
    /// and route. Without both halves a server-set badge would stick forever.
    static let friendRequestV2 = "friend_request_v2"

    /// This build registers the COAUTHOR_TAG category, so a collab-tag push
    /// carries a "Remove me" action the user can resolve from the banner
    /// without opening the app. Older builds get the same push with no
    /// buttons — it still opens the post, which is the safe direction.
    static let collabTagV1 = "collab_tag_v1"

    /// This build understands the `ghost_beaten` push — "Alex beat your mile by
    /// 6s" — and can race a friend's mile as its ghost in the first place.
    ///
    /// The meaning here is deliberately "won't be confused by the push", not
    /// "can act on it": tapping it just opens the app, which is what every
    /// other informational push does. A rematch deep-link is a later addition
    /// and would need its OWN string if it ever needs gating, because reusing
    /// this one with a new meaning would silently mis-describe every install
    /// that already sent it.
    static let ghostFriendRaceV1 = "ghost_friend_race_v1"

    /// This build binds photo posting to the 10-minute window that opens when a
    /// qualifying walk/run lands: it locks its own compose affordances when the
    /// window closes, and it explains the server's `post_window_closed` 403
    /// instead of surfacing it as a generic failure.
    ///
    /// Declaring it is what OPTS THIS DEVICE IN to the restriction — the server
    /// leaves undeclared builds on the old all-day rule, because they'd let a
    /// user shoot and edit a photo before failing at publish with nothing able
    /// to say why.
    static let postWindowV1 = "post_window_v1"

    /// This build has the Buddy Walks & Runs screens — it can render a lobby, a
    /// live roster and a recap, and it registers the BUDDY_INVITE category.
    ///
    /// This one does more than gate a payload: declaring it is what ENROLLS the
    /// user (the server stamps `users.buddy_enrolled_at` on registration), and
    /// an enrolled user is offered to their friends as someone who can be pulled
    /// into a walk. So a build that sends this string without the screens would
    /// have its owner invited to something their app cannot open.
    ///
    /// It is also the only thing standing between an older install and a buddy
    /// invite now that the server-side `BUDDY_SESSIONS` flag defaults on.
    static let buddyWalksV1 = "buddy_walks_v1"

    /// This build renders the weekly challenge — the Compete-tab hero, the
    /// friends leaderboard and the history — so a `weekly_challenge_*` push has
    /// somewhere to open.
    ///
    /// All three types are brand new strings. Unlike `lead_change`, which
    /// head-to-head deliberately reuses because every shipped build already
    /// routes it, there is no existing weekly route to piggyback on: without
    /// this gate an older install would get a banner that does nothing.
    static let weeklyChallengeV1 = "weekly_challenge_v1"

    /// This build routes `community_goal_*` pushes to the goal screen.
    static let communityGoalV1 = "community_goal_v1"

    /// This build routes `referral_*` pushes to the referrals screen.
    static let referralsV1 = "referrals_v1"

    /// This build treats a buddy walk as ONE post: it draws the crew's routes
    /// on a single combined map, shows each participant's photo as its own
    /// slide, and — the half that matters — asks the SERVER whether the walk
    /// has already been posted, offering "add your photo" instead of a second
    /// Post CTA when it has.
    ///
    /// Gated because the one-post rule is a RESTRICTION on what a shipped build
    /// already does. Those builds answer "already posted?" from a device-local
    /// registry that cannot see a friend's phone, and have no way to put a
    /// photo on someone else's card — so if a newer build posts the walk first,
    /// the older one must still be allowed its own post rather than be left
    /// with a CTA that 409s. They keep today's behaviour until they update.
    static let buddyGroupPostV1 = "buddy_group_post_v1"

    /// Declared on registration. Add a string here only in the same build that
    /// actually implements the behavior.
    /// This build can ASK to join a buddy walk it wasn't invited to (a friend
    /// of somebody in it, not of the host), draws the "wants to join" card in
    /// the lobby and on the tracker's roster, and routes `buddy_join_request`.
    ///
    /// Declaring it is what makes the server show this device rooms it can
    /// only ask into. An older build is shown host-friend rooms only, because
    /// it draws a plain "Join" for every row and would be refused.
    static let buddyJoinRequestV1 = "buddy_join_request_v1"

    /// This build routes `activity_digest` — the "here's what you missed"
    /// catch-up — to the notification inbox, the one screen that can actually
    /// show what it's summarizing.
    ///
    /// Declaring it is what stops the server sending this device the digest
    /// typed `competition_updates`, which is how it used to route at all: a
    /// summary of comments, hypes and friend activity that opened the
    /// competitions list.
    static let activityDigestV1 = "activity_digest_v1"

    /// This build handles the `widget_refresh` SILENT push: it declares the
    /// `remote-notification` background mode (so APNs actually wakes it) and
    /// `AppDelegate` refreshes the competition / friends-leaderboard widget
    /// snapshot the push names (`WidgetLiveRefresh`). Paired with the
    /// `widget_kinds` it reports beside this list — the server only pushes a
    /// device that has the affected widget installed.
    static let widgetRefreshPushV1 = "widget_refresh_push_v1"

    /// This build has the Weekly Recap screen (`GET /users/:id/weekly-recap`)
    /// and routes the `weekly_recap` push to it — the banner, the cold-launch
    /// path and the inbox row all open the week it names (`data.week_start`).
    ///
    /// Older builds have no route for the type, so the server must keep them
    /// on whatever they got before rather than send a banner that opens
    /// nothing.
    static let weeklyRecapV1 = "weekly_recap_v1"

    /// This build has Year in Miles (`GET /users/:id/year-in-review`) and
    /// routes the `year_in_miles` push to it (banner, cold launch, inbox row),
    /// opening the year it names (`data.year`). Older builds have no route for
    /// the type, so the server sends it only to devices that declare this.
    static let yearInMilesV1 = "year_in_miles_v1"

    /// This build draws AUTO cards live — route art or the indoor card, from
    /// the workout, its route and the stats snapshot — and posts them with NO
    /// image (`RunPostService.autoPostMile`). It ignores the baked picture on
    /// older auto cards too (`PostItem.photoURL`).
    ///
    /// The server serves an image-less auto card to builds WITHOUT this as an
    /// ordinary post, the shape their code already draws live; a build that
    /// has it is told it's auto, which is what keeps it out of "you've
    /// already shared this walk" and offers the photo that replaces it.
    static let liveAutoCardV1 = "live_auto_card_v1"

    /// The story viewer draws a photo-less story frame (an auto card shared
    /// to a story only: the "finish" frame, `StoryFinishFrame`), and the user
    /// can add one on purpose from their Today tile. The server hides such
    /// frames from builds without this, which would show an empty photo.
    static let storyFinishCardV1 = "story_finish_card_v1"

    /// Routes the `photo_ask` push ("megs wants to see your walk") to the
    /// home page's done card, and offers the ask on the Today board.
    static let photoAskV1 = "photo_ask_v1"

    /// Routes the morning `daily_challenge` push (today's challenge, or the
    /// Head-to-Head rival) to the challenge screen.
    static let dailyChallengePushV1 = "daily_challenge_push_v1"

    /// Shows one-day events (the Champ 5K Day card and page) and routes the
    /// `special_event` push to the page.
    static let specialEventsV1 = "special_events_v1"

    /// Routes `buddy_friend_out` ("Alex is out walking") to that friend's live
    /// sheet and offers the per-friend "Tell me when they're out" switch.
    static let buddyOutAlertV1 = "buddy_out_alert_v1"

    /// Run Plans v2: this build routes `run_plan_proposal` pushes (tap →
    /// proposal screen, `RUN_PLAN_PROPOSAL` Apply / Keep actions). The server
    /// sends those pushes only to devices that declare it.
    static let runPlansV2 = "run_plans_v2"

    /// This build has Run Clubs: it routes `club_invite`, `club_join_request`,
    /// `club_request_approved` and `club_post` pushes to the club's page
    /// (`NotificationDestination.club`). The server sends those only to
    /// devices that declare this.
    static let runClubsV1 = "run_clubs_v1"

    /// This build has a club's Updates (messages, announcements, polls,
    /// replies) and routes `club_announcement`, `club_message` and
    /// `club_reply` pushes to the club's page.
    static let clubUpdatesV1 = "club_updates_v1"

    static let supported: [String] = [
        friendRequestV2, collabTagV1, ghostFriendRaceV1, postWindowV1, buddyWalksV1,
        weeklyChallengeV1, communityGoalV1, referralsV1, buddyGroupPostV1, buddyJoinRequestV1, activityDigestV1,
        widgetRefreshPushV1,
        weeklyRecapV1,
        yearInMilesV1,
        liveAutoCardV1,
        storyFinishCardV1,
        photoAskV1,
        dailyChallengePushV1,
        specialEventsV1,
        buddyOutAlertV1,
        runPlansV2,

        runClubsV1,
        clubUpdatesV1,
    ]
}
