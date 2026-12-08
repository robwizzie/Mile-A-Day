import { PostgresService } from "./DbService.js";
import {
  getNotificationPreferences,
  shouldSendNotification,
} from "./notificationSettingsService.js";
import {
  resolveAudience,
  filterByIncomingAudience,
  restrictToCloseFriends,
  queuePendingFriendNotification,
  AudienceEventType,
} from "./audienceSettingsService.js";
import { hasUnlimitedActions } from "./privilegedUsers.js";
import {
  normalizeClientFeatures,
  CLIENT_FEATURES,
  userSupports,
} from "./clientFeatures.js";
import { logError } from "./errorLogService.js";
import { normalizeWidgetKinds } from "./widgetKinds.js";
import { START_OF_TODAY_ET_SQL } from "./dailyResetTime.js";
import fs from "fs";
import path from "path";
import http2 from "http2";
import jwt from "jsonwebtoken";

const db = PostgresService.getInstance();

// APNs Configuration
const APNS_KEY_PATH = process.env.APNS_KEY_PATH;
const APNS_KEY = process.env.APNS_KEY; // Key contents directly (for Coolify/cloud)
const APNS_KEY_ID = process.env.APNS_KEY_ID;
const APNS_TEAM_ID = process.env.APNS_TEAM_ID;
const APNS_BUNDLE_ID = process.env.APNS_BUNDLE_ID;
const APNS_PRODUCTION = process.env.APNS_PRODUCTION === "true";
type DeviceTokenEnvironment = "production" | "sandbox";

function apnsHostForEnvironment(environment: DeviceTokenEnvironment): string {
  return environment === "production"
    ? "https://api.push.apple.com"
    : "https://api.sandbox.push.apple.com";
}

function defaultTokenEnvironment(): DeviceTokenEnvironment {
  return APNS_PRODUCTION ? "production" : "sandbox";
}

function normalizeTokenEnvironment(
  environment?: string | null,
): DeviceTokenEnvironment {
  if (environment === "production") return "production";
  if (environment === "sandbox" || environment === "development") {
    return "sandbox";
  }
  return defaultTokenEnvironment();
}

let apnsKey: string | null = null;
let apnsToken: string | null = null;
let apnsTokenExpiry = 0;

/**
 * Normalize whatever landed in APNS_KEY into a PEM jsonwebtoken can sign with.
 *
 * Accepts the whole `.p8` file, just the base64 body, real newlines, or
 * literal `\n` escapes — an env var pasted into a dashboard arrives in all
 * four shapes and there is no shell in prod to inspect which one you got.
 *
 * Strip the armour BEFORE collapsing whitespace. The markers contain spaces,
 * so a whitespace-first pass turns `-----BEGIN PRIVATE KEY-----` into
 * `-----BEGINPRIVATEKEY-----`, the marker regex then misses, and the body is
 * re-wrapped with the old armour still nested inside. jsonwebtoken reports
 * that as "secretOrPrivateKey must be an asymmetric key when using ES256",
 * which reads like a bad key rather than a paste that needed trimming — and
 * it only reproduces in prod, where a whole key rotation gets blamed instead.
 */
export function toPem(rawKey: string): string {
  const body = rawKey
    .replace(/-----[^-]+-----/g, "") // any armour: PRIVATE KEY, EC PRIVATE KEY…
    .replace(/\\n/g, "")
    .replace(/\s/g, "");
  return `-----BEGIN PRIVATE KEY-----\n${body}\n-----END PRIVATE KEY-----\n`;
}

function loadApnsKey(): string | null {
  if (apnsKey) return apnsKey;

  // Option 1: Key contents passed directly via env var (for Coolify/cloud)
  if (APNS_KEY) {
    apnsKey = toPem(APNS_KEY);
    return apnsKey;
  }

  // Option 2: Key file path (for local dev)
  if (!APNS_KEY_PATH) {
    console.warn(
      "[Push] APNS_KEY or APNS_KEY_PATH not configured — push notifications disabled",
    );
    return null;
  }
  try {
    const keyPath = path.isAbsolute(APNS_KEY_PATH)
      ? APNS_KEY_PATH
      : path.join(process.cwd(), APNS_KEY_PATH);
    apnsKey = fs.readFileSync(keyPath, "utf8");
    return apnsKey;
  } catch (err: any) {
    console.error("[Push] Failed to load APNs key:", err.message);
    return null;
  }
}

function getApnsToken(): string | null {
  const key = loadApnsKey();
  if (!key || !APNS_KEY_ID || !APNS_TEAM_ID) return null;

  const now = Math.floor(Date.now() / 1000);
  // Refresh token every 50 minutes (APNs tokens valid for 60 min)
  if (apnsToken && now < apnsTokenExpiry) return apnsToken;

  // A malformed APNS_KEY makes jwt.sign THROW. This runs inside sendToDevice's
  // Promise executor, so an unusable key used to reject the whole fan-out and
  // surface as "Error sending hype: secretOrPrivateKey must be an asymmetric
  // key when using ES256" — i.e. a push misconfig failing the user's action.
  // Degrade to "push disabled" instead: the hype is still recorded.
  try {
    const signed = jwt.sign({}, key, {
      algorithm: "ES256",
      keyid: APNS_KEY_ID,
      issuer: APNS_TEAM_ID,
      expiresIn: "1h",
    });
    apnsToken = signed;
    apnsTokenExpiry = now + 50 * 60;
    return signed;
  } catch (err: any) {
    console.error(
      `[Push] APNs key unusable — check APNS_KEY/APNS_KEY_ID: ${err?.message}`,
    );
    return null;
  }
}

export type NotificationType =
  | "friend_request"
  // Operational alert to ADMIN accounts only (a scheduled job failed —
  // cronRunner). Shipped builds decode the inbox `type` as a plain string,
  // so an unknown type is a row with no destination, never a decode failure.
  | "ops_alert"
  // Deliberately NOT in HIGH_PRIORITY_TYPES, unlike friend_request itself: this
  // one is a nudge about something already sitting in the app, so quiet hours
  // and the daily cap must both apply to it.
  | "friend_request_reminder"
  | "friend_request_accepted"
  | "friend_nudge"
  // "Show us your walk": a friend who's done today asks one who's done but
  // hasn't posted for a photo. Sent only to photo_ask_v1 builds.
  | "photo_ask"
  | "friend_activity"
  | "competition_invite"
  | "competition_accepted"
  | "competition_started"
  | "competition_finished"
  | "competition_updates"
  | "competition_nudge"
  | "competition_flex"
  | "competition_milestone"
  | "streak_broken"
  | "personal_best"
  | "friend_personal_best"
  | "lead_change"
  | "clash_tie"
  | "badge_earned"
  | "friend_badge_earned"
  | "friend_challenge_completed"
  | "challenge_won"
  | "hype_received"
  | "friend_post"
  | "story_reaction"
  | "post_comment"
  | "mention"
  | "coauthor_invite"
  | "coauthor_accepted"
  // Someone put THEIR photo on a buddy walk's shared post. New string, so it's
  // gated on `buddyGroupPostV1` at the send site — an older build has no route
  // for it and would show a banner that taps to nothing.
  | "crew_photo"
  // "3 of you were out, 1 photo so far" — the hour-later nudge to put your own
  // picture on the walk's card. Deliberately points at the CAMERA ROLL, not the
  // camera: by the time this fires the ten-minute capture window is long shut,
  // and the honest ask is for a photo already taken on the walk.
  | "crew_photo_nudge"
  | "daily_reminder"
  // The streak LAST CALL (lastCallService): local 10 PM, live streak, no
  // mile. HIGH_PRIORITY like daily_reminder so it is never queued to the
  // morning flush (a "two hours to midnight" delivered at 9 AM is a lie);
  // the service skips quiet hours itself. Cap-exempt for the same reason
  // the reminder is: a busy day of hypes must not starve the one push that
  // saves a streak. Unknown to shipped builds, which decode the inbox
  // `type` as a plain string and open the app on tap.
  | "streak_last_call"
  // The runner's OWN "mile complete" — sent from the same atomic once-per-day
  // claim that triggers friend_activity, so it fires no matter which device
  // synced the mile (Watch, locked phone, third-party app).
  | "goal_reached"
  // The runner's OWN "streak ended" — the midnight sweep told FRIENDS
  // ("send encouragement!") while the owner found out from a zeroed flame.
  // Deliberately NOT high-priority: the sweep runs near midnight, and quiet
  // hours defer this to the morning flush, when "one mile starts the next
  // one" is actionable.
  | "streak_lost"
  // Saturday-evening "your week" (weeklyRecapService). Gated per device on
  // weekly_recap_v1 at the candidate query — no shipped build routes it.
  | "weekly_recap"
  // "Your Year in Miles is here" (yearInMilesPushService): once per user per
  // year, claimed in year_in_miles_push_log, only to year_in_miles_v1 devices.
  | "year_in_miles"
  // Streak tokens (gated by per-user enrollment + the STREAK_FEATURES_DISABLED
  // kill switch; none are high-priority, so quiet hours apply automatically).
  | "streak_double_down"
  | "streak_saved"
  // An Assist takes both sides now — the recipient's token and a mile the
  // donor ran past their goal — so these four carry the exchange:
  // `available` tells the broken user they hold the token, `offer` and
  // `request` are the two ways it opens, and `accepted` tells the donor their
  // mile landed. (`streak_assist_opportunity` is retired: it fanned out to
  // every token-holding friend, which under the new rules asks most of them
  // for a mile they haven't run.)
  | "streak_assist_available"
  | "streak_assist_offer"
  | "streak_assist_request"
  | "streak_assist_accepted"
  | "streak_assisted"
  // "You ran it anyway" — a token whose day the user has since earned for
  // real is handed back (`streak_token_returned` to the spender,
  // `streak_assist_returned` to the donor whose mile is free again). Each is
  // about the recipient's OWN account and fires at most once per covered
  // day, so both are cap-exempt below for the same reason the rest of the
  // exchange is.
  | "streak_token_returned"
  | "streak_assist_returned"
  // Buddy Walks & Runs (gated by BUDDY_SESSIONS + per-user buddy_enrolled_at).
  // Only buddy_invite is high-priority — the rest are follow-ups about a
  // session the user is already in, so quiet hours and the daily cap apply.
  | "buddy_invite"
  // "Sam wants to join your walk" — as time-critical as the invite it mirrors
  // (the walk is happening NOW), so it shares its priority. Gated per device
  // on buddy_join_request_v1: a build without the route shows a dead banner.
  | "buddy_join_request"
  // The answer to an ask-to-join was no. Gated per device on
  // buddy_join_request_v1 — only a device that can ASK ever receives it.
  | "buddy_join_refused"
  | "buddy_joined"
  | "buddy_started"
  | "buddy_finished"
  | "buddy_friend_active"
  // "Alex is out walking": a friend you asked to hear about started a walk
  // (`buddyOutAlertService`). Gated per device on buddy_out_alert_v1.
  | "buddy_friend_out"
  // Run Clubs (`clubNotifications.ts`). Gated per device on run_clubs_v1.
  | "club_invite"
  | "club_join_request"
  | "club_request_approved"
  | "club_post"
  // Club Updates (`clubNotifications.ts`). Gated per device on club_updates_v1.
  | "club_announcement"
  | "club_message"
  | "club_reply"
  // A friend beat YOUR mile as their ghost. Deliberately not high-priority and
  // not cap-exempt: it's a flourish about someone else's workout, so quiet
  // hours and the daily cap both apply.
  | "ghost_beaten"
  // Weekly challenge. Gated PER DEVICE on CLIENT_FEATURES.weeklyChallengeV1 —
  // these are new type strings with no route on any shipped build, so an
  // ungated send would arrive as a notification whose tap does nothing. None
  // are high-priority, so quiet hours and the daily cap both apply.
  | "weekly_challenge_new"
  | "weekly_challenge_nudge"
  | "community_goal_start"
  | "community_goal_final_week"
  | "community_goal_result"
  | "referral_qualified"
  | "weekly_challenge_complete"
  // One-day events (Champ 5K Day): announce / day-of / evening, claimed per
  // event+person+kind in special_event_push_log.
  | "special_event"
  // The morning "today's challenge" push, once a day, only to devices that
  // declare daily_challenge_push_v1 (dailyReminderService).
  | "daily_challenge"
  // The catch-up: what was queued past quiet hours or the daily cap, named
  // rather than counted, and pointed at the ONE screen that can show it (the
  // notification inbox). Gated per device on `activityDigestV1` — this used
  // to be typed `competition_updates` so it would route at all, which landed
  // a summary of comments and hypes on the Compete tab.
  | "activity_digest"
  // Run Plans v2: a pending proposal changes the next run (runPlans/notifications).
  // Sent only to run_plans_v2 devices; quiet hours and the daily cap apply.
  | "run_plan_proposal";

