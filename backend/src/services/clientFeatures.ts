import { PostgresService } from "./DbService.js";

const db = PostgresService.getInstance();

/**
 * Per-device capability negotiation.
 *
 * The recurring sharp edge here is timing: merging to main deploys the API
 * immediately, while the matching app build sits in App Review for days and
 * then rolls out to users over weeks — and some users never update at all. A
 * deploy-wide env flag can only ever answer "is the new build out?", which is
 * the wrong question. The right one is "can THIS device handle this?", and
 * only the device can answer it.
 *
 * So the app declares what it supports when it registers its push token
 * (`POST /devices/register`, `client_features`), and the server sends
 * client-dependent payloads only to devices that asked for them. Anything
 * registered before this existed reports an empty set and is treated as
 * legacy forever, which is the safe direction.
 *
 * Adding a capability: add a string here, send it from the app build that
 * implements it, and gate the server behavior on `userSupports`. Never reuse
 * a string with different meaning — old installs keep sending the old one.
 */
export const CLIENT_FEATURES = {
  /**
   * The build handles the friend-request push end to end: it clears its own
   * app-icon badge (at launch, on foreground, and as the pending count
   * changes) and registers the FRIEND_REQUEST category so Accept/Decline
   * actions render and route.
   *
   * The badge is the half that must never reach an older build. Those builds
   * contain no code that clears a badge, so a server-set count becomes a red
   * dot the user cannot dismiss — and cannot be walked back from the server
   * for someone who has stopped opening the app.
   */
  friendRequestV2: "friend_request_v2",

  /**
   * The build registers the COAUTHOR_TAG category, so a collab-tag push can
   * carry a "Remove me" action the user resolves from the banner.
   *
   * Gated because an unregistered category renders NO buttons on older builds —
   * the push still arrives and still opens the post, it just can't be actioned
   * without opening the app. Safe in that direction, which is why the type
   * string stays `coauthor_invite` for everyone.
   */
  collabTagV1: "collab_tag_v1",

  /**
   * The build can race a FRIEND's mile as its ghost — it sends
   * `ghostFriendUserId` on sync and routes the `ghost_beaten` push to a
   * rematch.
   *
   * Gated on the RECIPIENT, not the racer: an older build has no handler for
   * that push, so it would arrive as a notification whose tap does nothing.
   * The race itself works fine against a friend on any build — being someone's
   * ghost requires nothing of them.
   */
  ghostFriendRaceV1: "ghost_friend_race_v1",

  /**
   * The build understands that posting a photo is bound to a 10-minute window
   * after a qualifying walk/run: it locks its own compose affordances when the
   * window closes, and it renders the `post_window_closed` 403 as an
   * explanation rather than a generic failure.
   *
   * Gated because this RESTRICTS behavior a shipped build already offers.
   * Those builds show the composer whenever the mile is done, so enforcing the
   * window on them would let someone shoot a photo, edit it, pick a
   * destination, and only then fail at publish — with no UI able to say why.
   * They keep the old all-day rule until they update, which is the safe
   * direction for a rule that exists to shape a habit, not to protect data.
   */
  postWindowV1: "post_window_v1",

  /**
   * The build has the Buddy Walks & Runs screens — it can render a lobby, a
   * live roster and a recap, and it registers the BUDDY_INVITE category.
   *
   * This is the capability half of the buddy gate, and it carries more weight
   * than the others: declaring it is what stamps `users.buddy_enrolled_at` at
   * registration, and an enrolled user is offered to friends as someone they
   * can pull into a walk. A build without these screens must never be offered,
   * because the invite push would open nothing.
   *
   * That makes this the only safeguard once BUDDY_SESSIONS defaults on — do not
   * send this string from a build that does not actually render the lobby.
   */
  buddyWalksV1: "buddy_walks_v1",

  /**
   * The build renders the weekly challenge — the Compete-tab hero, the
   * friends leaderboard and the history — and therefore has somewhere for a
   * `weekly_challenge_*` push to open.
   *
   * Gated because these are BRAND NEW type strings. Unlike `lead_change`,
   * which head-to-head deliberately reuses because every shipped build already
   * routes it, there is no existing weekly route to piggyback on: an older
   * build would show the banner and do nothing when tapped.
   */
  weeklyChallengeV1: "weekly_challenge_v1",

  /** The build routes `community_goal_*` pushes to the goal screen. */
  communityGoalV1: "community_goal_v1",

  /** The build routes `referral_*` pushes to the referrals screen. */
  referralsV1: "referrals_v1",

  /**
   * The build renders a buddy walk as ONE group post: it draws every credited
   * participant's route on a single combined map, shows each of their photos
   * as its own slide, and — the half that matters — offers "add your photo to
   * the crew's post" instead of a second Post CTA when someone else has
   * already shared the walk.
   *
   * Gated on the POSTER, not the viewer, and only for the write half. The
   * additive `coauthors[].media_url` / `.route` fields ship to everyone: an
   * older build decodes the coauthors array with `CodingKeys` it already has
   * and ignores fields it doesn't know, so it keeps rendering exactly the
   * two-person collab it renders today.
   *
   * What must NOT reach an older build is the assumption that one walk has one
   * post. Those builds answer "already posted?" from a device-local registry
   * and have no way to add a photo to someone else's card, so if a newer build
   * posts the walk first they would still offer a second post — and the server
   * should let them, because the alternative is a dead CTA that 409s. They get
   * today's behaviour until they update.
   */
  buddyGroupPostV1: "buddy_group_post_v1",

  /**
   * The build can ASK to join a buddy walk it wasn't invited to (a friend of
   * somebody in it, not of the host), renders the "wants to join" card in
   * the lobby and on the tracker, and routes the `buddy_join_request` push.
   *
   * Gates two things a shipped build can't handle: the push type (a banner
   * that opens nothing), and the WIDER joinable list — an older build draws
   * a plain "Join" for every room it is shown, and a room whose host isn't a
   * friend answers that tap with `not_friends_with_host`. So an undeclared
   * device keeps the host-friend-only list it shipped with.
   */
  buddyJoinRequestV1: "buddy_join_request_v1",
  /**
   * The build routes `activity_digest` — the catch-up push for notifications
   * that were queued past quiet hours or the daily cap — to the notification
   * inbox, which is the only screen that can show what was missed.
   *
   * Gated because the digest used to be typed `competition_updates` purely so
   * it would route somewhere, and it landed on the Compete tab: a summary of
   * comments, hypes and friend activity that opened a competitions list. An
   * older build has no case for the new string and falls through to "just open
   * the app", which is worse than nothing only if you think the Compete tab
   * was an answer. Those builds keep the old type until they update.
   */
  activityDigestV1: "activity_digest_v1",

  /**
   * The build renders the server-built Weekly Recap
   * (`GET /users/:id/weekly-recap`) and routes the `weekly_recap` push to it,
   * opening the week named in `data.week_start`.
   *
   * `weekly_recap` is NOT a new type string — shipped builds already receive
   * it (title "Your week in review", no data) and keep receiving exactly that
   * on devices that don't declare this string. A device that does gets the
   * new variant carrying `data.week_start`. Chosen per DEVICE, not per user
   * (`planWeeklyRecapSends` + `selectPushTokens`): a new phone and an old
   * iPad each get the push they can handle, under one claim per user-week.
   */
  weeklyRecapV1: "weekly_recap_v1",

  /**
   * The build handles the `widget_refresh` SILENT push: it declares the
   * `remote-notification` background mode, so APNs actually wakes it, and its
   * AppDelegate refreshes the one widget snapshot the push names (competition
   * standings, or today's friends leaderboard) inside a hard time budget and
   * reloads only that widget kind.
   *
   * Gated because a shipped build has neither half: without the background
   * mode the push is never delivered to a backgrounded app at all, so sending
   * it is pure APNs budget spent for nothing — and it rides a per-app silent
   * push allowance the existing `background_sync` fan-out also draws on.
   * Paired with `device_tokens.widget_kinds`: a device is pushed only when it
   * has the affected widget on its home screen (widgetRefreshService).
   */
  widgetRefreshPushV1: "widget_refresh_push_v1",

  /**
   * The build draws AUTO cards live — the route art or the indoor card, from
   * the workout, its route and `stats_snapshot` — and never needs their
   * media. It posts auto cards WITHOUT an image (`media_url` absent, stored
   * as '') and ignores the baked picture on older ones.
   *
   * Gated per VIEWER (`AUTO_FLAG_SQL`): a build without it hides the route
   * slide on anything flagged auto and shows the media instead, which for a
   * live card is nothing, so those viewers are served the row as an ordinary
   * post — the shape their code already draws live.
   */
  liveAutoCardV1: "live_auto_card_v1",

  /**
   * The build's story viewer draws a photo-less STORY frame (an auto card
   * shared to a story only: the "finish" frame, route + distance + streak),
   * and lets the user add one on purpose from their Today tile.
   *
   * Gated per VIEWER in the stories rail and story reads
   * (`STORY_FRAME_VISIBLE_SQL`): an older viewer would show such a frame as an
   * empty photo for five seconds, so it never receives one.
   */
  storyFinishCardV1: "story_finish_card_v1",

  /**
   * The build handles the `photo_ask` push ("megs wants to see your walk"):
   * its tap opens the home page's done card, where the photo prompt is one
   * tap away. Gated on the RECIPIENT: an older build would show a push whose
   * tap lands nowhere useful, so the ask is only offered for friends on a
   * build that has it (`photo_ask_supported` on /friends/activity/today).
   */
  photoAskV1: "photo_ask_v1",

  /**
   * The build routes the morning `daily_challenge` push to the challenge
   * screen. A brand-new type: only these devices are rung (sendPush
   * `deviceFeature`), so older builds get nothing new.
   */
  dailyChallengePushV1: "daily_challenge_push_v1",

  /**
   * The build shows special events (Champ 5K Day: the event card, its sheet)
   * and routes the `special_event` push to it. The push itself goes to every
   * build — an announcement that just opens the app is still the news.
   */
  specialEventsV1: "special_events_v1",
  /**
   * The build plays Year in Miles (`GET /users/:id/year-in-review`) and
   * routes the `year_in_miles` push to the year in `data.year`. The push goes
   * ONLY to devices declaring this: an older build has no story to open.
   */
  yearInMilesV1: "year_in_miles_v1",
  /**
   * The build routes `buddy_friend_out` ("Alex is out walking — join?") to
   * that friend, and offers the per-friend "Tell me when they're out"
   * switch. Gated on the SUBSCRIBER's device: an older build has no route
   * for the type, so the push would open nothing.
   */
  buddyOutAlertV1: "buddy_out_alert_v1",
  /**
   * The build has Run Plans v2: it routes the `run_plan_proposal` push (and
   * its RUN_PLAN_PROPOSAL category's APPLY / KEEP actions) to the proposal.
   * An older build has no screen for it, so the push is sent only here.
   */
  runPlansV2: "run_plans_v2",
  /**
   * The build has Run Clubs and routes the `club_*` pushes to the club. No
   * older build has a screen for them, so they are sent only here.
   */
  runClubsV1: "run_clubs_v1",
  /**
   * The build has a club's Updates (messages, announcements, polls, replies)
   * and routes `club_announcement`, `club_message` and `club_reply` there.
   */
  clubUpdatesV1: "club_updates_v1",
} as const;