export interface PushPayload {
  title: string;
  body: string;
  type: NotificationType;
  data?: Record<string, string>;
  category?: string;
  /**
   * App icon badge count. OMIT to leave the user's badge untouched — APNs
   * treats an absent badge as "no change", which is why every other push type
   * here can stay badge-free without stomping the count.
   *
   * Never send 0 on an unrelated type for the same reason: it would clear a
   * badge the user still needs to act on. Only friend_request sets this, and
   * only behind friendRequestClientV2Enabled().
   */
  badge?: number;
}

// Send a push notification to a single device token via HTTP/2
function sendToDevice(
  deviceToken: string,
  payload: PushPayload,
  userId?: string,
  environment: DeviceTokenEnvironment = defaultTokenEnvironment(),
): Promise<boolean> {
  const tokenTail = deviceToken.slice(-8);
  return new Promise((resolve) => {
    const token = getApnsToken();
    if (!token || !APNS_BUNDLE_ID) {
      console.warn("[Push] APNs not configured, skipping push");
      resolve(false);
      return;
    }

    const aps: Record<string, any> = {
      alert: { title: payload.title, body: payload.body },
      sound: "default",
      "mutable-content": 1,
    };
    if (payload.category) aps.category = payload.category;
    if (payload.badge !== undefined) aps.badge = payload.badge;

    const apnsPayload = JSON.stringify({
      aps,
      type: payload.type,
      data: payload.data ?? {},
    });

    const client = http2.connect(apnsHostForEnvironment(environment));

    client.on("error", (err) => {
      console.error("[Push] HTTP/2 connection error:", err.message);
      logError("push", `HTTP/2 connection error: ${err.message}`, {
        userId,
        context: { type: payload.type, tokenTail, phase: "connect" },
      });
      client.close();
      resolve(false);
    });

    const req = client.request({
      ":method": "POST",
      ":path": `/3/device/${deviceToken}`,
      authorization: `bearer ${token}`,
      "apns-topic": APNS_BUNDLE_ID,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "content-type": "application/json",
    });

    let responseData = "";
    let statusCode = 0;

    req.on("response", (headers) => {
      statusCode = headers[":status"] as number;
    });

    req.on("data", (chunk) => {
      responseData += chunk;
    });

    req.on("end", () => {
      client.close();
      if (statusCode === 200) {
        resolve(true);
      } else {
        console.error(`[Push] APNs error ${statusCode}: ${responseData}`);
        logError("push", `APNs error ${statusCode}`, {
          userId,
          context: {
            type: payload.type,
            tokenTail,
            environment,
            statusCode,
            response: responseData?.slice(0, 500),
          },
        });
        if (isDeadToken(statusCode, responseData)) {
          removeInvalidToken(deviceToken).catch(() => {});
        }
        resolve(false);
      }
    });

    req.on("error", (err) => {
      console.error("[Push] Request error:", err.message);
      logError("push", `Request error: ${err.message}`, {
        userId,
        context: { type: payload.type, tokenTail, phase: "request" },
      });
      client.close();
      resolve(false);
    });

    req.write(apnsPayload);
    req.end();
  });
}

/**
 * Is an APNs rejection about THIS token, or about the server's config?
 *
 * Prune on the reason string, NEVER on a bare status code. Every send now goes
 * to the host matching the token's own recorded `environment`, so the failures
 * that used to make 400 untrustworthy have their own distinct shapes: a wrong
 * or environment-restricted APNs key is 403 (`InvalidProviderToken` /
 * `BadEnvironmentKeyInToken`) and a wrong `APNS_BUNDLE_ID` is
 * `DeviceTokenNotForTopic` — none of which reach this. Anything we don't
 * recognise is left alone: deleting on a status code alone is how a
 * recoverable misconfig turns into permanent token loss.
 *
 * A wrongly-pruned token costs one missed push — the app re-registers on the
 * next launch (AppDelegate -> sendDeviceTokenToBackend). That also self-heals
 * legacy rows with no `environment`, which default to production and so 400 if
 * they're really sandbox tokens.
 */
export function isDeadToken(statusCode: number, responseData: string): boolean {
  // 410 Unregistered: APNs definitively saying the app was uninstalled.
  if (statusCode === 410) return true;
  if (statusCode !== 400) return false;
  try {
    return JSON.parse(responseData)?.reason === "BadDeviceToken";
  } catch {
    return false; // ponytail: unparseable body — not evidence of anything
  }
}

async function removeInvalidToken(deviceToken: string): Promise<void> {
  await db.query("DELETE FROM device_tokens WHERE device_token = $1", [
    deviceToken,
  ]);
  console.log(
    `[Push] Removed invalid device token: ${deviceToken.substring(0, 8)}...`,
  );
}

// ─── Smart Throttling ───────────────────────────────────────────────

const DAILY_NOTIFICATION_CAP = 18;

/**
 * Types that skip the DAILY CAP but still respect quiet hours.
 *
 * The list has two halves, marked below: pushes one person deliberately sends
 * another, and pushes that are addressed to you or are about your own account.
 * Neither is what the cap is for.
 *
 * The cap exists to stop automated chatter (activity, challenges, reminders)
 * burying the user. An @mention is not chatter — it's one person addressing
 * another by name, and it's the single push where "arrived silently" is worst:
 * `sendPush` still writes the in-app row when it throttles, so the recipient
 * gets an inbox entry and no notification, which reads as the mention feature
 * being broken rather than as rate limiting.
 *
 * Quiet hours are the user's own explicit choice, so those still apply — a
 * mention during them queues and surfaces at the morning flush like anything
 * else. That's the difference from HIGH_PRIORITY_TYPES, which skip both.
 */
const CAP_EXEMPT_TYPES: NotificationType[] = [
  "streak_last_call",
  "mention",
  // Being tagged into someone else's post puts your name on content you
  // didn't post. That has to reach you — a throttled tag is the one case
  // where the in-app row lands and the person never learns they're on it.
  "coauthor_invite",
  // Hypes and nudges are unlimited AS A PRODUCT — one friend deliberately
  // tapping another, which is the app's whole social loop. Capping them here
  // made "unlimited" a lie the sender couldn't see: hypeService says as much
  // ("Hypes are unlimited as a product"), admins bypass every send-side limit
  // via hasUnlimitedActions, and then the recipient's 18/day budget silently
  // swallowed the push anyway.
  //
  // Their abuse backstops live on the SEND side, where they can tell who's
  // doing it, and both survive this: HYPE_DAILY_ABUSE_CEILING (50/sender/day,
  // plus dedupe on contextful hypes) and nudges' 1-per-friend-per-24h. So the
  // worst case is bounded per sender, and the recipient still has the hype
  // toggle, per-friend muting, blocking and quiet hours.
  "hype_received",
  "friend_nudge",
  // Same deliberate one-friend tap as a nudge, limited once a day per pair
  // on the send side (photo_ask_log).
  "photo_ask",

  // ─── Addressed to you, or about you ────────────────────────────────
  //
  // The cap exists to ration CHATTER — the automated stream about other
  // people's days (friend_activity, friend_post, friend_badge_earned,
  // ghost_beaten, competition_milestone, the weekly nudges). Below that line
  // sits a different kind of push entirely: somebody acting on YOUR content,
  // or your own account changing under you. Those are bounded by definition —
  // they need another person to do something, or a thing that happens once —
  // and rationing them was never the point.
  //
  // It was also invisible in the worst way. A throttled push still writes the
  // inbox row, so on a busy day the app quietly stopped telling people their
  // post had been commented on, their streak had ended, or their walk had a
  // crew photo waiting — and then swept the lot into one "you have 40
  // notifications" digest the next morning. Forty rows is not a notification;
  // it is a receipt for the ones we didn't send.
  //
  // Quiet hours still apply to every one of these (that is what separates
  // cap-exempt from HIGH_PRIORITY), so the night stays quiet.

  // Someone engaged with YOUR content. Same argument as `hype_received`
  // directly above, which is already unlimited as a product.
  "post_comment",
  "story_reaction",
  // Your own account: a request you sent was answered, a tag you sent was
  // accepted. One event, one push, and nothing else announces them.
  "friend_request_accepted",
  "coauthor_accepted",
  // Your own streak ending — the single most important thing this app ever
  // says, and it was capped alongside "your friend earned a badge". NOT
  // `streak_broken`, which is the friend-facing one (and is sent as
  // `friend_activity` anyway): that is chatter and the cap is for it.
  "streak_lost",
  // The token exchange. Every one of these is a two-sided offer that is only
  // alive for the day it is about (streakAssistService re-derives the target
  // day on every read), so a capped one isn't delayed, it's cancelled.
  "streak_double_down",
  "streak_saved",
  "streak_assist_available",
  "streak_assist_offer",
  "streak_assist_request",
  "streak_assist_accepted",
  "streak_assisted",
  "streak_token_returned",
  "streak_assist_returned",
  // The overnight Head-to-Head verdict: at most one a day, by construction.
  //
  // Deliberately WITHOUT badge_earned / personal_best, which look like the
  // same thing and are not: both are evaluated automatically per workout, so
  // a first-run history import can earn a dozen at once. A burst of automated
  // pushes is exactly what the cap is for — see push-config-check, which pins
  // them capped.
  "challenge_won",
  // A walk you are IN. All four are about a session in progress or minutes
  // finished; the digest delivers them the next morning, pointing at a walk
  // that ended yesterday. (buddy_invite and buddy_join_request skip the cap
  // already, via HIGH_PRIORITY.)
  "buddy_joined",
  "buddy_started",
  // Asked for, per friend, and at most once a day per friend.
  "buddy_friend_out",
  // Addressed to you: an invite, a request you must answer, your approval.
  // (club_post is chatter and stays capped.)
  "club_invite",
  "club_join_request",
  "club_request_approved",
  // An owner or admin telling the whole club something (a cancelled run), and
  // a reply to something you wrote. (club_message is chatter and stays capped.)
  "club_announcement",
  "club_reply",
  "buddy_finished",
  "buddy_join_refused",
  "crew_photo",
  "crew_photo_nudge",
  // Your own week, once a week (weeklyRecapService, claimed per user+week in
  // weekly_recap_log): bounded by construction, about nobody's account but
  // yours. A capped one would be parked for the next morning's digest — i.e.
  // delivered in a week it isn't about.
  "weekly_recap",
  // Your own year, once a year (claimed per user+year): bounded by
  // construction, and a capped one would arrive as a line in a digest.
  "year_in_miles",
  // What today's challenge is, once each morning (claimed per user+day). Folded
  // into a digest it says nothing: the whole point is knowing before you go out.
  "daily_challenge",
  // A Head-to-Head or competition you are IN changing hands. Debounced per
  // standing (lead_notified_state), so it is bounded by the game itself; a
  // capped one surfaced next morning as a line in a digest, about a duel that
  // was already over.
  "lead_change",
  // A one-day event's three pushes, each claimed once per person.
  "special_event",
];

/** Single source of truth for "the daily cap does not apply to this type". */
export function isCapExempt(type: NotificationType): boolean {
  return CAP_EXEMPT_TYPES.includes(type);
}

// High-priority types bypass throttling
const HIGH_PRIORITY_TYPES: NotificationType[] = [
  "friend_request",
  "competition_invite",
  "competition_started",
  "competition_finished",
  // Flexes are time-of-day specific (you flexed because you're winning *now*);
  // queueing them past quiet hours / daily cap delivers stale taunts.
  "competition_flex",
  // Daily reminders are evaluated server-side at the user's chosen hour and
  // already filtered to users who haven't completed their mile. Queueing one
  // to the 10 AM flush would resend the same "Mile still waiting…" text the
  // next morning without rechecking — reintroducing the exact stale-text race
  // the server-side path was built to eliminate.
  "daily_reminder",
  "streak_last_call",
  // A buddy invite is an offer to walk RIGHT NOW — the session is starting
  // within seconds. Queueing it past quiet hours would deliver an invitation to
  // a walk that ended hours ago. Because this bypasses both quiet hours and the
  // daily cap, the notification_settings.buddy_invites_enabled toggle is the
  // only thing that can stop it, which is why that toggle ships WITH the
  // feature rather than after it (Guideline 4.5.4).
  "buddy_invite",
  // Same clock as the invite: somebody is at the door of a walk that is
  // underway, and an answer delivered at the morning flush is no answer.
  "buddy_join_request",
  // The user's own goal celebration: they JUST finished a mile, so they're
  // awake and active by definition — quiet-hours queueing a late-night
  // mile's "you did it" to tomorrow's flush is exactly the flakiness this
  // push exists to fix.
  "goal_reached",
  // An admin asked to be told when a scheduled job fails; cronRunner's
  // per-job cooldown is what keeps this from being spam, not the cap.
  "ops_alert",
];

async function getDailyNotificationCount(userId: string): Promise<number> {
  const result = await db.query(
    `SELECT COUNT(*) as count FROM notification_log
		WHERE user_id = $1 AND created_at > CURRENT_DATE`,
    [userId],
  );
  return parseInt(result[0]?.count ?? "0");
}

async function logNotificationSent(
  userId: string,
  type: NotificationType,
): Promise<void> {
  // notification_log exists ONLY as the daily-cap ledger — getDailyNotificationCount
  // is its sole reader (plus a 30-day cleanup). Whether a push should charge the
  // budget at all is the caller's call: see `chargesBudget` in sendPush.
  await db.query(
    "INSERT INTO notification_log (user_id, type) VALUES ($1, $2)",
    [userId, type],
  );
}

/**
 * The user's own local hour (0-23) right now: their device's reported UTC
 * offset, else New York (the zone every quiet-hours check used to assume for
 * EVERYONE — a 10 PM–8 AM window in Los Angeles was 7 PM–5 AM).
 */
export function localHourFor(
  offsetMinutes: number | null | undefined,
  now: Date = new Date(),
): number {
  if (offsetMinutes === null || offsetMinutes === undefined) {
    return parseInt(
      new Intl.DateTimeFormat("en-US", {
        timeZone: "America/New_York",
        hour: "numeric",
        hour12: false,
      }).format(now),
    ) % 24;
  }
  const minutes = now.getUTCHours() * 60 + now.getUTCMinutes() + offsetMinutes;
  return Math.floor((((minutes % 1440) + 1440) % 1440) / 60);
}

export function hourInWindow(hour: number, start: number, end: number): boolean {
  // Spans midnight (e.g. 22 to 8) when start > end.
  return start > end ? hour >= start || hour < end : hour >= start && hour < end;
}

export async function isUserInQuietHours(userId: string): Promise<boolean> {
  const prefs = await getNotificationPreferences(userId);
  if (prefs.quiet_hours_start === null || prefs.quiet_hours_end === null)
    return false;
  return hourInWindow(
    localHourFor(prefs.timezone_offset_minutes),
    prefs.quiet_hours_start,
    prefs.quiet_hours_end,
  );
}

// ─── Public API ──────────────────────────────────────────────────────

/**
 * The device tokens `sendPush` rings: all of the user's, or only those that
 * do / do NOT declare a client feature. The two filtered classes partition
 * the user's devices (a NULL feature list counts as "does not"), which is
 * what lets a per-device-variant push reach every device exactly once.
 * Exported so a check can pin that partition without a live APNs.
 */
export async function selectPushTokens(
  userId: string,
  deviceFeature?: { feature: string; supported: boolean },
): Promise<{ device_token: string; environment: string | null }[]> {
  return deviceFeature
    ? db.query(
        `SELECT device_token, environment FROM device_tokens
         WHERE user_id = $1
           AND ($2::text = ANY(COALESCE(client_features, '{}'::text[]))) = $3::boolean`,
        [userId, deviceFeature.feature, deviceFeature.supported],
      )
    : db.query(
        "SELECT device_token, environment FROM device_tokens WHERE user_id = $1",
        [userId],
      );
}

/**
 * Hold a push for the morning briefing, keeping ALL of it — title, body,
 * data, category — so it can be delivered as itself later. The old queue kept
 * the type and title only, which is why a held comment arrived as "You have a
 * notification you missed" and tapped through to nothing.
 */
async function queueForBriefing(
  userId: string,
  payload: PushPayload,
  reason: "quiet" | "cap",
): Promise<void> {
  await db.query(
    `INSERT INTO pending_notifications
       (user_id, type, competition_id, competition_name, body, data, category, reason)
     VALUES ($1, $2, $3, $4, $5, $6::jsonb, $7, $8)`,
    [
      userId,
      payload.type,
      payload.data?.competition_id ?? null,
      payload.title,
      payload.body,
      payload.data ? JSON.stringify(payload.data) : null,
      payload.category ?? null,
      reason,
    ],
  );
}