export type ClientFeature =
  (typeof CLIENT_FEATURES)[keyof typeof CLIENT_FEATURES];

const KNOWN_FEATURES = new Set<string>(Object.values(CLIENT_FEATURES));

/**
 * Sanitize the `client_features` field of a registration body. Unknown
 * strings are dropped rather than stored: the column is read back into SQL
 * predicates, and an unbounded client-controlled string set is a footgun with
 * no upside. Non-arrays and junk degrade to "legacy client".
 */
export function normalizeClientFeatures(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const features = new Set<string>();
  for (const value of raw) {
    if (typeof value === "string" && KNOWN_FEATURES.has(value)) {
      features.add(value);
    }
  }
  return [...features];
}

/**
 * Does this user have at least one registered device that can handle
 * `feature`? "At least one" is deliberate — a user with an updated phone and
 * a stale iPad should get the new experience on the phone, and per-device
 * fan-out already happens inside sendPush.
 */
export async function userSupports(
  userId: string,
  feature: ClientFeature,
): Promise<boolean> {
  const rows = await db.query<{ supported: boolean }>(
    `SELECT EXISTS (
			SELECT 1 FROM device_tokens
			WHERE user_id = $1 AND $2 = ANY(client_features)
		) AS supported`,
    [userId, feature],
  );
  return rows[0]?.supported === true;
}

/**
 * The same check as an inlinable SQL predicate, for cron queries that pick
 * recipients in bulk instead of one at a time.
 *
 * `userColumn` is a column expression from the caller's own query (e.g.
 * `f.friend_id`) and `feature` is one of the constants above — both are
 * compile-time values, never request input.
 */
export function supportsClientFeatureSql(
  userColumn: string,
  feature: ClientFeature,
): string {
  return `EXISTS (
		SELECT 1 FROM device_tokens dt
		WHERE dt.user_id = ${userColumn}
			AND '${feature}' = ANY(dt.client_features)
	)`;
}