export async function sendPush(
  userId: string,
  payload: PushPayload,
  opts: {
    bypassDailyCap?: boolean;
    inboxOnly?: boolean;
    /**
     * Ring only this user's devices that do (`supported: true`) or do NOT
     * (`false`) declare `feature` — for a push whose payload differs by build
     * (weeklyRecapService sends one variant per device class).
     */
    deviceFeature?: { feature: string; supported: boolean };
    /**
     * Ring devices without writing an inbox row: the second half of a
     * per-device-variant send, whose first half already wrote the one row.
     */
    skipInbox?: boolean;
  } = {},
): Promise<void> {
  const storeInbox = (): Promise<void> =>
    opts.skipInbox ? Promise.resolve() : storeInAppNotification(userId, payload);
  // Awaited, never thrown: the inbox row exists by the time sendPush (and
  // the request that sent it) returns. It used to be fire-and-forget, so a
  // caller could answer, or a check could read or tear down the user, before
  // the row landed: flamey-check read an empty inbox, and
  // competition-team-scoring-check's cleanup hit the users FK. One insert.
  const storeInboxSafely = async (): Promise<void> => {
    try {
      await storeInbox();
    } catch (err: any) {
      console.error("[Push] Error storing in-app notification:", err?.message ?? err);
    }
  };
  // Record it, don't ring. For an event the user has already been told about
  // — a re-hype of something they were pushed about before — the history is
  // still worth keeping and the phone is not worth buzzing. Deliberately the
  // same shape as the quiet-hours branch below, which has always stored the
  // inbox row while withholding the banner.
  if (opts.inboxOnly) {
    await storeInAppNotification(userId, payload).catch((err) =>
      console.error("[Push] inbox-only store failed:", err?.message ?? err),
    );
    return;
  }
  // ONE expression for "does this push consume a unit of the 18/day budget",
  // read by every notification_log write below so the throttle check and the
  // ledger can never disagree. Two ways to not charge:
  //   - cap-exempt type: it isn't subject to the cap, so it must not eat it
  //     either, or a busy day of hypes starves the reminders the cap rations.
  //   - a flush: the row was already charged when it was queued (see FLUSH_OPTS).
  const chargesBudget = !opts.bypassDailyCap && !isCapExempt(payload.type);
  // Check user's custom quiet hours
  if (!HIGH_PRIORITY_TYPES.includes(payload.type)) {
    const inQuiet = await isUserInQuietHours(userId);
    if (inQuiet) {
      console.log(
        `[Push] Quiet hours for user ${userId}, queueing "${payload.type}"`,
      );
      await queueForBriefing(userId, payload, "quiet");
      if (chargesBudget) await logNotificationSent(userId, payload.type);
      // Still store in inbox so user can see it later
      await storeInboxSafely();
      return;
    }

    // Smart throttling: check daily cap
    const dailyCount = await getDailyNotificationCount(userId);
    if (
      !opts.bypassDailyCap &&
      dailyCount >= DAILY_NOTIFICATION_CAP &&
      !isCapExempt(payload.type)
    ) {
      console.log(
        `[Push] Throttled "${payload.type}" for user ${userId} (${dailyCount}/${DAILY_NOTIFICATION_CAP} today)`,
      );
      await queueForBriefing(userId, payload, "cap");
      if (chargesBudget) await logNotificationSent(userId, payload.type);
      // Still store in inbox
      await storeInboxSafely();
      return;
    }
  }

  const tokens = await selectPushTokens(userId, opts.deviceFeature);

  if (tokens.length === 0) {
    console.log(`[Push] No device tokens found for user ${userId}`);
    // Still store in inbox even without device tokens
    await storeInboxSafely();
    return;
  }

  const results = await Promise.all(
    tokens.map(({ device_token, environment }) =>
      sendToDevice(
        device_token,
        payload,
        userId,
        normalizeTokenEnvironment(environment),
      ),
    ),
  );

  const sent = results.filter(Boolean).length;
  if (sent > 0) {
    if (chargesBudget) await logNotificationSent(userId, payload.type);
    console.log(
      `[Push] Sent "${payload.type}" to user ${userId} (${sent}/${tokens.length} devices)`,
    );
  }

  // Always store in-app notification regardless of push delivery
  await storeInboxSafely();
}

/**
 * `data` keys that exist only for the delivered banner and must NOT be kept.
 *
 * `image_url` is a SIGNED media url with a short expiry — it is for the
 * notification service extension to fetch once, in the seconds after delivery.
 * The inbox row outlives that by weeks, and the inbox already resolves its own
 * thumbnail at READ time (`post_preview`), freshly signed. Persisting the
 * push's copy would leave a dead signature in every inbox response and give a
 * future client something stale to be tempted by.
 */
const EPHEMERAL_DATA_KEYS = new Set(["image_url"]);

async function storeInAppNotification(
  userId: string,
  payload: PushPayload,
): Promise<void> {
  const data = Object.fromEntries(
    Object.entries(payload.data ?? {}).filter(
      ([k]) => !EPHEMERAL_DATA_KEYS.has(k),
    ),
  );
  await db.query(
    `INSERT INTO in_app_notifications (user_id, title, body, type, data)
		VALUES ($1, $2, $3, $4, $5)`,
    [userId, payload.title, payload.body, payload.type, JSON.stringify(data)],
  );
}

export async function registerDeviceToken(
  userId: string,
  deviceToken: string,
  environment?: string | null,
  clientFeatures?: unknown,
  widgetKinds?: unknown,
): Promise<void> {
  const tokenEnvironment = normalizeTokenEnvironment(environment);
  // Overwritten on every registration, never merged: capabilities belong to
  // the build currently installed, and a downgrade (or a reinstall of an
  // older TestFlight build) has to be able to take them away again.
  const features = normalizeClientFeatures(clientFeatures);
  // Same rule for installed widgets — overwritten, so removing a widget stops
  // its refresh pushes at the next registration. Absent ⇒ NULL (a build that
  // predates the field), which widgetRefreshService never pushes.
  const kinds = normalizeWidgetKinds(widgetKinds);
  await db.query(
    `INSERT INTO device_tokens (user_id, device_token, environment, client_features, widget_kinds)
		VALUES ($1, $2, $3, $4, $5)
		ON CONFLICT (user_id, device_token)
		DO UPDATE SET environment = EXCLUDED.environment,
			client_features = EXCLUDED.client_features,
			widget_kinds = EXCLUDED.widget_kinds,
			updated_at = NOW()`,
    [userId, deviceToken, tokenEnvironment, features, kinds],
  );
}

export async function unregisterDeviceToken(
  userId: string,
  deviceToken: string,
): Promise<void> {
  await db.query(
    "DELETE FROM device_tokens WHERE user_id = $1 AND device_token = $2",
    [userId, deviceToken],
  );
}

// ─── Silent (background) pushes ─────────────────────────────────────

/**
 * The exact APNs request a silent push makes — headers and body — as a PURE
 * function, so `scripts/widget-refresh-check.mjs` can pin the shape without a
 * network. The shape is the whole contract: `apns-push-type: background` with
 * priority 5 is the ONLY combination APNs accepts for a content-available push
 * (priority 10 on a background push is rejected on watchOS and throttled on
 * iOS), and the aps dict must carry NOTHING but `content-available` — an
 * `alert`, `sound` or `badge` beside it turns a wake-up into a banner.
 */
export function buildSilentPushRequest(
  deviceToken: string,
  type: string,
  data: Record<string, string>,
  topic: string,
  bearer: string,
): { headers: Record<string, string>; body: string } {
  return {
    headers: {
      ":method": "POST",
      ":path": `/3/device/${deviceToken}`,
      authorization: `bearer ${bearer}`,
      "apns-topic": topic,
      "apns-push-type": "background",
      "apns-priority": "5",
      "content-type": "application/json",
    },
    body: JSON.stringify({
      aps: { "content-available": 1 },
      type,
      data,
    }),
  };
}

type SilentPushTransport = (
  deviceToken: string,
  type: string,
  data: Record<string, string>,
  environment: DeviceTokenEnvironment,
) => Promise<boolean>;

let silentPushTransportOverride: SilentPushTransport | null = null;

/**
 * Test seam: route every silent push through `transport` instead of APNs.
 * Only the check scripts call it (there is no APNs key in CI, and a real send
 * would need one); pass null to restore the real sender.
 */
export function setSilentPushTransportForTesting(
  transport: SilentPushTransport | null,
): void {
  silentPushTransportOverride = transport;
}

/**
 * APNs silent push. Wakes the app to do background work; renders nothing.
 * Do not call directly — use sendSilentPushToUser.
 */
function sendSilentPushToDevice(
  deviceToken: string,
  type: string,
  data: Record<string, string> = {},
  environment: DeviceTokenEnvironment = defaultTokenEnvironment(),
): Promise<boolean> {
  if (silentPushTransportOverride) {
    return silentPushTransportOverride(deviceToken, type, data, environment);
  }
  return new Promise((resolve) => {
    const token = getApnsToken();
    if (!token || !APNS_BUNDLE_ID) {
      console.warn("[Push] APNs not configured, skipping silent push");
      resolve(false);
      return;
    }

    const { headers, body: apnsPayload } = buildSilentPushRequest(
      deviceToken,
      type,
      data,
      APNS_BUNDLE_ID,
      token,
    );

    const client = http2.connect(apnsHostForEnvironment(environment));

    client.on("error", (err) => {
      console.error("[Push] Silent HTTP/2 connection error:", err.message);
      client.close();
      resolve(false);
    });

    const req = client.request(headers);

    let responseData = "";
    let statusCode = 0;

    req.on("response", (headers) => {
      statusCode = headers[":status"] as number;
    });

    req.on("data", (chunk) => {
      responseData += chunk;
    });

    req.on("end", () => {
      client.close();
      if (statusCode === 200) {
        resolve(true);
      } else {
        console.error(
          `[Push] Silent APNs error ${statusCode}: ${responseData}`,
        );
        if (isDeadToken(statusCode, responseData)) {
          removeInvalidToken(deviceToken).catch(() => {});
        }
        resolve(false);
      }
    });

    req.on("error", (err) => {
      console.error("[Push] Silent request error:", err.message);
      client.close();
      resolve(false);
    });

    req.write(apnsPayload);
    req.end();
  });
}

/**
 * Silent push to an explicit list of devices (already selected by the caller,
 * e.g. only the ones declaring a capability). Same no-inbox, no-log, no-cap
 * contract as sendSilentPushToUser. Returns how many APNs accepted.
 */
export async function sendSilentPushToDevices(
  devices: { device_token: string; environment: string | null }[],
  type: string,
  data: Record<string, string> = {},
): Promise<number> {
  const results = await Promise.all(
    devices.map(({ device_token, environment }) =>
      sendSilentPushToDevice(
        device_token,
        type,
        data,
        normalizeTokenEnvironment(environment),
      ),
    ),
  );
  return results.filter(Boolean).length;
}

/**
 * Send a silent (content-available) push to every registered device of a user.
 * Skips throttling, quiet hours, in-app inbox storage, and notification_log writes.
 * These pushes are invisible to the user and have no per-day cap concern.
 */
export async function sendSilentPushToUser(
  userId: string,
  type: string,
  data: Record<string, string> = {},
): Promise<number> {
  const tokens = await db.query<{
    device_token: string;
    environment: string | null;
  }>("SELECT device_token, environment FROM device_tokens WHERE user_id = $1", [
    userId,
  ]);
  if (tokens.length === 0) return 0;

  const results = await Promise.all(
    tokens.map(({ device_token, environment }) =>
      sendSilentPushToDevice(
        device_token,
        type,
        data,
        normalizeTokenEnvironment(environment),
      ),
    ),
  );
  return results.filter(Boolean).length;
}

// ─── Quiet Hours & Batching ──────────────────────────────────────────

function isQuietHours(): boolean {
  const now = new Date();
  const etHour = parseInt(
    new Intl.DateTimeFormat("en-US", {
      timeZone: "America/New_York",
      hour: "numeric",
      hour12: false,
    }).format(now),
  );
  // Quiet hours: 10 PM (22) through 9:59 AM (9)
  return etHour >= 22 || etHour < 10;
}

export async function sendOrQueueCompetitionNotification(
  userId: string,
  type: "competition_started" | "competition_finished",
  competitionId: string,
  competitionName: string,
): Promise<void> {
  if (isQuietHours()) {
    await db.query(
      `INSERT INTO pending_notifications (user_id, type, competition_id, competition_name)
			VALUES ($1, $2, $3, $4)`,
      [userId, type, competitionId, competitionName],
    );
  } else {
    const title =
      type === "competition_started"
        ? "Competition started"
        : "Competition finished";
    const body =
      type === "competition_started"
        ? `${competitionName} has begun!`
        : `${competitionName} has finished!`;
    await sendPush(userId, {
      title,
      body,
      type,
      data: { competition_id: competitionId },
    });
  }
}

export interface PendingNotification {
  id: string;
  user_id: string;
  type: string;
  competition_id: string | null;
  competition_name: string;
  body: string | null;
  data: Record<string, string> | null;
  category: string | null;
  reason: string | null;
  created_at: string;
}

/**
 * For the `otherNotifs` half of the flush ONLY — deferred delivery of rows that
 * already paid, not new traffic.
 *
 * Those rows can only have come from sendPush's own quiet-hours or throttle
 * branch, and both call logNotificationSent before returning. Charging again at
 * flush double-bills the same notifications and can swallow the catch-up.
 *
 * It also repairs an exemption hole: a multi-item flush collapses everything
 * into ONE `competition_updates` digest, so a queued hype's cap exemption is
 * lost the moment it's folded in. Relabelling the digest would be worse — the
 * client routes on `type`, and a digest typed `hype_received` taps through to
 * the wrong screen.
 *
 * Do NOT extend this to the competition digest: those rows arrive uncharged
 * from sendOrQueueCompetitionNotification. The split is exact because the two
 * halves partition on competition_started/finished, which is precisely the set
 * that producer emits.
 */
const FLUSH_OPTS = { bypassDailyCap: true } as const;

/**
 * What a queued notification is called when it's summarized rather than sent.
 *
 * Plural nouns because a digest counts them: "3 comments, 2 hypes and 4 more".
 * A type with no entry here falls back to "updates", which is honest and
 * uninteresting — exactly the right treatment for a type nobody bothered to
 * name, and never a crash.
 */
const DIGEST_LABELS: Partial<Record<NotificationType, [string, string]>> = {
  post_comment: ["comment", "comments"],
  mention: ["mention", "mentions"],
  hype_received: ["hype", "hypes"],
  story_reaction: ["story reaction", "story reactions"],
  friend_request: ["friend request", "friend requests"],
  friend_request_reminder: ["friend request", "friend requests"],
  friend_request_accepted: ["new friend", "new friends"],
  friend_nudge: ["nudge", "nudges"],
  photo_ask: ["photo request", "photo requests"],
  friend_activity: ["friend's mile", "friends' miles"],
  friend_post: ["friend post", "friend posts"],
  friend_badge_earned: ["friend badge", "friend badges"],
  friend_personal_best: ["friend PR", "friend PRs"],
  friend_challenge_completed: ["friend challenge", "friend challenges"],
  badge_earned: ["badge", "badges"],
  personal_best: ["personal best", "personal bests"],
  challenge_won: ["challenge win", "challenge wins"],
  lead_change: ["lead change", "lead changes"],
  clash_tie: ["tie", "ties"],
  competition_milestone: ["competition milestone", "competition milestones"],
  competition_nudge: ["competition nudge", "competition nudges"],
  coauthor_invite: ["tag", "tags"],
  coauthor_accepted: ["tag accepted", "tags accepted"],
  crew_photo: ["crew photo", "crew photos"],
  crew_photo_nudge: ["crew photo nudge", "crew photo nudges"],
  ghost_beaten: ["ghost race", "ghost races"],
  streak_lost: ["streak update", "streak updates"],
  streak_broken: ["streak update", "streak updates"],
  weekly_recap: ["weekly recap", "weekly recaps"],
  year_in_miles: ["Year in Miles", "Year in Miles"],
};

/**
 * "3 comments, 2 hypes and 4 more" — the digest's body, under the title
 * "While you were away".
 *
 * Names the two biggest kinds and counts the rest. Two, because a push body
 * gets ~2 lines on a lock screen and a list of six categories is the same
 * unreadable wall the bare count was, with more words. Ordered by volume so
 * the named half is the half most likely to be why the user opens the app.
 */
function digestBody(pending: PendingNotification[]): string {
  const counts = new Map<
    string,
    { labels: [string, string]; count: number; forYou: boolean }
  >();
  for (const n of pending) {
    const labels = DIGEST_LABELS[n.type as NotificationType] ?? [
      "update",
      "updates",
    ];
    const forYou = BRIEFING_PRIORITY.includes(n.type as NotificationType);
    // Keyed on the PLURAL, so two types that read the same to a user
    // (streak_lost and streak_broken are both "streak updates") count as one
    // kind instead of two lines saying the same word.
    const entry = counts.get(labels[1]);
    if (entry) {
      entry.count += 1;
      entry.forYou = entry.forYou || forYou;
    } else counts.set(labels[1], { labels, count: 1, forYou });
  }
  // News addressed to the user is named before chatter however many hypes
  // there were — "a badge" must not become "and 2 more" behind 12 hypes —
  // then by volume. Ties keep insertion order (the query is ordered by
  // created_at and Array sort is stable), so a backlog always reads the same.
  const ranked = [...counts.values()].sort(
    (a, b) => Number(b.forYou) - Number(a.forYou) || b.count - a.count,
  );
  const named = ranked.slice(0, 2);
  const rest = pending.length - named.reduce((sum, e) => sum + e.count, 0);

  const parts = named.map(({ labels, count }) =>
    count === 1 ? `1 ${labels[0]}` : `${count} ${labels[1]}`,
  );
  if (rest > 0) parts.push(`${rest} more`);
  if (parts.length === 1) return parts[0];
  return `${parts.slice(0, -1).join(", ")} and ${parts[parts.length - 1]}`;
}

/**
 * What's ADDRESSED TO YOU, in the order a morning should tell you about it.
 * These are delivered as themselves (their own title, body and tap target);
 * everything else held overnight is chatter and becomes one summary line.
 */
const BRIEFING_PRIORITY: NotificationType[] = [
  "friend_request",
  "mention",
  "post_comment",
  "coauthor_invite",
  "competition_invite",
  "story_reaction",
  "friend_request_accepted",
  "coauthor_accepted",
  "challenge_won",
  "badge_earned",
  "personal_best",
  "streak_lost",
  "streak_broken",
  "crew_photo",
];

/**
 * Moot by morning: a "go walk!" nudge or a lead change from last night
 * describes a day that's over. They stay in the inbox; they don't ring.
 */
const STALE_BY_MORNING: NotificationType[] = [
  "friend_nudge",
  "photo_ask",
  "competition_nudge",
  "crew_photo_nudge",
  "lead_change",
];

/** How many kinds of "for you" news ring individually before the rest fold
 * into the summary — enough for a comment, a request and a tag, few enough
 * that the lock screen isn't a wall. */
const BRIEFING_INDIVIDUAL_KINDS = 3;

/** The calendar day of `at` in the user's zone (offset minutes; null = ET). */
function localDateKey(at: Date, offsetMinutes: number | null): string {
  if (offsetMinutes === null) {
    return new Intl.DateTimeFormat("en-CA", { timeZone: "America/New_York" }).format(at);
  }
  return new Date(at.getTime() + offsetMinutes * 60_000).toISOString().slice(0, 10);
}

/**
 * Is a held row due now? Never while the user is in their own quiet hours.
 * Quiet-held rows go the moment quiet hours end; cap-held rows once the
 * capped DAY is over (the cap resets with the day, and a capped "friend
 * walked" from 3 PM ringing at 4 PM is the noise the cap exists to stop).
 * The global competition queue keeps its daytime window.
 */
function isDue(
  row: PendingNotification,
  now: Date,
  offsetMinutes: number | null,
): boolean {
  if (row.reason === "cap") {
    return localDateKey(new Date(row.created_at), offsetMinutes) < localDateKey(now, offsetMinutes);
  }
  if (row.type === "competition_started" || row.type === "competition_finished") {
    const etHour = localHourFor(null, now);
    return etHour >= 9 && etHour < 22;
  }
  return true;
}

/**
 * The MORNING BRIEFING: deliver what was held overnight (or past the daily
 * cap) so nothing that matters gets lost in a count. Runs hourly; each user
 * is served when THEIR quiet hours end, in their own time zone.
 *
 * It used to be one 9 AM New York flush that collapsed everything into "3
 * comments, 2 hypes and 4 more" — so a friend request or a mention became a
 * number beside the hypes — and re-sent a single held push as "You have a
 * notification you missed" with no body and nowhere to tap.
 *
 * Now, per user: stale nudges and lead changes are dropped (still in the
 * inbox); up to `BRIEFING_INDIVIDUAL_KINDS` kinds of "for you" news ring as
 * themselves — same title, body and tap target as if they'd been sent live,
 * several of one kind as the newest plus "+N more"; everything else becomes
 * ONE summary line. Re-deliveries skip the inbox: the row was written when
 * the push was first held.
 */
export async function flushBatchedNotifications(): Promise<void> {
  const pending = await db.query<PendingNotification>(
    `SELECT id, user_id, type, competition_id, competition_name,
            body, data, category, reason, created_at
       FROM pending_notifications
      WHERE sent_at IS NULL
      ORDER BY user_id, created_at`,
  );
  if (pending.length === 0) return;

  const byUser = new Map<string, PendingNotification[]>();
  for (const row of pending) {
    const list = byUser.get(row.user_id);
    if (list) list.push(row);
    else byUser.set(row.user_id, [row]);
  }

  const now = new Date();
  let delivered = 0;
  for (const [userId, rows] of byUser) {
    const prefs = await getNotificationPreferences(userId);
    const offset = prefs.timezone_offset_minutes ?? null;
    if (
      prefs.quiet_hours_start !== null &&
      prefs.quiet_hours_end !== null &&
      hourInWindow(localHourFor(offset, now), prefs.quiet_hours_start, prefs.quiet_hours_end)
    ) {
      continue; // Still their night.
    }
    const due = rows.filter((r) => isDue(r, now, offset));
    if (due.length === 0) continue;

    await deliverBriefing(userId, due, now, offset);
    delivered += due.length;
    await db.query(
      `UPDATE pending_notifications SET sent_at = NOW() WHERE id = ANY($1::uuid[])`,
      [due.map((r) => r.id)],
    );
  }

  if (delivered > 0) {
    console.log(`[Push] Morning briefing delivered ${delivered} held notifications`);
  }
}

/** What a briefing will send, decided without sending — exported so a check
 * can pin the ordering and folding rules without a live APNs. */
export interface BriefingPlan {
  /** Rung as themselves (skipInbox: their inbox row already exists). */
  individual: PushPayload[];
  /** The one summary line for everything else, if anything is left. */
  summary: { title: string; body: string; count: number } | null;
  /** Rows dropped as stale by morning. */
  droppedStale: number;
  competition: PendingNotification[];
}

export function planBriefing(
  rows: PendingNotification[],
  now: Date,
  offset: number | null,
): BriefingPlan {
  const competition = rows.filter(
    (n) => n.type === "competition_started" || n.type === "competition_finished",
  );
  const today = localDateKey(now, offset);
  const nonComp = rows.filter(
    (n) => n.type !== "competition_started" && n.type !== "competition_finished",
  );
  const others = nonComp.filter(
    (n) =>
      !(
        STALE_BY_MORNING.includes(n.type as NotificationType) &&
        localDateKey(new Date(n.created_at), offset) < today
      ),
  );
  const droppedStale = nonComp.length - others.length;

  // Group by type, newest last (rows arrive ordered by created_at).
  const groups = new Map<string, PendingNotification[]>();
  for (const n of others) {
    const g = groups.get(n.type);
    if (g) g.push(n);
    else groups.set(n.type, [n]);
  }
  const forYou = [...groups.entries()]
    .filter(([type]) => BRIEFING_PRIORITY.includes(type as NotificationType))
    .sort(
      ([a], [b]) =>
        BRIEFING_PRIORITY.indexOf(a as NotificationType) -
        BRIEFING_PRIORITY.indexOf(b as NotificationType),
    )
    .slice(0, BRIEFING_INDIVIDUAL_KINDS);

  const individual: PushPayload[] = forYou.map(([, group]) => {
    const newest = group[group.length - 1];
    if (newest.body === null) {
      // Held before payloads were kept: the old one-liner is all we have.
      return {
        title: newest.competition_name || "Notification",
        body:
          group.length > 1
            ? `You have ${group.length} notifications you missed`
            : "You have a notification you missed",
        type: newest.type as NotificationType,
      };
    }
    return {
      title: newest.competition_name,
      body: group.length > 1 ? `${newest.body} · +${group.length - 1} more` : newest.body,
      type: newest.type as NotificationType,
      ...(newest.data ? { data: newest.data } : {}),
      ...(newest.category ? { category: newest.category } : {}),
    };
  });

  const ringing = new Set(forYou.map(([type]) => type));
  const rest = others.filter((n) => !ringing.has(n.type));
  if (rest.length === 1 && rest[0].body !== null && individual.length === 0) {
    // One thing held, and it isn't "for you": still deliver it as itself.
    const n = rest[0];
    individual.push({
      title: n.competition_name,
      body: n.body!,
      type: n.type as NotificationType,
      ...(n.data ? { data: n.data } : {}),
    });
    return { individual, summary: null, droppedStale, competition };
  }
  const summary =
    rest.length === 0
      ? null
      : {
          title: individual.length > 0 ? "Also while you were away" : "While you were away",
          body: digestBody(rest),
          count: rest.length,
        };
  return { individual, summary, droppedStale, competition };
}

async function deliverBriefing(
  userId: string,
  rows: PendingNotification[],
  now: Date,
  offset: number | null,
): Promise<void> {
  const plan = planBriefing(rows, now, offset);
  // Competition start/finish keep their own digest (they were never charged
  // to the cap — see the note on FLUSH_OPTS).
  if (plan.competition.length > 0) await deliverCompetitionDigest(userId, plan.competition);
  for (const payload of plan.individual) {
    await sendPush(userId, payload, { ...FLUSH_OPTS, skipInbox: true });
  }
  if (!plan.summary) return;
  // The summary says what it holds; the type decides where it lands (only
  // the inbox can show a digest's contents) — `activity_digest` for devices
  // that route it, `competition_updates` for shipped builds that don't.
  const routesDigest = await userSupports(userId, CLIENT_FEATURES.activityDigestV1).catch(
    () => false,
  );
  await sendPush(
    userId,
    {
      title: plan.summary.title,
      body: plan.summary.body,
      type: routesDigest ? "activity_digest" : "competition_updates",
      data: { missed_count: String(plan.summary.count) },
    },
    FLUSH_OPTS,
  );
}

async function deliverCompetitionDigest(
  userId: string,
  compNotifs: PendingNotification[],
): Promise<void> {
  const starts = compNotifs.filter((n) => n.type === "competition_started");
  const finishes = compNotifs.filter((n) => n.type === "competition_finished");

  let title: string;
  let body: string;
  let type: NotificationType;
  let data: Record<string, string> | undefined;

  if (starts.length > 0 && finishes.length > 0) {
    title = "Competition updates";
    body = "You have several updates to your competitions — open to check in";
    type = "competition_updates";
  } else if (starts.length === 1) {
    title = "Competition started";
    body = `${starts[0].competition_name} has begun!`;
    type = "competition_started";
    data = starts[0].competition_id ? { competition_id: starts[0].competition_id } : undefined;
  } else if (starts.length > 1) {
    title = "Competitions started";
    body = "Multiple competitions have started — open to check in";
    type = "competition_started";
  } else if (finishes.length === 1) {
    title = "Competition finished";
    body = `${finishes[0].competition_name} has finished!`;
    type = "competition_finished";
    data = finishes[0].competition_id ? { competition_id: finishes[0].competition_id } : undefined;
  } else {
    title = "Competitions finished";
    body = "Multiple competitions have finished — open to check in";
    type = "competition_finished";
  }

  // NO FLUSH_OPTS here, deliberately: competition_started/finished are the
  // one kind queued by sendOrQueueCompetitionNotification, which inserts
  // straight into pending_notifications without charging the ledger. They
  // are also HIGH_PRIORITY, so sendPush's own queueing branches never see
  // them — this digest is their FIRST charge, not a second one.
  await sendPush(userId, { title, body, type, ...(data ? { data } : {}) });
}

// ─── Nudge Rate Limiting ─────────────────────────────────────────────

export async function canNudge(
  competitionId: string,
  senderId: string,
  targetId: string,
): Promise<boolean> {
  if (await hasUnlimitedActions(senderId)) return true;
  const result = await db.query(
    `SELECT id FROM nudge_log
		WHERE competition_id = $1 AND sender_id = $2 AND target_id = $3
			AND created_at >= ${START_OF_TODAY_ET_SQL}
		LIMIT 1`,
    [competitionId, senderId, targetId],
  );
  return result.length === 0;
}

export async function logNudge(
  competitionId: string,
  senderId: string,
  targetId: string,
): Promise<void> {
  // The log is pruned after 7 days; the lifetime counter the nudge medals
  // read is bumped in the SAME statement so the two can never drift.
  await db.query(
    `WITH logged AS (
       INSERT INTO nudge_log (competition_id, sender_id, target_id) VALUES ($1, $2, $3)
       RETURNING sender_id
     )
     UPDATE users SET nudges_sent_total = nudges_sent_total + 1
     WHERE user_id IN (SELECT sender_id FROM logged)`,
    [competitionId, senderId, targetId],
  );
}

// ─── Friend Nudge Rate Limiting ─────────────────────────────────────

/** Log truth: has the sender already nudged this friend today (ET day)?
 * Independent of any rate-limit bypass — unlimited (admin) nudgers still
 * want to SEE that they've nudged, even though they may nudge again. */
export async function hasNudgedFriendToday(
  senderId: string,
  targetId: string,
): Promise<boolean> {
  const result = await db.query(
    `SELECT id FROM friend_nudge_log
		WHERE sender_id = $1 AND target_id = $2
			AND created_at >= ${START_OF_TODAY_ET_SQL}
		LIMIT 1`,
    [senderId, targetId],
  );
  return result.length > 0;
}

export async function canFriendNudge(
  senderId: string,
  targetId: string,
): Promise<boolean> {
  if (await hasUnlimitedActions(senderId)) return true;
  return !(await hasNudgedFriendToday(senderId, targetId));
}

export async function logFriendNudge(
  senderId: string,
  targetId: string,
): Promise<void> {
  // Same statement as the lifetime counter — see logNudge.
  await db.query(
    `WITH logged AS (
       INSERT INTO friend_nudge_log (sender_id, target_id) VALUES ($1, $2)
       RETURNING sender_id
     )
     UPDATE users SET nudges_sent_total = nudges_sent_total + 1
     WHERE user_id IN (SELECT sender_id FROM logged)`,
    [senderId, targetId],
  );
}

// ─── Photo asks ("show us your walk"): one per sender→friend per day ──────

export async function canPhotoAsk(
  senderId: string,
  targetId: string,
): Promise<boolean> {
  if (await hasUnlimitedActions(senderId)) return true;
  const result = await db.query(
    `SELECT id FROM photo_ask_log
		WHERE sender_id = $1 AND target_id = $2
			AND created_at >= ${START_OF_TODAY_ET_SQL}
		LIMIT 1`,
    [senderId, targetId],
  );
  return result.length === 0;
}

export async function logPhotoAsk(
  senderId: string,
  targetId: string,
): Promise<void> {
  await db.query(
    `INSERT INTO photo_ask_log (sender_id, target_id) VALUES ($1, $2)`,
    [senderId, targetId],
  );
}

// ─── Flex Rate Limiting (per sender→target per day, across all competitions) ──

export async function canFlex(
  senderId: string,
  targetId: string,
): Promise<boolean> {
  if (await hasUnlimitedActions(senderId)) return true;
  const result = await db.query(
    `SELECT id FROM flex_log
		WHERE sender_id = $1 AND target_id = $2
			AND created_at >= ${START_OF_TODAY_ET_SQL}
		LIMIT 1`,
    [senderId, targetId],
  );
  return result.length === 0;
}

export async function logFlex(
  senderId: string,
  targetId: string,
  competitionId: string,
  message: string | null,
): Promise<void> {
  await db.query(
    `INSERT INTO flex_log (sender_id, target_id, competition_id, message) VALUES ($1, $2, $3, $4)`,
    [senderId, targetId, competitionId, message],
  );
}

// ─── Badges & Challenges ────────────────────────────────────────────

interface BadgeEarnedPayload {
  badgeId: string;
  name: string;
  description: string;
  rarity: "common" | "rare" | "legendary";
  icon: string;
}

interface ChallengeCompletedPayload {
  localDate: string;
  challengeKey: string;
  challengeTitle: string;
}

/**
 * Push the user themselves when they earn a new badge.
 */
export async function fireBadgeEarnedPush(
  userId: string,
  badge: BadgeEarnedPayload,
): Promise<void> {
  await sendPush(userId, {
    title: "🏅 Medal Unlocked",
    body: `${badge.name} — ${badge.description}`,
    type: "badge_earned",
    data: {
      badge_id: badge.badgeId,
      rarity: badge.rarity,
      icon: badge.icon,
    },
  });
}

/** How many medals one evaluation may announce one push at a time. */
export const BADGE_PUSH_BURST_LIMIT = 3;

/**
 * ONE push for a burst of medals — a Recalibrate that finds seven, or an
 * upload that crosses several thresholds at once — instead of one banner per
 * medal. Same `badge_earned` type (every shipped build routes it to the
 * medals screen) with `badge_id` = the rarest of them so that routing still
 * has a medal to land on; `count`/`source` are additive, and every value is a
 * STRING (the inbox decodes `data` as [String: String]).
 */
export async function fireBadgeSummaryPush(
  userId: string,
  badges: BadgeEarnedPayload[],
  source: "recalibrate" | "upload",
): Promise<void> {
  if (badges.length === 0) return;
  const rank = { legendary: 0, rare: 1, common: 2 } as const;
  const lead = [...badges].sort((a, b) => rank[a.rarity] - rank[b.rarity])[0];
  await sendPush(userId, {
    title: `🏅 ${badges.length} Medals Unlocked`,
    body:
      source === "recalibrate"
        ? `Recalibrating found ${badges.length} medals you'd already earned, including ${lead.name}.`
        : `${lead.name} and ${badges.length - 1} more — open your medals to see them all.`,
    type: "badge_earned",
    data: {
      badge_id: lead.badgeId,
      rarity: lead.rarity,
      icon: lead.icon,
      count: String(badges.length),
      source,
    },
  });
}

/**
 * Announce medals to their owner: one push each up to
 * BADGE_PUSH_BURST_LIMIT, one summary push above it. Returns whether the
 * burst was summarized, so a caller can hold its friend fan-out too.
 */
export async function deliverBadgeAwards(
  userId: string,
  badges: BadgeEarnedPayload[],
  source: "recalibrate" | "upload",
): Promise<{ summarized: boolean }> {
  if (badges.length > BADGE_PUSH_BURST_LIMIT) {
    await fireBadgeSummaryPush(userId, badges, source);
    return { summarized: true };
  }
  await Promise.all(
    badges.map((b) =>
      fireBadgeEarnedPush(userId, b).catch((err) =>
        console.error("Error firing badge_earned push:", err?.message ?? err),
      ),
    ),
  );
  return { summarized: false };
}

/**
 * Apply the sender's outgoing audience setting to a friend fan-out and the
 * recipients' incoming audience filter. Returns the final recipient list, or
 * null when nothing should send now ('none', or 'ask' — in which case the
 * payload has been queued in pending_friend_notifications for confirmation).
 */
async function resolveFriendFanOutRecipients(
  senderId: string,
  eventType: AudienceEventType,
  payload: PushPayload,
  workoutId: string | null = null,
): Promise<string[] | null> {
  const outgoing = await resolveAudience(senderId, "outgoing", eventType, "");
  if (outgoing === "none") return null;
  if (outgoing === "ask") {
    // Pass workoutId when available so the partial unique index dedupes
    // re-queued pendings (e.g. PR re-detection on a same-day re-upload).
    await queuePendingFriendNotification(
      senderId,
      eventType,
      "",
      workoutId,
      payload,
    );
    return null;
  }

  let friendIds = await getAcceptedFriendIds(senderId);
  if (outgoing === "close") {
    friendIds = await restrictToCloseFriends(senderId, friendIds);
  }
  if (friendIds.length === 0) return [];
  return filterByIncomingAudience(friendIds, senderId, eventType, "");
}

/**
 * Fan out a rare+ badge to every accepted friend. Throttled 1/hour per (sender, recipient).
 */
export async function fanOutFriendBadgePush(
  senderId: string,
  badge: BadgeEarnedPayload,
): Promise<void> {
  const sender = await getSenderDisplayName(senderId);
  const payload: PushPayload = {
    title: `${sender} earned a medal`,
    body: `${badge.name} — ${badge.rarity}`,
    type: "friend_badge_earned",
    data: {
      sender_id: senderId,
      badge_id: badge.badgeId,
      badge_name: badge.name,
      rarity: badge.rarity,
    },
  };

  const friendIds = await resolveFriendFanOutRecipients(
    senderId,
    "badge_earned",
    payload,
  );
  if (!friendIds || friendIds.length === 0) return;

  for (const friendId of friendIds) {
    const okToPush = await passesFriendBadgeThrottle(senderId, friendId);
    if (!okToPush) continue;

    sendPush(friendId, payload).catch((err) =>
      console.error("[Push] friend_badge_earned send failed:", err.message),
    );
  }
}

function formatPersonalBestBody(
  prType: "fastest_mile" | "most_miles_day",
  newValue: number,
): string {
  if (prType === "fastest_mile") {
    const totalSeconds = Math.round(newValue);
    const minutes = Math.floor(totalSeconds / 60);
    const seconds = totalSeconds % 60;
    const paceStr = `${minutes}:${seconds.toString().padStart(2, "0")}`;
    return `Fastest mile — ${paceStr} pace`;
  }
  const milesStr = newValue >= 10 ? newValue.toFixed(1) : newValue.toFixed(2);
  return `Most miles in a day — ${milesStr} mi`;
}

function personalBestLabel(
  prType: "fastest_mile" | "most_miles_day",
  newValue: number,
): string {
  if (prType === "fastest_mile") {
    const totalSeconds = Math.round(newValue);
    const minutes = Math.floor(totalSeconds / 60);
    const seconds = totalSeconds % 60;
    return `fastest mile (${minutes}:${seconds.toString().padStart(2, "0")})`;
  }
  const milesStr = newValue >= 10 ? newValue.toFixed(1) : newValue.toFixed(2);
  return `most miles in a day (${milesStr} mi)`;
}

/**
 * Fan out a personal-best to every accepted friend. No throttle — each PR
 * dimension is its own event, and a single workout breaking both PRs should
 * produce two distinct inbox rows so the viewer can hype each independently.
 */
export async function fanOutFriendPersonalBestPush(
  senderId: string,
  prType: "fastest_mile" | "most_miles_day",
  newValue: number,
  workoutId: string,
): Promise<void> {
  const sender = await getSenderDisplayName(senderId);
  const payload: PushPayload = {
    title: `${sender} set a new personal best`,
    body: formatPersonalBestBody(prType, newValue),
    type: "friend_personal_best",
    data: {
      sender_id: senderId,
      pr_type: prType,
      pr_label: personalBestLabel(prType, newValue),
      new_value: String(newValue),
      workout_id: workoutId,
    },
  };

  const friendIds = await resolveFriendFanOutRecipients(
    senderId,
    "personal_best",
    payload,
    workoutId,
  );
  if (!friendIds || friendIds.length === 0) return;

  for (const friendId of friendIds) {
    const allowed = await shouldSendNotification(
      friendId,
      senderId,
      "friend_personal_best",
    );
    if (!allowed) continue;

    sendPush(friendId, payload).catch((err) =>
      console.error("[Push] friend_personal_best send failed:", err.message),
    );
  }
}

const RACE_DISPLAY_NAMES: Record<string, string> = {
  "1mi": "1 mile",
  "2mi": "2 mile",
  "5k": "5K",
  "5mi": "5 mile",
  "10k": "10K",
  "15k": "15K",
  half: "half marathon",
  marathon: "marathon",
};

function formatRaceDuration(sec: number): string {
  const s = Math.round(sec);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const ss = s % 60;
  const pad = (n: number) => n.toString().padStart(2, "0");
  return h > 0 ? `${h}:${pad(m)}:${pad(ss)}` : `${m}:${pad(ss)}`;
}

/**
 * Fan out a race-distance PR (best time for 5K, 10K, half, etc.) to every
 * accepted friend. Reuses the friend_personal_best notification category so it
 * inherits the existing user-facing on/off toggle and audience gating — no new
 * settings surface. pr_type is `race_<key>` so clients can distinguish it.
 */
export async function fanOutFriendRacePrPush(
  senderId: string,
  distanceKey: string,
  durationSec: number,
  workoutId: string,
): Promise<void> {
  const sender = await getSenderDisplayName(senderId);
  const name = RACE_DISPLAY_NAMES[distanceKey] ?? distanceKey;
  const timeStr = formatRaceDuration(durationSec);
  const payload: PushPayload = {
    title: `${sender} set a new ${name} PR`,
    body: `${timeStr} — new personal record 🏃`,
    type: "friend_personal_best",
    data: {
      sender_id: senderId,
      pr_type: `race_${distanceKey}`,
      pr_label: `${name} PR (${timeStr})`,
      new_value: String(durationSec),
      workout_id: workoutId,
    },
  };

  const friendIds = await resolveFriendFanOutRecipients(
    senderId,
    "personal_best",
    payload,
    workoutId,
  );
  if (!friendIds || friendIds.length === 0) return;

  for (const friendId of friendIds) {
    const allowed = await shouldSendNotification(
      friendId,
      senderId,
      "friend_personal_best",
    );
    if (!allowed) continue;

    sendPush(friendId, payload).catch((err) =>
      console.error("[Push] friend_race_pr send failed:", err.message),
    );
  }
}

/**
 * Fan out a daily-challenge completion to every accepted friend.
 */
export async function fanOutFriendChallengePush(
  senderId: string,
  completion: ChallengeCompletedPayload,
): Promise<void> {
  const sender = await getSenderDisplayName(senderId);
  const payload: PushPayload = {
    title: `${sender} finished today's challenge`,
    body: completion.challengeTitle,
    type: "friend_challenge_completed",
    data: {
      sender_id: senderId,
      challenge_key: completion.challengeKey,
      challenge_title: completion.challengeTitle,
      local_date: completion.localDate,
    },
  };

  const friendIds = await resolveFriendFanOutRecipients(
    senderId,
    "challenge_completed",
    payload,
  );
  if (!friendIds || friendIds.length === 0) return;

  for (const friendId of friendIds) {
    sendPush(friendId, payload).catch((err) =>
      console.error(
        "[Push] friend_challenge_completed send failed:",
        err.message,
      ),
    );
  }
}

async function getAcceptedFriendIds(userId: string): Promise<string[]> {
  const rows = await db.query<{ friend_id: string }>(
    `SELECT friend_id FROM friendships WHERE user_id = $1 AND status = 'accepted'`,
    [userId],
  );
  return rows.map((r) => r.friend_id);
}

async function getSenderDisplayName(userId: string): Promise<string> {
  const rows = await db.query<{
    first_name: string | null;
    username: string | null;
  }>(`SELECT first_name, username FROM users WHERE user_id = $1`, [userId]);
  const row = rows[0];
  return row?.first_name || row?.username || "A friend";
}

// Throttle friend_badge_earned to at most 1 per sender→recipient per hour to avoid multi-badge-day spam.
async function passesFriendBadgeThrottle(
  senderId: string,
  recipientId: string,
): Promise<boolean> {
  const rows = await db.query<{ count: string }>(
    `SELECT COUNT(*)::text AS count FROM in_app_notifications
		WHERE user_id = $1 AND type = 'friend_badge_earned'
		  AND (data->>'sender_id') = $2
		  AND created_at > NOW() - INTERVAL '1 hour'`,
    [recipientId, senderId],
  );
  return parseInt(rows[0]?.count ?? "0", 10) === 0;
}

// ─── Cleanup ────────────────────────────────────────────────────────

/**
 * Clean up old log entries to prevent unbounded table growth.
 * Should be called daily via cron.
 */
export async function cleanupNotificationLogs(): Promise<void> {
  const results = await Promise.all([
    db.query(
      `DELETE FROM notification_log WHERE created_at < NOW() - INTERVAL '30 days'`,
    ),
    db.query(
      `DELETE FROM pending_notifications WHERE sent_at IS NOT NULL AND sent_at < NOW() - INTERVAL '7 days'`,
    ),
    db.query(
      `DELETE FROM nudge_log WHERE created_at < NOW() - INTERVAL '7 days'`,
    ),
    db.query(
      `DELETE FROM friend_nudge_log WHERE created_at < NOW() - INTERVAL '7 days'`,
    ),
    db.query(
      `DELETE FROM photo_ask_log WHERE created_at < NOW() - INTERVAL '7 days'`,
    ),
    db.query(
      `DELETE FROM friend_request_log WHERE created_at < NOW() - INTERVAL '7 days'`,
    ),
    db.query(
      `DELETE FROM flex_log WHERE created_at < NOW() - INTERVAL '30 days'`,
    ),
  ]);
  console.log("[Cleanup] Cleaned up old notification logs");
}

// ─── Live Activity pushes ───────────────────────────────────────────

export type LiveActivityEvent = "update" | "end";

export interface LiveActivityPush {
  event: LiveActivityEvent;
  /** The activity's ContentState, exactly as the app's Codable reads it. */
  contentState: Record<string, unknown>;
  /** Lights the screen and plays a sound with the update (ActivityKit alert). */
  alert?: { title: string; body: string };
  /** Unix seconds: when iOS removes an ended activity from the lock screen. */
  dismissalDate?: number;
  /** Unix seconds: when the activity reads as stale. */
  staleDate?: number;
}

/**
 * The exact APNs request a Live Activity push makes, as a PURE function so
 * `scripts/buddy-live-activity-check.mjs` can pin it without a network. The
 * contract: topic `<bundle>.push-type.liveactivity`, `apns-push-type:
 * liveactivity`, and an aps dict of `timestamp` + `event` + `content-state`
 * (plus the optional alert / dismissal / stale dates). Anything else and
 * APNs rejects it, or worse accepts it and the lock screen never changes.
 */
export function buildLiveActivityPushRequest(
  pushToken: string,
  push: LiveActivityPush,
  bundleId: string,
  bearer: string,
  nowSeconds: number = Math.floor(Date.now() / 1000),
): { headers: Record<string, string>; body: string } {
  const aps: Record<string, unknown> = {
    timestamp: nowSeconds,
    event: push.event,
    "content-state": push.contentState,
  };
  if (push.alert) {
    aps.alert = { title: push.alert.title, body: push.alert.body };
    aps.sound = "default";
  }
  if (push.dismissalDate !== undefined) aps["dismissal-date"] = push.dismissalDate;
  if (push.staleDate !== undefined) aps["stale-date"] = push.staleDate;
  return {
    headers: {
      ":method": "POST",
      ":path": `/3/device/${pushToken}`,
      authorization: `bearer ${bearer}`,
      "apns-topic": `${bundleId}.push-type.liveactivity`,
      "apns-push-type": "liveactivity",
      "apns-priority": "10",
      "content-type": "application/json",
    },
    body: JSON.stringify({ aps }),
  };
}

/** `ok`, a token APNs says is gone (delete it), or another failure. */
export type LiveActivitySendResult = "ok" | "dead" | "failed";

type LiveActivityTransport = (
  pushToken: string,
  push: LiveActivityPush,
  environment: DeviceTokenEnvironment,
) => Promise<LiveActivitySendResult>;

let liveActivityTransportOverride: LiveActivityTransport | null = null;

/** Test seam, like `setSilentPushTransportForTesting`. */
export function setLiveActivityTransportForTesting(
  transport: LiveActivityTransport | null,
): void {
  liveActivityTransportOverride = transport;
}

/**
 * Push one update (or the end) to a Live Activity by its ActivityKit push
 * token. No inbox row, no notification_log, no cap: it changes a lock-screen
 * card the user already has, it isn't a new notification.
 */
export function sendLiveActivityPush(
  pushToken: string,
  push: LiveActivityPush,
  environment?: string | null,
): Promise<LiveActivitySendResult> {
  const env = normalizeTokenEnvironment(environment);
  if (liveActivityTransportOverride) {
    return liveActivityTransportOverride(pushToken, push, env);
  }
  return new Promise((resolve) => {
    const token = getApnsToken();
    if (!token || !APNS_BUNDLE_ID) {
      resolve("failed");
      return;
    }
    const { headers, body } = buildLiveActivityPushRequest(
      pushToken,
      push,
      APNS_BUNDLE_ID,
      token,
    );
    const client = http2.connect(apnsHostForEnvironment(env));
    client.on("error", (err) => {
      console.error("[Push] Live Activity connection error:", err.message);
      client.close();
      resolve("failed");
    });
    const req = client.request(headers);
    let responseData = "";
    let statusCode = 0;
    req.on("response", (h) => {
      statusCode = h[":status"] as number;
    });
    req.on("data", (chunk) => {
      responseData += chunk;
    });
    req.on("end", () => {
      client.close();
      if (statusCode === 200) return resolve("ok");
      console.error(`[Push] Live Activity APNs error ${statusCode}: ${responseData}`);
      resolve(isDeadToken(statusCode, responseData) ? "dead" : "failed");
    });
    req.on("error", (err) => {
      console.error("[Push] Live Activity request error:", err.message);
      client.close();
      resolve("failed");
    });
    req.write(body);
    req.end();
  });
}
