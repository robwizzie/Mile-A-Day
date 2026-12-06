import {
  pgTable,
  index,
  uuid,
  text,
  timestamp,
  foreignKey,
  unique,
  serial,
  varchar,
  integer,
  doublePrecision,
  numeric,
  date,
  boolean,
  check,
  jsonb,
  inet,
  uniqueIndex,
  bigserial,
  primaryKey,
  smallint,
} from "drizzle-orm/pg-core";
import { sql } from "drizzle-orm";

// One row per friend_request push actually SENT. Deliberately not derived from
// `friendships`: decline and cancel DELETE the row, so counting friendships
// would let a send/cancel/send loop re-trigger pushes for free and would
// under-count a mass-add sweep. Mirrors friend_nudge_log.
export const friendRequestLog = pgTable(
  "friend_request_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    senderId: text("sender_id").notNull(),
    targetId: text("target_id").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_friend_request_log_lookup").using(
      "btree",
      table.senderId.asc().nullsLast(),
      table.targetId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
  ],
);

export const friendNudgeLog = pgTable(
  "friend_nudge_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    senderId: text("sender_id").notNull(),
    targetId: text("target_id").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_friend_nudge_log_lookup").using(
      "btree",
      table.senderId.asc().nullsLast(),
      table.targetId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
  ],
);

// "Show us your walk": a friend who has done their mile but not posted can be
// asked for a photo, once per sender→friend per day (same shape and clock as
// friend_nudge_log). Insert-only.
export const photoAskLog = pgTable(
  "photo_ask_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    senderId: text("sender_id").notNull(),
    targetId: text("target_id").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_photo_ask_log_lookup").using(
      "btree",
      table.senderId.asc().nullsLast(),
      table.targetId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
  ],
);

// Lightweight client feature telemetry — one row per meaningful use of a
// feature the DB can't otherwise see (a flyover PLAY leaves no other trace).
// Feeds the admin adoption panel through the same ADOPTION_SOURCES walk as
// every DB-derived feature, so the numbers stay comparable. The write path
// validates `feature` against an allowlist; growth is bounded by the events
// being explicit user actions.
export const featureEvents = pgTable(
  "feature_events",
  {
    id: bigserial({ mode: "number" }).primaryKey().notNull(),
    userId: varchar("user_id", { length: 255 }).notNull(),
    feature: varchar({ length: 50 }).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_feature_events_feature_at").using(
      "btree",
      table.feature.asc().nullsLast(),
      table.createdAt.asc().nullsLast(),
    ),
  ],
);

// MetricKit diagnostics from the iOS app (crashes, hangs, CPU / disk-write
// exceptions, and the daily metrics summary) — the app ships no third-party
// crash SDK, so this table IS the crash reporter. Written only by
// POST /diagnostics/metrickit, which trims each payload, derives `signature`
// (a stable hash of kind + exception + top frames, for grouping) and caps a
// user at a fixed number of rows per rolling day. `client_id` makes the
// client's retry-on-next-launch idempotent. Pruned past 90 days by
// `diagnostics.prune` (diagnosticsCron). No FK to users, like the other
// *_log tables: account deletion removes the rows explicitly.
export const clientDiagnostics = pgTable(
  "client_diagnostics",
  {
    id: bigserial({ mode: "number" }).primaryKey().notNull(),
    userId: varchar("user_id", { length: 255 }).notNull(),
    clientId: varchar("client_id", { length: 64 }),
    kind: varchar({ length: 32 }).notNull(),
    appVersion: varchar("app_version", { length: 32 }),
    build: varchar({ length: 32 }),
    osVersion: varchar("os_version", { length: 64 }),
    deviceModel: varchar("device_model", { length: 64 }),
    signature: varchar({ length: 32 }).notNull(),
    summary: varchar({ length: 300 }),
    payload: jsonb().notNull(),
    receivedAt: timestamp("received_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    occurredAt: timestamp("occurred_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    index("idx_client_diagnostics_kind_received").using(
      "btree",
      table.kind.asc().nullsLast(),
      table.receivedAt.asc().nullsLast(),
    ),
    index("idx_client_diagnostics_signature").using(
      "btree",
      table.signature.asc().nullsLast(),
      table.receivedAt.desc().nullsFirst(),
    ),
    index("idx_client_diagnostics_user_received").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.receivedAt.desc().nullsFirst(),
    ),
    uniqueIndex("uq_client_diagnostics_user_client").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.clientId.asc().nullsLast(),
    ),
  ],
);

export const workoutSplits = pgTable(
  "workout_splits",
  {
    id: serial().primaryKey().notNull(),
    workoutId: varchar("workout_id", { length: 255 }).notNull(),
    splitNumber: integer("split_number").notNull(),
    splitDuration: doublePrecision("split_duration").notNull(),
    splitDistance: doublePrecision("split_distance"),
    splitPace: doublePrecision("split_pace"),
  },
  (table) => [
    index("idx_splits_time").using(
      "btree",
      table.splitDuration.asc().nullsLast(),
    ),
    index("idx_splits_workout").using(
      "btree",
      table.workoutId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.workoutId],
      foreignColumns: [workouts.workoutId],
      name: "workout_splits_workout_id_fkey",
    }).onDelete("cascade"),
    unique("workout_splits_workout_id_split_number_key").on(
      table.workoutId,
      table.splitNumber,
    ),
  ],
);

export const flexLog = pgTable(
  "flex_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    senderId: text("sender_id").notNull(),
    targetId: text("target_id").notNull(),
    competitionId: text("competition_id").notNull(),
    message: text(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_flex_log_lookup").using(
      "btree",
      table.senderId.asc().nullsLast(),
      table.targetId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
  ],
);

export const users = pgTable(
  "users",
  {
    userId: text("user_id").primaryKey().notNull(),
    username: varchar({ length: 30 }),
    email: varchar({ length: 255 }),
    firstName: varchar("first_name", { length: 50 }),
    lastName: varchar("last_name", { length: 50 }),
    appleSub: varchar("apple_sub", { length: 255 }).notNull(),
    profileImageUrl: text("profile_image_url"),
    bio: text(),
    // Profile banner (Twitter-style header). `profile_banner_url` is an
    // uploaded image under /uploads/profile-banners (null = none, draw the
    // gradient); `profile_banner_style` names one of the client's gradient
    // presets (validated against BANNER_STYLES in usersController) and is
    // what draws whenever there is no image. Both nullable, no default —
    // additive, no table rewrite, every existing row reads "default look".
    profileBannerUrl: text("profile_banner_url"),
    profileBannerStyle: varchar("profile_banner_style", { length: 24 }),
    role: varchar({ length: 20 }).default("user"),
    goalMiles: numeric("goal_miles").default("1.0").notNull(),
    currentStreak: integer("current_streak").default(0).notNull(),
    // All-time longest streak. RATCHETED: only ever raised, via
    // GREATEST(longest_streak, …) at the current_streak write sites
    // (refreshCurrentStreak) and the streak-eras read path. Historical values
    // are filled by db/backfillLongestStreaks.ts after boot; until it lands a
    // row reads 0 and API responses degrade to max(0, current streak).
    longestStreak: integer("longest_streak").default(0).notNull(),
    // Stored streak snapshot — what current_streak DESCRIBES, so reads never
    // recompute it (streakFeatureCore.refreshStoredStreak is the only writer):
    //   streak_start_date    first day of the stored run (null at 0)
    //   streak_valid_through last LOCAL day the stored number still stands
    //                        without a recompute (= last counted day + 1, or
    //                        the day a bridging pause ends); null = frozen by
    //                        an open injury pause, i.e. never expires
    //   streak_computed_at   null = row never computed by the snapshot code
    //                        (legacy) → healed on first read / boot sweep
    // Reads apply the decay themselves (effectiveStreakSql / readStoredStreak):
    // a row past streak_valid_through reads 0 without touching workouts.
    streakStartDate: date("streak_start_date"),
    streakValidThrough: date("streak_valid_through"),
    streakComputedAt: timestamp("streak_computed_at", {
      withTimezone: true,
      mode: "string",
    }),
    // One-time acceptance of the UGC terms / EULA, required before a user can
    // post photos (App Store Guideline 1.2). Null = not yet accepted.
    termsAcceptedAt: timestamp("terms_accepted_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Onboarding personalization captured at signup (all optional — collected on
    // a skippable step). `referralSource` is one of a fixed catalog (app_store,
    // friend, instagram, tiktok, …); `referralDetail` is free text for the
    // "friend's username" / "other" follow-up. `signupGoal` and
    // `experienceLevel` segment users for future personalization + analytics.
    // Nullable with no default so the additive migration is safe for the live
    // table and existing rows read null.
    referralSource: varchar("referral_source", { length: 40 }),
    referralDetail: varchar("referral_detail", { length: 120 }),
    signupGoal: varchar("signup_goal", { length: 40 }),
    experienceLevel: varchar("experience_level", { length: 40 }),
    // Stamped the first time the user submits (or skips) the personalization
    // step, so we never re-show it and can measure onboarding completion.
    onboardingCompletedAt: timestamp("onboarding_completed_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Signup time. Backfilled for existing users from their earliest workout's
    // upload timestamp (MIN(workouts.created_at)) — see migration 0013. New
    // rows default to now() on insert.
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
    // The grandfather line for cross-app duplicate exclusion: a workout is only
    // ever auto-excluded as a duplicate when its `created_at >= dedupe_since`.
    //
    // DEFAULT now() IS DELIBERATE HERE, and it is the one case where the
    // "ADD COLUMN ts DEFAULT now() stamps every existing row with one DDL-time
    // value" gotcha is the FEATURE, not the bug: that single deploy-instant
    // value is exactly the grandfather line we want. Every workout a user had
    // already uploaded pre-dates it, so nobody's mile totals or streaks move
    // when dedup turns on — only newly-synced workouts are deduped. New users
    // get their real insert time, which is also correct (they have no history).
    // Costs no table rewrite. Do NOT "fix" this to a backfill.
    //
    // Moved backwards (to the user's earliest workout) only by an explicit
    // opt-in through POST /workouts/:userId/duplicates/resolve.
    dedupeSince: timestamp("dedupe_since", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    // Streak-features enrollment stamp (Double Down / Streak Save / Streak
    // Assist). Only the new app build calls the enable endpoint, so null =
    // legacy build → every streak feature is invisible AND inert for this user
    // (their streak math runs the exact legacy path). Mirrors terms_accepted_at.
    streakFeaturesAt: timestamp("streak_features_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Token meters are DERIVED (counted from workouts since the matching
    // last-used date), never stored — these anchors are the only state.
    // Null = never used → the meter window opens at enrollment (with a
    // bounded retroactive lookback).
    doubleDownLastUsed: date("double_down_last_used"),
    streakSaveLastUsed: date("streak_save_last_used"),
    streakAssistLastUsed: date("streak_assist_last_used"),
    // Buddy-sessions enrollment stamp. Only the app build that ships the Buddy
    // Walks UI calls POST /buddy/enroll, so null = legacy build → this user is
    // never offered as an invite candidate and never receives a buddy push.
    // Without this gate you can invite someone whose installed app has no buddy
    // UI at all: the server deploys weeks ahead of the App Store release.
    // Mirrors streak_features_at / terms_accepted_at.
    buddyEnrolledAt: timestamp("buddy_enrolled_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Which dashboard the app is drawing: 'fun' (Flamey, the mascot) or
    // 'modern'. Written by `PATCH /users/:id` (validated in usersController);
    // NULL = unknown, i.e. a build that predates the field — treated exactly
    // like 'modern' by every Flamey gate (the friend's-Flamey block, the
    // Flamey poke). Nullable, no default: additive, no table rewrite.
    dashboardStyle: text("dashboard_style"),
    // Flamey's Closet: the look the user dressed Flamey in, `{ <slot>: <itemId>
    // | null }` (see services/flameyCatalog.ts). NULL = "auto" (the app picks
    // the best owned item per slot); a slot absent from the object is auto for
    // that slot, an explicit null is bare. Validated for ownership at write AND
    // re-validated at read (a medal can be revoked). Nullable, no default.
    flameyLook: jsonb("flamey_look"),
    // Flamey's NAME, shown to friends beside the mascot. NULL = "Flamey" (the
    // default is the client's to print, never stored). User-generated and
    // served to friends, so written only through PUT /users/:id/flamey-name,
    // which validates + moderates it. Nullable, no default.
    flameyName: text("flamey_name"),
    // Lifetime nudges sent (friend + competition), for the nudge medals. The
    // logs they used to be counted from are pruned after 7 days, so a recount
    // could never see past the week. Bumped in the same statement as each log
    // row (logNudge / logFriendNudge); seeded from the surviving logs by its
    // migration. Constant default: metadata-only ADD COLUMN.
    nudgesSentTotal: integer("nudges_sent_total").default(0).notNull(),
  },
  (table) => [
    index("idx_users_current_streak_desc").using(
      "btree",
      table.currentStreak.desc().nullsFirst(),
    ),
    // Built CONCURRENTLY by backfillLongestStreaks as its completion marker —
    // stripped from the generated migration (0035), 0029 precedent.
    index("idx_users_longest_streak_desc").using(
      "btree",
      table.longestStreak.desc().nullsFirst(),
    ),
    index("idx_users_email_trgm").using(
      "gin",
      table.email.asc().nullsLast().op("gin_trgm_ops"),
    ),
    index("idx_users_username").using(
      "btree",
      table.username.asc().nullsLast(),
    ),
    index("idx_users_username_trgm").using(
      "gin",
      table.username.asc().nullsLast().op("gin_trgm_ops"),
    ),
    unique("users_apple_id_key").on(table.email),
    unique("users_apple_sub_key").on(table.appleSub),
  ],
);

export const workouts = pgTable(
  "workouts",
  {
    workoutId: varchar("workout_id", { length: 255 }).primaryKey().notNull(),
    userId: varchar("user_id", { length: 255 }).notNull(),
    distance: doublePrecision().notNull(),
    localDate: date("local_date").notNull(),
    date: date().notNull(),
    timezoneOffset: integer("timezone_offset").notNull(),
    workoutType: varchar("workout_type", { length: 50 }).notNull(),
    deviceEndDate: timestamp("device_end_date", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
    calories: doublePrecision().notNull(),
    totalDuration: doublePrecision("total_duration").notNull(),
    // Seconds the tracker saw actual movement (in-app workouts only; null for
    // Watch/third-party syncs). DISPLAY pace divides by this so stop-heavy
    // walks don't read 82:47/mi — while total_duration stays the elapsed
    // truth for PRs, races, and recaps (a race clock doesn't pause).
    movingSeconds: doublePrecision("moving_seconds"),
    // Additive (nullable, no default — no table rewrite): HealthKit's
    // HKMetadataKeyIndoorWorkout, sent by newer clients at sync. NULL =
    // unknown (older rows/clients) — consumers must make NO claim then;
    // routeless alone is never "indoor" (privacy also blanks routes).
    isIndoor: boolean("is_indoor"),
    // Additive (nullable, no default — no table rewrite): recorded while the
    // user's Stealth Mode was on (see stealth_windows). NULL = false. STICKY:
    // only ever set true — a walk recorded in stealth stays location-hidden
    // forever, even after the mode is turned off. INVARIANT: a stealth workout
    // has NO workout_routes row; enforced at write (workoutService's
    // conditional route insert + stealthService), never re-checked at read.
    stealth: boolean("stealth"),
    // Ghost race, written ONLY when the ghost was beaten (in-app tracker
    // stamps it as HKWorkout metadata at finish, the sync carries it here).
    // Presence therefore means "won" — which is exactly what the ghost medal
    // family counts. Null on every other workout, including raced-and-lost.
    ghostMarginSeconds: doublePrecision("ghost_margin_seconds"),
    ghostTargetSeconds: doublePrecision("ghost_target_seconds"),
    // Whose ghost it was, when the target was a FRIEND's mile rather than the
    // user's own best/PR/typed time. Null for a solo ghost — the margin and
    // target columns above stay set either way, so this only ever answers
    // "is there someone to tell about this?".
    ghostFriendUserId: varchar("ghost_friend_user_id", { length: 255 }),
    // Claim stamp for the "your ghost was beaten" push. Nullable with NO
    // default on purpose: `ADD COLUMN ts timestamptz DEFAULT now()` stores one
    // DDL-time missing-value for every pre-existing row, so a cron gating on
    // it fires on the whole backlog at once. Claim-then-send (h2h_matchups
    // pattern) is what stops the constant re-uploads of a workout — fullSync,
    // recalibrate — from re-pushing.
    ghostNotifiedAt: timestamp("ghost_notified_at", {
      withTimezone: true,
      mode: "string",
    }),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    source: varchar({ length: 20 }).default("healthkit").notNull(),
    originalDistance: doublePrecision("original_distance"),
    originalDuration: doublePrecision("original_duration"),
    steps: integer(),
    // User soft-delete: a deleted workout stops counting toward streaks/miles/
    // badges/competitions but is kept (and kept tombstoned) so a HealthKit
    // re-sync can't resurrect it.
    deletedAt: timestamp("deleted_at", { withTimezone: true, mode: "string" }),
    // Auto-exclusion: set to a reason (e.g. 'vehicle_speed') when a workout's
    // average speed is physically impossible on foot. Excluded workouts don't
    // count but stay visible so the user can see why.
    exclusionReason: text("exclusion_reason"),
    // Soft flag for the suspicious-but-possible speed band — still counts, just
    // surfaced in the UI for the user to review.
    speedFlagged: boolean("speed_flagged").default(false).notNull(),
    // How this workout shows up in the FEED — never whether it counts. A tiny
    // accidental walk still adds to today's miles and can still complete a
    // streak day (that's what `exclusion_reason` is for, and why this is a
    // separate column); it just doesn't get to spam a card.
    //   'hidden'     — under the feed floor, or its day never reached the mile
    //   'rolled_up'  — a pre-mile segment, folded into the anchor's card
    //   'daily_mile' — the workout that crossed the mile; the ANCHOR whose card
    //                  represents the whole day's rollup
    //   'extra'      — logged after the mile was done; gets its own card
    // Recomputed for the whole (user, local_date) on every workout mutation by
    // recomputeFeedRolesForDay (workoutService). Defaults to 'extra' so an
    // unclassified row stays VISIBLE — failing open beats silently swallowing
    // someone's run.
    feedRole: text("feed_role").default("extra").notNull(),
    // Bundle id of the app that WROTE this workout into HealthKit
    // (com.strava.stravaride, com.garmin.connect.mobile, …). Distinct from
    // `source`, which is varchar(20) and answers healthkit/manual/edited — a
    // bundle id doesn't fit there and means something different. Null on every
    // pre-existing row and on any client too old to send it; the dedup pass
    // treats null as "unknown app", never as a match.
    sourceBundleId: varchar("source_bundle_id", { length: 255 }),
    // The workout this one duplicates — set when two apps (say Garmin Connect
    // and Strava) both wrote the same real-world run, which HealthKit hands us
    // as two different UUIDs. ALWAYS populated by detection, independent of
    // whether the row is actually excluded: the exclusion is gated separately
    // on the user's `dedupe_since` grandfather line, so this column stays a
    // pure observation that the review endpoints can report on.
    duplicateOf: varchar("duplicate_of", { length: 255 }),
    /// The USER's explicit answer to "is this a duplicate?", which outranks
    /// detection.
    ///
    /// 'count'   — count it, whatever detection thinks.
    /// 'exclude' — don't count it, whatever detection thinks.
    /// NULL      — no opinion; detection decides.
    ///
    /// This exists because the exclusion pass re-runs on EVERY sync of the day.
    /// Without somewhere durable to record intent, a user who said "no, that
    /// really was a second walk" would have their choice silently reversed by
    /// the next heartbeat, which is exactly the surprise the feature is meant
    /// to prevent.
    duplicateDecision: text("duplicate_decision"),
  },
  (table) => [
    index("idx_workouts_local_date_user_id").using(
      "btree",
      table.localDate.asc().nullsLast(),
      table.userId.asc().nullsLast(),
    ),
    index("idx_workouts_user_device_end").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.deviceEndDate.desc().nullsFirst(),
    ),
    index("idx_workouts_user_local_date").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.localDate.desc().nullsFirst(),
    ),
    // The unified feed's workout candidates, in the order it reads them. The
    // predicate mirrors that query's WHERE exactly so the planner can prove the
    // partial index applies; keep the two in sync if either changes.
    index("idx_workouts_feed_candidates")
      .on(
        table.userId.asc().nullsLast(),
        table.deviceEndDate.desc().nullsFirst(),
      )
      .where(
        sql`(deleted_at IS NULL AND exclusion_reason IS NULL AND feed_role IN ('daily_mile', 'extra'))`,
      ),
    unique("workouts_user_workout_unique").on(table.workoutId, table.userId),
    // A typo in any writer would silently hide someone's whole feed, and the
    // column is only ever written by one function — cheap insurance.
    check(
      "workouts_feed_role_check",
      sql`${table.feedRole} IN ('hidden', 'rolled_up', 'daily_mile', 'extra')`,
    ),
  ],
);

// Simplified GPS trace for a workout, synced from HealthKit when available
// (outdoor walks/runs). One row per workout; re-syncs replace the trace in
// place. Points are client-downsampled ([[lat, lng], ...], ~5 decimal places).
export const workoutRoutes = pgTable(
  "workout_routes",
  {
    workoutId: varchar("workout_id", { length: 255 }).primaryKey().notNull(),
    route: jsonb().notNull(),
    pointCount: integer("point_count").notNull(),
    // Seconds since the route's first fix, ONE per point of `route` (same
    // downsample), so a replay can put each walker where they actually were
    // at a given moment. NULL on routes uploaded before clients sent it and
    // on any upload whose times didn't line up with its points — consumers
    // must treat a length mismatch as "no times".
    times: jsonb(),
    // Absolute time of the route's first fix. Lines up crews: two people's
    // `times` are each relative to their OWN start, and this is what puts
    // them on one clock.
    startedAt: timestamp("started_at", { withTimezone: true, mode: "string" }),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    // Route privacy (hide start & end), PRECOMPUTED: for each offered setting
    // in metres ("201","402","805","1609") the 1-based [first, last] point a
    // non-owner may see, or null when what's left would be a sliver. Written
    // with the route by the sync upsert (mad_route_privacy_bounds) and filled
    // for older rows by db/backfillRoutePrivacyBounds.ts. A cache, never the
    // truth: NULL (or a setting not listed) is computed at read instead, so
    // every route is trimmed whether or not this has reached it.
    privacyBounds: jsonb("privacy_bounds"),
  },
  (table) => [
    foreignKey({
      columns: [table.workoutId],
      foreignColumns: [workouts.workoutId],
      name: "workout_routes_workout_id_fkey",
    }).onDelete("cascade"),
  ],
);

// Stealth Mode windows: the intervals during which a user asked for their
// routes to be withheld. A workout that OVERLAPS any window is stamped
// `workouts.stealth` at sync and never gets a route row. Windows are kept
// forever (toggle-off CLOSES one, never deletes it) so a Watch/third-party walk
// that syncs days later is still classified; `ended_at` NULL = open, a FUTURE
// ended_at is "stealth until <date>", a backdated started_at is "also hide
// routes since…". See services/stealthService.ts.
export const stealthWindows = pgTable(
  "stealth_windows",
  {
    id: bigserial({ mode: "number" }).primaryKey().notNull(),
    userId: text("user_id").notNull(),
    startedAt: timestamp("started_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
    endedAt: timestamp("ended_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_stealth_windows_user_started").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.startedAt.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "stealth_windows_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

export const notificationSettings = pgTable(
  "notification_settings",
  {
    userId: text("user_id").primaryKey().notNull(),
    nudgesEnabled: boolean("nudges_enabled").default(true),
    flexesEnabled: boolean("flexes_enabled").default(true),
    friendActivityEnabled: boolean("friend_activity_enabled").default(true),
    competitionInvitesEnabled: boolean("competition_invites_enabled").default(
      true,
    ),
    competitionUpdatesEnabled: boolean("competition_updates_enabled").default(
      true,
    ),
    competitionMilestonesEnabled: boolean(
      "competition_milestones_enabled",
    ).default(true),
    quietHoursStart: integer("quiet_hours_start"),
    quietHoursEnd: integer("quiet_hours_end"),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    updatedAt: timestamp("updated_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    hypesEnabled: boolean("hypes_enabled").default(true).notNull(),
    stepGoalEnabled: boolean("step_goal_enabled").default(true).notNull(),
    friendPersonalBestEnabled: boolean("friend_personal_best_enabled").default(
      true,
    ),
    dailyReminderEnabled: boolean("daily_reminder_enabled").default(true),
    dailyReminderHour: integer("daily_reminder_hour").default(18),
    // Head-to-Head rivals drawn only from the user's close-friends list.
    // Not a notification pref, but this table is the de-facto per-user
    // preferences row (see share_workouts_to_feed / share_route_maps).
    h2hCloseFriendsOnly: boolean("h2h_close_friends_only")
      .default(false)
      .notNull(),
    timezoneOffsetMinutes: integer("timezone_offset_minutes"),
    // Social feed settings (added v2). share_workouts_to_feed: include my raw
    // walks/runs as activity cards in friends' unified feed. friend_posts_enabled:
    // notify me when a friend shares a new photo post.
    shareWorkoutsToFeed: boolean("share_workouts_to_feed").default(true),
    friendPostsEnabled: boolean("friend_posts_enabled").default(true),
    // share_route_maps: expose my GPS route maps (workout_routes traces) on my
    // feed entries/posts. Explicit consent surface — when off, friends see the
    // cards without the route slide/map.
    shareRouteMaps: boolean("share_route_maps").default(true),
    // Live presence: friends may see "out on a walk right now" while this
    // user tracks in-app (never location — just the fact). Gates being SEEN,
    // not seeing others. Default true; the app asks explicitly on the first
    // tracked workout of the supporting build.
    shareLivePresence: boolean("share_live_presence").default(true),
    // weekly_recap_enabled: Sunday-evening "Your week" recap push + story card.
    weeklyRecapEnabled: boolean("weekly_recap_enabled").default(true),
    // weekly_challenge_enabled: the Monday "new challenge" push, the mid-week
    // nudge, and the completion celebration. Its OWN category rather than
    // folded into competition_updates — otherwise muting competitions mutes
    // this too, which isn't a real toggle (Guideline 4.5.4).
    weeklyChallengeEnabled: boolean("weekly_challenge_enabled").default(true),
    // workout_visibility: who may see my workout CONTENT — routes and photos.
    // 'friends' (the default, and what every user effectively has today) =
    // accepted friends only, the same circle the feed uses. 'public' = any
    // signed-in user. 'private' = nobody but me.
    //
    // This is a coarser, content-level gate that sits ABOVE share_route_maps:
    // visibility decides WHO, share_route_maps decides WHETHER routes are part
    // of what they get. Both must pass.
    workoutVisibility: text("workout_visibility").default("friends").notNull(),
    // friend_request_reminder_enabled: the once-per-week "N people are waiting
    // to be your friend" nudge for requests left unanswered >24h. Separate from
    // the friend_request push itself so muting the reminder never mutes the
    // original request.
    friendRequestReminderEnabled: boolean(
      "friend_request_reminder_enabled",
    ).default(true),
    // buddy_invites_enabled: the "X invited you to a Buddy Walk" push.
    // buddy_invite is in HIGH_PRIORITY_TYPES (it is time-sensitive — the walk is
    // starting now), which bypasses quiet hours and the daily cap, so this
    // toggle is the ONLY thing standing between a user and an unmutable push.
    // Guideline 4.5.4 requires it, and it must ship WITH the feature, not after.
    buddyInvitesEnabled: boolean("buddy_invites_enabled").default(true),
    // club_notifications_enabled: every Run Clubs push (invites, join
    // requests, approvals, and the opt-in "someone posted" alert).
    clubNotificationsEnabled: boolean("club_notifications_enabled").default(true),
    // tagged_posts_on_profile: do collabs I'm tagged in land on my profile's
    // Posts grid? Off = they live in the Tagged tab only (Instagram's model).
    // The default stays ON so nothing moves for existing users. Read through
    // posts.coauthor_on_profile, which overrides it per post.
    taggedPostsOnProfile: boolean("tagged_posts_on_profile").default(true),
    // auto_post_without_photo: when I skip the post-run photo prompt, still put
    // the rendered route/stats card on the feed. Off = a walk only reaches the
    // feed if I actually attached a photo to it.
    //
    // Enforced CLIENT-side (RunPostService.autoPostMile is what builds that
    // card), so this column is storage and cross-device carry, not a gate — the
    // server must keep accepting `is_auto` posts from builds that don't read it.
    // Default TRUE: every installed build posts the card today, and a preference
    // that changed shipped behaviour on deploy would look like a bug.
    autoPostWithoutPhoto: boolean("auto_post_without_photo").default(true),
    // auto_posts_on_profile: show photo-less auto route/stat cards on the
    // owner's profile grid. Off keeps the card in friends' feeds but leaves the
    // grid photo-first unless that workout also has a story/photo attached.
    autoPostsOnProfile: boolean("auto_posts_on_profile").default(true),
    // Who may LAUNCH the cinematic flyover of my routes: 'friends' | 'self'.
    // Finer than share_route_maps (whose consent still gates the coords
    // themselves — no coords, no flyover for anyone): a user can be fine with
    // the static map but not the guided tour of their street. Default
    // 'friends' — and the privacy onboarding sheet asks explicitly.
    flyoverVisibility: text("flyover_visibility").default("friends").notNull(),
    // Hide where my walks START and END from everyone but me (Strava's "hide
    // start/end"), in metres of path trimmed off each end of every route a
    // non-owner is served. NULL = the default (1/8 mile, 201 m) — deliberately
    // no column default, so every existing user is covered from the deploy
    // with no backfill; 0 = off. Applied at READ by `mad_route_view_bounds`
    // (migration 0085), so a change reaches everything already posted.
    routePrivacyMeters: integer("route_privacy_meters"),
  },
  (table) => [
    check(
      "notification_settings_route_privacy_meters_check",
      sql`route_privacy_meters IS NULL OR (route_privacy_meters >= 0 AND route_privacy_meters <= 1609)`,
    ),
    check(
      "notification_settings_workout_visibility_check",
      sql`workout_visibility = ANY (ARRAY['public'::text, 'friends'::text, 'private'::text])`,
    ),
    check(
      "notification_settings_flyover_visibility_check",
      sql`flyover_visibility = ANY (ARRAY['friends'::text, 'self'::text])`,
    ),
  ],
);

// One row per (user, week) the recap push was sent for — the cron runs hourly
// to catch every timezone's Sunday evening, so this is what makes it fire
// exactly once per user per week. week_start = the Monday of the recapped week.
export const weeklyRecapLog = pgTable(
  "weekly_recap_log",
  {
    userId: text("user_id").notNull(),
    weekStart: date("week_start", { mode: "string" }).notNull(),
    sentAt: timestamp("sent_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.weekStart],
      name: "weekly_recap_log_pkey",
    }),
  ],
);

export const competitions = pgTable(
  "competitions",
  {
    id: varchar({ length: 32 })
      .default(sql`replace((gen_random_uuid())::text, '-'::text, ''::text)`)
      .primaryKey()
      .notNull(),
    competitionName: varchar("competition_name", { length: 100 }),
    startDate: date("start_date"),
    endDate: date("end_date"),
    workouts: jsonb().notNull(),
    type: varchar({ length: 20 }).notNull(),
    options: jsonb().notNull(),
    // Optional team play: { member_pick: boolean, teams: [{ id, name }] }.
    // Deliberately NOT inside options — clients PATCH options wholesale and
    // would silently erase teams. NULL = no teams for this competition.
    teams: jsonb(),
    ended: boolean().default(false),
    // Which rule scores this competition's TEAMS. False (the default, and what
    // every new competition gets) means the team is the competitor: it is
    // scored over its members' COMBINED per-interval quantity. True means the
    // superseded rule, where a team's score was the sum of its members' own
    // scores — kept only for competitions that had already been DECIDED under
    // it, because standings are recomputed live on every read while `winner`
    // and `competition_users.placement` were stamped once.
    //
    // A stamp rather than a date comparison: a competition resolving just
    // after the new rule shipped records an `end_date` of the last COMPLETED
    // interval, which is before the deploy — so any `end_date < cutoff` test
    // decides it under the new rule and then redraws it under the old one.
    legacyTeamScoring: boolean("legacy_team_scoring").default(false).notNull(),
    winner: text(),
    owner: text(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    updatedAt: timestamp("updated_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_competitions_winner")
      .using("btree", table.winner.asc().nullsLast())
      .where(sql`(winner IS NOT NULL)`),
    foreignKey({
      columns: [table.winner],
      foreignColumns: [users.userId],
      name: "competitions_winner_fkey",
    }).onDelete("set null"),
    foreignKey({
      columns: [table.owner],
      foreignColumns: [users.userId],
      name: "competitions_owner_fkey",
    }).onDelete("set null"),
    check(
      "competitions_type_check",
      sql`(type)::text = ANY ((ARRAY['streaks'::character varying, 'apex'::character varying, 'clash'::character varying, 'targets'::character varying, 'race'::character varying])::text[])`,
    ),
  ],
);

export const refreshTokens = pgTable(
  "refresh_tokens",
  {
    tokenId: uuid("token_id").defaultRandom().primaryKey().notNull(),
    userId: varchar("user_id", { length: 32 }).notNull(),
    tokenHash: varchar("token_hash", { length: 64 }).notNull(),
    tokenFamilyId: uuid("token_family_id").notNull(),
    createdAt: timestamp("created_at", { mode: "string" })
      .defaultNow()
      .notNull(),
    lastUsedAt: timestamp("last_used_at", { mode: "string" })
      .defaultNow()
      .notNull(),
    expiresAt: timestamp("expires_at", { mode: "string" }),
    revokedAt: timestamp("revoked_at", { mode: "string" }),
    revokedReason: varchar("revoked_reason", { length: 50 }),
    replacedByHash: varchar("replaced_by_hash", { length: 64 }),
    userAgent: text("user_agent"),
    ipAddress: inet("ip_address"),
    deviceInfo: jsonb("device_info"),
  },
  (table) => [
    index("idx_refresh_tokens_family_id").using(
      "btree",
      table.tokenFamilyId.asc().nullsLast(),
    ),
    index("idx_refresh_tokens_revoked_at")
      .using("btree", table.revokedAt.asc().nullsLast())
      .where(sql`(revoked_at IS NULL)`),
    index("idx_refresh_tokens_token_hash").using(
      "btree",
      table.tokenHash.asc().nullsLast(),
    ),
    index("idx_refresh_tokens_user_id").using(
      "btree",
      table.userId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "refresh_tokens_user_id_fkey",
    }).onDelete("cascade"),
    unique("refresh_tokens_token_hash_key").on(table.tokenHash),
  ],
);

export const deviceTokens = pgTable(
  "device_tokens",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    deviceToken: text("device_token").notNull(),
    environment: text().default("production").notNull(),
    // What the app build behind this token can handle, self-declared at
    // registration (see clientFeatures.ts). Empty for every client that
    // predates the field, which is the whole point: a server deploy lands
    // weeks before an App Store release, so "is this feature safe to send
    // to this device" is a per-device question, not an env var.
    clientFeatures: text("client_features")
      .array()
      .notNull()
      .default(sql`'{}'::text[]`),
    // Which home-screen widget kinds this install has placed, self-reported at
    // registration (WidgetCenter.getCurrentConfigurations). NULL = the build
    // predates the field or couldn't say — never pushed a widget refresh,
    // which is the safe direction. No default on purpose: a DEFAULT would
    // read back on every existing row as "has these widgets".
    widgetKinds: text("widget_kinds").array(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    updatedAt: timestamp("updated_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_device_tokens_user_id").using(
      "btree",
      table.userId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "device_tokens_user_id_fkey",
    }).onDelete("cascade"),
    unique("device_tokens_user_id_device_token_key").on(
      table.userId,
      table.deviceToken,
    ),
  ],
);

export const pendingNotifications = pgTable(
  "pending_notifications",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    type: text().notNull(),
    competitionId: text("competition_id"),
    competitionName: text("competition_name"),
    // The WHOLE push, so the morning briefing can deliver it as itself
    // instead of "You have a notification you missed" with nowhere to tap.
    // NULL on rows queued before these existed (they flush the old way).
    body: text(),
    data: jsonb(),
    category: text(),
    // Why it was held: 'quiet' (the user's quiet hours) or 'cap' (the daily
    // cap). NULL = legacy row / the global competition queue.
    reason: text(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    sentAt: timestamp("sent_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    index("idx_pending_notifications_unsent")
      .using("btree", table.userId.asc().nullsLast())
      .where(sql`(sent_at IS NULL)`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "pending_notifications_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

export const nudgeLog = pgTable(
  "nudge_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    competitionId: text("competition_id").notNull(),
    senderId: text("sender_id").notNull(),
    targetId: text("target_id").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_nudge_log_lookup").using(
      "btree",
      table.competitionId.asc().nullsLast(),
      table.senderId.asc().nullsLast(),
      table.targetId.asc().nullsLast(),
      table.createdAt.asc().nullsLast(),
    ),
    index("idx_nudge_log_rate_limit").using(
      "btree",
      table.competitionId.asc().nullsLast(),
      table.senderId.asc().nullsLast(),
      table.targetId.asc().nullsLast(),
      table.createdAt.asc().nullsLast(),
    ),
  ],
);

export const workoutCompletionNotifications = pgTable(
  "workout_completion_notifications",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    notifiedDate: date("notified_date").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    unique("workout_completion_notifications_user_id_notified_date_key").on(
      table.userId,
      table.notifiedDate,
    ),
  ],
);

export const milestoneNotifications = pgTable(
  "milestone_notifications",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    milestoneKey: text("milestone_key").notNull(),
    competitionId: text("competition_id"),
    userId: text("user_id"),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    unique("milestone_notifications_milestone_key_key").on(table.milestoneKey),
  ],
);

export const badges = pgTable(
  "badges",
  {
    badgeId: text("badge_id").primaryKey().notNull(),
    category: text().notNull(),
    name: text().notNull(),
    description: text().notNull(),
    icon: text().notNull(),
    rarity: text().notNull(),
    requirement: numeric(),
    isHidden: boolean("is_hidden").default(false).notNull(),
    sortOrder: integer("sort_order").default(0).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_badges_category").using(
      "btree",
      table.category.asc().nullsLast(),
    ),
    check(
      "badges_rarity_check",
      sql`rarity = ANY (ARRAY['common'::text, 'rare'::text, 'legendary'::text])`,
    ),
  ],
);

export const userBadges = pgTable(
  "user_badges",
  {
    id: bigserial({ mode: "bigint" }).primaryKey().notNull(),
    userId: text("user_id").notNull(),
    badgeId: text("badge_id").notNull(),
    earnedAt: timestamp("earned_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    isNew: boolean("is_new").default(true).notNull(),
    triggeringWorkoutId: varchar("triggering_workout_id", { length: 255 }),
    progressSnapshot: jsonb("progress_snapshot"),
    pinSlot: integer("pin_slot"),
  },
  (table) => [
    index("idx_user_badges_user").using(
      "btree",
      table.userId.asc().nullsLast(),
    ),
    index("idx_user_badges_user_new")
      .using("btree", table.userId.asc().nullsLast())
      .where(sql`(is_new = true)`),
    uniqueIndex("idx_user_badges_user_pin_slot")
      .using(
        "btree",
        table.userId.asc().nullsLast(),
        table.pinSlot.asc().nullsLast(),
      )
      .where(sql`(pin_slot IS NOT NULL)`),
    index("idx_user_badges_workout").using(
      "btree",
      table.triggeringWorkoutId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "user_badges_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.badgeId],
      foreignColumns: [badges.badgeId],
      name: "user_badges_badge_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.triggeringWorkoutId],
      foreignColumns: [workouts.workoutId],
      name: "user_badges_triggering_workout_id_fkey",
    }).onDelete("set null"),
    unique("user_badges_user_id_badge_id_key").on(table.userId, table.badgeId),
    check(
      "user_badges_pin_slot_range",
      sql`(pin_slot IS NULL) OR ((pin_slot >= 0) AND (pin_slot <= 2))`,
    ),
  ],
);

export const inAppNotifications = pgTable(
  "in_app_notifications",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    title: text().notNull(),
    body: text().notNull(),
    type: text().notNull(),
    data: jsonb().default({}),
    isRead: boolean("is_read").default(false),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_in_app_notifications_unread")
      .using(
        "btree",
        table.userId.asc().nullsLast(),
        table.isRead.asc().nullsLast(),
      )
      .where(sql`(is_read = false)`),
    index("idx_in_app_notifications_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    // Year in Miles counts the nudges a user SENT from these rows (the sender
    // is only in `data`); partial, so it holds nudge rows alone.
    index("idx_in_app_notifications_nudge_sender")
      .using("btree", sql`(data ->> 'user_id')`, table.createdAt.asc().nullsLast())
      .where(sql`(type = ANY (ARRAY['friend_nudge'::text, 'competition_nudge'::text]))`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "in_app_notifications_user_id_fkey",
    }),
  ],
);

export const notificationLog = pgTable(
  "notification_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    type: text().notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_notification_log_user_date").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.createdAt.asc().nullsLast(),
    ),
  ],
);

export const userChallengeCompletions = pgTable(
  "user_challenge_completions",
  {
    id: bigserial({ mode: "bigint" }).primaryKey().notNull(),
    userId: text("user_id").notNull(),
    localDate: date("local_date").notNull(),
    challengeKey: text("challenge_key").notNull(),
    completedAt: timestamp("completed_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
    completingWorkoutId: varchar("completing_workout_id", { length: 255 }),
  },
  (table) => [
    index("idx_ucc_user").using("btree", table.userId.asc().nullsLast()),
    index("idx_ucc_user_date").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.localDate.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "user_challenge_completions_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.challengeKey],
      foreignColumns: [dailyChallenges.challengeKey],
      name: "user_challenge_completions_challenge_key_fkey",
    }),
    foreignKey({
      columns: [table.completingWorkoutId],
      foreignColumns: [workouts.workoutId],
      name: "user_challenge_completions_completing_workout_id_fkey",
    }).onDelete("set null"),
    unique("user_challenge_completions_user_id_local_date_key").on(
      table.userId,
      table.localDate,
    ),
  ],
);

/**
 * Which daily challenge a user was actually SERVED on a date.
 *
 * Selection is otherwise a pure function of the date and the user's
 * eligibility, re-derived on every read — which means history stops being
 * reproducible the moment the rotation changes (head_to_head moving to twice
 * per cycle already did). Stamped on the user's own first read of a day, so a
 * missed day can name what they saw rather than what the rotation would pick
 * for that date today. Absent for days they never opened the app: they saw no
 * challenge then, so there is nothing to contradict and the reader falls back
 * to re-derivation.
 */
export const userDailyChallenges = pgTable(
  "user_daily_challenges",
  {
    userId: text("user_id").notNull(),
    localDate: date("local_date").notNull(),
    challengeKey: text("challenge_key").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "user_daily_challenges_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.challengeKey],
      foreignColumns: [dailyChallenges.challengeKey],
      name: "user_daily_challenges_challenge_key_fkey",
    }),
    primaryKey({
      columns: [table.userId, table.localDate],
      name: "user_daily_challenges_pkey",
    }),
  ],
);

export const h2hMatchups = pgTable(
  "h2h_matchups",
  {
    localDate: date("local_date").notNull(),
    userId: text("user_id").notNull(),
    rivalId: text("rival_id").notNull(),
    // TRUE only when this row is half of a reciprocal pair (both users see
    // each other). Fallback assignments (odd-one-out, mid-day joiners) are FALSE.
    mutual: boolean().default(false).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    // Stamped by the end-of-day cron once the duel outcome is final.
    // `won` is TRUE only when the user won AND the completion row was inserted.
    resolvedAt: timestamp("resolved_at", {
      withTimezone: true,
      mode: "string",
    }),
    won: boolean(),
    // Stamped when the winner push was sent (deferred to the winner's local morning).
    notifiedAt: timestamp("notified_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Live lead-change pushes: the standing THIS ROW'S USER was last told
    // about ('ahead' | 'behind'). The duel is scored end-of-day, so without a
    // record of what was already announced every sync by either side would
    // re-push the same "you're behind". A flip only notifies when the new
    // standing differs from what's stored here.
    leadNotifiedState: text("lead_notified_state"),
    leadNotifiedAt: timestamp("lead_notified_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    // Matchup-history reads walk one user's duels newest-first; the PK leads
    // with local_date so it can't serve a user-only filter.
    index("idx_h2h_matchups_user_date").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.localDate.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "h2h_matchups_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.rivalId],
      foreignColumns: [users.userId],
      name: "h2h_matchups_rival_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.localDate, table.userId],
      name: "h2h_matchups_pkey",
    }),
  ],
);

export const dailyChallenges = pgTable(
  "daily_challenges",
  {
    challengeKey: text("challenge_key").primaryKey().notNull(),
    title: text().notNull(),
    descriptionTemplate: text("description_template").notNull(),
    icon: text().notNull(),
    gradientStart: text("gradient_start").notNull(),
    gradientEnd: text("gradient_end").notNull(),
    type: text().notNull(),
    active: boolean().default(true).notNull(),
    rotationIndex: integer("rotation_index").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    unique("daily_challenges_rotation_index_key").on(table.rotationIndex),
    check(
      "daily_challenges_type_check",
      sql`type = ANY (ARRAY['pace'::text, 'distance'::text, 'time'::text, 'activity'::text, 'steps'::text, 'social'::text])`,
    ),
  ],
);

/**
 * "We have already told this person that this sender hyped this thing."
 *
 * Separate from `hype_log` on purpose. Un-hyping DELETES the hype_log row, so
 * that table cannot answer "have we notified about this before?" — a
 * hype → un-hype → re-hype produced a second push, and a few rounds of it
 * produced a few. Instagram treats a like notification as a fact about a
 * PAIR (this person liked this post), not about the event, so re-liking is
 * never news; this table is that fact, and only account deletion removes rows.
 *
 * Rows are cheap and append-only. `context_id` is never null here: a
 * context-less hype has nothing to be idempotent about and keeps its old
 * behaviour (the daily abuse ceiling is its backstop).
 */
export const hypeNotifyLog = pgTable(
  "hype_notify_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    senderId: text("sender_id").notNull(),
    recipientId: text("recipient_id").notNull(),
    contextType: text("context_type").notNull(),
    contextId: text("context_id").notNull(),
    notifiedAt: timestamp("notified_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("hype_notify_log_once_idx").using(
      "btree",
      table.senderId.asc().nullsLast(),
      table.recipientId.asc().nullsLast(),
      table.contextType.asc().nullsLast(),
      table.contextId.asc().nullsLast(),
    ),
  ],
);

export const hypeLog = pgTable(
  "hype_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    senderId: text("sender_id").notNull(),
    targetId: text("target_id").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    contextType: text("context_type"),
    contextId: text("context_id"),
    contextLabel: text("context_label"),
  },
  (table) => [
    uniqueIndex("hype_log_context_dedupe_idx")
      .using(
        "btree",
        table.senderId.asc().nullsLast(),
        table.targetId.asc().nullsLast(),
        table.contextType.asc().nullsLast(),
        table.contextId.asc().nullsLast(),
      )
      .where(sql`(context_id IS NOT NULL)`),
    index("idx_hype_log_lookup").using(
      "btree",
      table.senderId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    // Feed hype tallies count a target's hypes with NO sender filter
    // (COUNT(DISTINCT sender_id) per post/workout), so the sender-leading
    // indexes above can't serve them and every feed row fell back to a
    // hype_log scan. Lead with target_id + context, and carry sender_id as a
    // trailing covering column so the DISTINCT count stays index-only.
    index("idx_hype_log_target_context")
      .using(
        "btree",
        table.targetId.asc().nullsLast(),
        table.contextType.asc().nullsLast(),
        table.contextId.asc().nullsLast(),
        table.senderId.asc().nullsLast(),
      )
      .where(sql`(context_id IS NOT NULL)`),
  ],
);

export const pendingFriendNotifications = pgTable(
  "pending_friend_notifications",
  {
    id: bigserial({ mode: "bigint" }).primaryKey().notNull(),
    userId: text("user_id").notNull(),
    eventType: text("event_type").notNull(),
    activityType: text("activity_type").default("").notNull(),
    workoutId: text("workout_id"),
    payload: jsonb().notNull(),
    localDate: date("local_date").notNull(),
    status: text().default("pending").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    // When set, this row is auto-sent by the pending-send cron once NOW() passes
    // it (used to defer + merge a mile-completion push ~10 min so a photo can
    // ride along). NULL = the legacy user-confirmation ("ask") flow.
    sendAfterAt: timestamp("send_after_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    index("idx_pending_friend_notif_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.status.asc().nullsLast(),
    ),
    uniqueIndex("uq_pending_friend_notif_workout")
      .using(
        "btree",
        table.userId.asc().nullsLast(),
        table.eventType.asc().nullsLast(),
        table.workoutId.asc().nullsLast(),
      )
      .where(sql`((workout_id IS NOT NULL) AND (status = 'pending'::text))`),
    check(
      "pending_friend_notifications_status_check",
      sql`status = ANY (ARRAY['pending'::text, 'sent'::text, 'dismissed'::text, 'expired'::text])`,
    ),
  ],
);

export const friendships = pgTable(
  "friendships",
  {
    userId: text("user_id").notNull(),
    friendId: text("friend_id").notNull(),
    status: text().default("pending").notNull(),
    // Nullable on purpose: ADD COLUMN without NOT NULL stays a metadata-only
    // operation on a live table. Note Postgres evaluates the DEFAULT once at
    // DDL time, so every pre-existing row shares the deploy timestamp — which
    // is why migration 0026 pre-claims legacy rows via reminder_sent_at.
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    // Atomic claim column for the pending-request reminder, mirroring
    // h2h_matchups.notified_at. Claim-then-send keeps the nudge exactly-once.
    reminderSentAt: timestamp("reminder_sent_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    index("idx_friendships_friend_status").using(
      "btree",
      table.friendId.asc().nullsLast(),
      table.status.asc().nullsLast(),
    ),
    index("idx_friendships_user_status").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.status.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "friendships_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.friendId],
      foreignColumns: [users.userId],
      name: "friendships_friend_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.userId, table.friendId],
      name: "friendships_pkey",
    }),
    unique("unique_friendship_pair").on(table.userId, table.friendId),
  ],
);

export const closeFriends = pgTable(
  "close_friends",
  {
    userId: text("user_id").notNull(),
    closeFriendId: text("close_friend_id").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_close_friends_friend").using(
      "btree",
      table.closeFriendId.asc().nullsLast(),
    ),
    primaryKey({
      columns: [table.userId, table.closeFriendId],
      name: "close_friends_pkey",
    }),
  ],
);

export const dailySteps = pgTable(
  "daily_steps",
  {
    userId: text("user_id").notNull(),
    localDate: date("local_date").notNull(),
    steps: integer().notNull(),
    timezoneOffset: integer("timezone_offset").notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_daily_steps_user_date").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.localDate.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "daily_steps_user_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.userId, table.localDate],
      name: "daily_steps_pkey",
    }),
    check("daily_steps_steps_check", sql`steps >= 0`),
  ],
);

// One row = one missed local day that still counts toward the user's streak.
// The SINGLE substrate all three streak tokens converge on: Double Down writes
// kind 'double_down_recover', an auto-consumed Streak Save writes 'streak_save',
// and a friend's rescue writes 'streak_assist' (source_user = the giver). The
// composite PK makes every write idempotent (ON CONFLICT DO NOTHING) — the
// upload-vs-sweep race defense — and means a day can only ever be covered once.
export const streakCoverage = pgTable(
  "streak_coverage",
  {
    userId: text("user_id").notNull(),
    localDate: date("local_date").notNull(),
    kind: varchar({ length: 32 }).notNull(),
    // The local day whose activity triggered the coverage (e.g. the 2× run
    // day for a Double Down, the giver's day for an Assist).
    triggerDate: date("trigger_date"),
    // Assist only: who rescued this user. Plain text (no FK) so a deleted
    // giver never blocks the receiver's history.
    sourceUser: text("source_user"),
    // What the spender's token stamp read BEFORE this coverage was written
    // (`users.<kind>_last_used`), so a refund can put the meter back exactly
    // where it was rather than guessing. NULL means "never used before this
    // one" — which is also the correct value to restore. Nullable and
    // additive: rows written before the refund feature simply can't be
    // refunded, and `refundEarnedCoverage` skips them rather than inventing a
    // stamp.
    priorLastUsed: date("prior_last_used"),
    // The stamp this spend WROTE. Usually the same as `trigger_date`, but not
    // for an Assist: the coverage is triggered on the DONOR's day while the
    // meter is stamped in the RECIPIENT's, and those are different dates
    // across a timezone. The refund rolls back only while the live stamp
    // still equals this, so a later spend of the same token is never undone.
    spentStamp: date("spent_stamp"),
    // Assist only: the exchange that paid for this day. A refund closes it as
    // 'refunded', which is what hands the donor's mile back (getDonationBudget
    // counts only 'pending'/'accepted').
    offerId: uuid("offer_id"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "streak_coverage_user_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.userId, table.localDate],
      name: "streak_coverage_pkey",
    }),
  ],
);

// A coverage row that was handed BACK, because the user went and earned the
// day for real after a token had already carried it.
//
// The live row is DELETED rather than flagged, deliberately: `streak_coverage`
// is read by fifteen-odd queries across the streak walks, the admin analytics
// and the backfills, none of which carry a "still valid?" predicate — adding
// one to all of them is a leak waiting to happen, and a day the user actually
// ran is simply not a covered day any more. This table is the audit trail that
// deletion would otherwise lose: what was returned, when, and what the token
// stamp was rolled back to.
export const streakCoverageRefunds = pgTable(
  "streak_coverage_refunds",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    localDate: date("local_date").notNull(),
    kind: varchar({ length: 32 }).notNull(),
    sourceUser: text("source_user"),
    offerId: uuid("offer_id"),
    // The stamp the refund restored the meter to (NULL = "never used").
    restoredLastUsed: date("restored_last_used"),
    // When the coverage was originally written.
    coveredAt: timestamp("covered_at", { withTimezone: true, mode: "string" }),
    refundedAt: timestamp("refunded_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "streak_coverage_refunds_user_id_fkey",
    }).onDelete("cascade"),
    index("streak_coverage_refunds_user_idx").on(table.userId, table.localDate),
  ],
);

// Streak lifecycle events, currently just kind 'break': stamped once by the
// sweep when an enrolled user's streak actually breaks (no token covered it).
// Drives the "you can save your friend" flow — assist eligibility reads it,
// and the ON CONFLICT-guarded insert doubles as the push de-dupe so hourly
// sweep re-runs never re-notify.
export const streakEvents = pgTable(
  "streak_events",
  {
    userId: text("user_id").notNull(),
    localDate: date("local_date").notNull(),
    kind: varchar({ length: 24 }).notNull(),
    // Length of the streak that ended (what an assist would restore).
    priorStreak: integer("prior_streak").default(0).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "streak_events_user_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.userId, table.localDate, table.kind],
      name: "streak_events_pkey",
    }),
  ],
);

/**
 * A pending Streak Assist between two friends. Coverage costs TWO things now:
 * the recipient's own Assist token and one mile the donor ran past their goal
 * that day — so neither side can spend it alone, and both have to say yes.
 *
 * `initiator` says who has to answer: 'donor' means the mile was offered and
 * the recipient responds; 'recipient' means help was requested and the donor
 * responds. `donor_date` is the donor's local day the mile came from, which is
 * also the budget bucket (one donation per mile past goal, per day) — NULL on
 * an unanswered request because the donor hasn't committed a mile to it yet.
 *
 * Nothing expires these rows: an offer is dead the moment its target_date
 * falls out of the recipient's rescue window, which every read re-derives.
 */
export const streakAssistOffers = pgTable(
  "streak_assist_offers",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    donorId: text("donor_id").notNull(),
    recipientId: text("recipient_id").notNull(),
    initiator: varchar({ length: 12 }).notNull(),
    donorDate: date("donor_date"),
    targetDate: date("target_date").notNull(),
    status: varchar({ length: 12 }).default("pending").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    resolvedAt: timestamp("resolved_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    foreignKey({
      columns: [table.donorId],
      foreignColumns: [users.userId],
      name: "streak_assist_offers_donor_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.recipientId],
      foreignColumns: [users.userId],
      name: "streak_assist_offers_recipient_id_fkey",
    }).onDelete("cascade"),
    uniqueIndex("streak_assist_offers_pending_key")
      .on(table.donorId, table.recipientId, table.targetDate)
      .where(sql`((status)::text = 'pending'::text)`),
    index("streak_assist_offers_recipient_idx").on(
      table.recipientId,
      table.status,
    ),
    index("streak_assist_offers_donor_idx").on(table.donorId, table.donorDate),
  ],
);

// One row per injury pause. A pause ELIDES local dates from the streak walk
// rather than covering them (see streakFeatureCore.makePausePredicate): the run
// either side joins up, so the streak is frozen at its pre-injury length and
// cannot grow while paused, even on days the user does log a walk.
//
// The interval is HALF-OPEN — paused = [started_on, resumed_on) — so the day a
// user resumes counts for them immediately. An active pause has resumed_on
// NULL and runs to today. `frozen_streak` is the snapshot at started_on - 1,
// kept for display and audit; the walk re-derives the number rather than
// trusting it.
export const streakPauses = pgTable(
  "streak_pauses",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    startedOn: date("started_on").notNull(),
    resumedOn: date("resumed_on"),
    frozenStreak: integer("frozen_streak").default(0).notNull(),
    // Set when the pause ran past the 180-day cap. An expired pause stops
    // bridging, so its days revert to ordinary misses and the streak ends —
    // longest_streak has already ratcheted to the frozen value by then.
    expiredAt: timestamp("expired_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "streak_pauses_user_id_fkey",
    }).onDelete("cascade"),
    // One active pause per user, enforced by the DB so two racing devices
    // can't open two.
    uniqueIndex("streak_pauses_one_active_key")
      .on(table.userId)
      .where(sql`(resumed_on IS NULL)`),
    index("streak_pauses_user_idx").on(table.userId, table.startedOn),
  ],
);

export const notificationAudienceSettings = pgTable(
  "notification_audience_settings",
  {
    userId: text("user_id").notNull(),
    direction: text().notNull(),
    eventType: text("event_type").notNull(),
    activityType: text("activity_type").default("").notNull(),
    audience: text().notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [
        table.userId,
        table.direction,
        table.eventType,
        table.activityType,
      ],
      name: "notification_audience_settings_pkey",
    }),
    check(
      "notification_audience_settings_direction_check",
      sql`direction = ANY (ARRAY['outgoing'::text, 'incoming'::text])`,
    ),
    check(
      "notification_audience_settings_audience_check",
      sql`audience = ANY (ARRAY['none'::text, 'close'::text, 'all'::text, 'ask'::text, 'match_run'::text])`,
    ),
  ],
);

export const friendNotificationSettings = pgTable(
  "friend_notification_settings",
  {
    userId: text("user_id").notNull(),
    friendId: text("friend_id").notNull(),
    muted: boolean().default(false).notNull(),
    nudgesMuted: boolean("nudges_muted").default(false).notNull(),
    activityMuted: boolean("activity_muted").default(false).notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
    updatedAt: timestamp("updated_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.friendId],
      name: "friend_notification_settings_pkey",
    }),
  ],
);

export const competitionUsers = pgTable(
  "competition_users",
  {
    competitionId: text("competition_id").notNull(),
    userId: text("user_id").notNull(),
    progress: jsonb(),
    inviteStatus: varchar("invite_status", { length: 20 }),
    // Team membership within the competition (id from competitions.teams).
    // NULL = unassigned; cleared when the team is deleted.
    teamId: text("team_id"),
    placement: integer(),
    lastKnownRank: integer("last_known_rank"),
    lastKnownScore: doublePrecision("last_known_score"),
    lastRankUpdatedAt: timestamp("last_rank_updated_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    index("idx_competition_users_comp").using(
      "btree",
      table.competitionId.asc().nullsLast(),
    ),
    index("idx_competition_users_competition").using(
      "btree",
      table.competitionId.asc().nullsLast(),
    ),
    index("idx_competition_users_rank_cache")
      .using(
        "btree",
        table.competitionId.asc().nullsLast(),
        table.lastKnownRank.asc().nullsLast(),
      )
      .where(sql`((invite_status)::text = 'accepted'::text)`),
    index("idx_competition_users_user").using(
      "btree",
      table.userId.asc().nullsLast(),
    ),
    index("idx_competition_users_user_status").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.inviteStatus.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "competition_users_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.competitionId],
      foreignColumns: [competitions.id],
      name: "competition_users_competition_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.competitionId, table.userId],
      name: "competition_users_pkey",
    }),
    check(
      "competition_users_invite_status_check",
      sql`(invite_status)::text = ANY ((ARRAY['pending'::character varying, 'accepted'::character varying, 'declined'::character varying])::text[])`,
    ),
  ],
);

// User-generated social posts. A single row is the unit of content (photo +
// optional caption + denormalized run stats) and can be surfaced as a Story
// (24h ephemeral, share_to_story) and/or in the permanent Feed (share_to_feed).
// The photo is uploaded flattened (overlay baked in) to /uploads/posts/.
export const posts = pgTable(
  "posts",
  {
    postId: uuid("post_id").defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    mediaUrl: text("media_url").notNull(),
    // FRONT & BACK (the "dual" capture): the SWAPPED composition of the same
    // two frames — front camera large with the back inset, where `media_url`
    // is back-large with the front inset. NULL on every ordinary post.
    //
    // Two finished pictures rather than two raw frames, deliberately. The
    // inset is BAKED into both, so `media_url` alone is already a complete,
    // recognisable front-and-back photo: the profile grid, the story viewer,
    // the share cards, the website's unfurl, the widgets and every shipped
    // app build render it correctly with no change at all, and this column is
    // pure enhancement — the client that understands it lets you tap the
    // inset to swap which frame is large. Storing two CLEAN frames instead
    // would have left every one of those surfaces showing half the photo.
    //
    // The inset geometry is identical in both, so the swap reads as the small
    // picture staying put while the big one changes (iOS `DualPhotoLayout` is
    // the single definition of that rectangle).
    dualMediaUrl: text("dual_media_url"),
    dualInsetCorner: text("dual_inset_corner"),
    caption: text(),
    workoutId: varchar("workout_id", { length: 255 }),
    // Denormalized {distance, pace, duration, streak, date} captured at post time
    // so the post survives later edits/deletes of the underlying workout.
    statsSnapshot: jsonb("stats_snapshot"),
    localDate: date("local_date").notNull(),
    shareToFeed: boolean("share_to_feed").default(true).notNull(),
    shareToStory: boolean("share_to_story").default(false).notNull(),
    // Absolute expiry (created_at + 24h) set only when shared to story.
    storyExpiresAt: timestamp("story_expires_at", {
      withTimezone: true,
      mode: "string",
    }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    deletedAt: timestamp("deleted_at", { withTimezone: true, mode: "string" }),
    // Auto-generated post (the route/stats card published when the user skips
    // the photo prompt) vs a deliberate user post. An auto post may be replaced
    // in place by a user post; a live user post blocks re-posting for the same
    // workout until it's deleted (one deliberate post per workout).
    isAuto: boolean("is_auto").default(false).notNull(),
    // Whether the post surfaces the workout's route map alongside the photo.
    includeRoute: boolean("include_route").default(true).notNull(),
    // Instagram-style collab post: the author invites ONE accepted friend as
    // coauthor ('pending' → 'accepted'; decline clears all three columns).
    // Once accepted the post reaches both friend circles, shows on both
    // profiles, and coauthor_workout_id (their mile that day, linked at
    // accept time) suppresses their duplicate raw-workout feed entry.
    coauthorUserId: text("coauthor_user_id"),
    coauthorStatus: text("coauthor_status"),
    coauthorWorkoutId: varchar("coauthor_workout_id", { length: 255 }),
    // Does this collab show on the COAUTHOR's own profile grid? Instagram
    // keeps tags off your grid; here they landed on both. Tri-state on
    // purpose: NULL = "follow my `tagged_posts_on_profile` setting", so
    // flipping that switch retroactively covers every tag the user already
    // has, while an explicit true/false is a per-post override that survives
    // later setting changes. Grid ONLY — the Tagged tab, the author's own
    // profile and both circles' feeds are deliberately untouched.
    coauthorOnProfile: boolean("coauthor_on_profile"),
    // Does this collab reach the COAUTHOR's own friend circle?
    //
    // Sibling of coauthor_on_profile and deliberately a SEPARATE switch: being
    // credited on a walk and broadcasting it to your friends are two different
    // consents. "Keep it off my grid" is curation; "keep it out of my friends'
    // feeds" is reach, and a user who wants the second almost never wants to
    // give up the tag itself.
    //
    // Tri-state for the same reason as coauthor_on_profile, except the middle
    // state is a constant rather than a preference: NULL = TRUE, which is what
    // every pre-existing collab already does. Only an explicit FALSE withholds
    // reach, and it withholds NOTHING else — the post stays on the author's
    // feed, the tag stays visible, and the coauthor still sees it themselves.
    coauthorOnFeed: boolean("coauthor_on_feed"),
    // Pinned to the top of the author's own profile grid (Instagram's 3-pin
    // model). Timestamp rather than a boolean so the pins have a stable order
    // of their own — most recently pinned first — independent of post date.
    // The cap (POST_PIN_LIMIT) is enforced in the service, not the schema: it
    // is a product number, and a CHECK constraint over a windowed count is not
    // expressible anyway.
    pinnedAt: timestamp("pinned_at", { withTimezone: true, mode: "string" }),
    // "Posted live": the author shared this inside the 10-minute fresh window
    // after finishing the run. Client-claimed at create time (the client owns
    // the window — it's anchored to when the app SAW the finished workout);
    // legacy builds that don't send it get a server-side derivation in the
    // feed query. Cosmetic only: drives the FRESH chip every viewer sees.
    postedFresh: boolean("posted_fresh").default(false).notNull(),
    // The buddy walk this post stands for, when it came from a recap.
    //
    // Already recorded per participant on post_coauthors, but that row does not
    // exist for the AUTHOR — so a walk whose crew all dropped out had a post
    // nothing could find by session. The recap asks "has this walk been posted
    // yet" on every open, for every participant, and that question is what
    // stops two people opening two posts for one walk.
    buddySessionId: varchar("buddy_session_id", { length: 32 }),
    // The ONE competition the poster put on this photo, or NULL.
    //
    // Opt-in by construction, which is the whole point: a post already carries
    // `competitions` (every live competition the author is in, for the sticker
    // tray), and drawing a chip from THAT is what `CompetitionFlairRow` did —
    // it announced a closed group's user-typed name to the author's whole
    // circle, unasked, on walks that had nothing to do with it. This records
    // which one they actually chose, so the tappable chip can name that one and
    // no other. Nullable with no default: absent means the poster added none,
    // which is what every existing row and every shipped client means.
    competitionId: varchar("competition_id", { length: 32 }),
  },
  (table) => [
    // "Has this session been posted?" — asked on every recap open. Partial
    // because buddy posts are a small slice of the table and the lookup always
    // states `IS NOT NULL` (a partial index is only usable when the planner can
    // prove the query implies its predicate).
    index("idx_posts_buddy_session")
      .using(
        "btree",
        table.buddySessionId.asc().nullsLast(),
        table.createdAt.desc().nullsFirst(),
      )
      .where(sql`(buddy_session_id IS NOT NULL AND deleted_at IS NULL)`),
    index("idx_posts_user_created").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    // The grid asks for "this author's pins" as its own small query before the
    // paged body. Partial because pinned posts are a handful of rows across the
    // whole table and the query always states `pinned_at IS NOT NULL`.
    index("idx_posts_user_pinned")
      .using(
        "btree",
        table.userId.asc().nullsLast(),
        table.pinnedAt.desc().nullsFirst(),
      )
      .where(sql`(pinned_at IS NOT NULL AND deleted_at IS NULL)`),
    index("idx_posts_feed")
      .using("btree", table.createdAt.desc().nullsFirst())
      .where(sql`(deleted_at IS NULL AND share_to_feed)`),
    index("idx_posts_story_active")
      .using(
        "btree",
        table.userId.asc().nullsLast(),
        table.storyExpiresAt.asc().nullsLast(),
      )
      .where(sql`(deleted_at IS NULL AND share_to_story)`),
    // One live FEED post per workout — lets a run's auto route/stats post be
    // replaced in place by a promoted photo (upsert by workout_id) instead of
    // creating a second feed item. Story-only posts are exempt so a run can
    // have both its feed record and an ephemeral story photo.
    uniqueIndex("uq_posts_workout_active")
      .on(table.workoutId)
      .where(
        sql`(deleted_at IS NULL AND workout_id IS NOT NULL AND share_to_feed)`,
      ),
    // ...and one live story-only photo per workout (retakes replace in place).
    uniqueIndex("uq_posts_workout_story")
      .on(table.workoutId)
      .where(
        sql`(deleted_at IS NULL AND workout_id IS NOT NULL AND share_to_story AND NOT share_to_feed)`,
      ),
    // Collab lookups: the unified feed's "does a collab post stand in for this
    // workout" NOT EXISTS probes coauthor_workout_id per candidate row, and the
    // profile grid / Tagged tab filter on coauthor_user_id — both were
    // unindexed (sequential scans that grow with the posts table). Partial:
    // the overwhelming majority of posts carry no coauthor.
    index("idx_posts_coauthor_workout")
      .using("btree", table.coauthorWorkoutId.asc().nullsLast())
      .where(sql`(coauthor_workout_id IS NOT NULL)`),
    index("idx_posts_coauthor_user")
      .using("btree", table.coauthorUserId.asc().nullsLast())
      .where(sql`(coauthor_user_id IS NOT NULL)`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "posts_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.workoutId],
      foreignColumns: [workouts.workoutId],
      name: "posts_workout_id_fkey",
    }).onDelete("set null"),
    foreignKey({
      columns: [table.coauthorUserId],
      foreignColumns: [users.userId],
      name: "posts_coauthor_user_id_fkey",
    }).onDelete("set null"),
    foreignKey({
      columns: [table.coauthorWorkoutId],
      foreignColumns: [workouts.workoutId],
      name: "posts_coauthor_workout_id_fkey",
    }).onDelete("set null"),
    // Enum-only (no null-pairing) so the coauthor account-deletion SET NULL
    // can't violate it; queries always key on user_id + status together.
    check(
      "posts_coauthor_status_check",
      sql`coauthor_status IS NULL OR coauthor_status = ANY (ARRAY['pending'::text, 'accepted'::text])`,
    ),
  ],
);

// One row per (story, viewer) — powers the "unviewed first" ordering and the
// seen-ring state in the stories rail.
export const storyViews = pgTable(
  "story_views",
  {
    postId: uuid("post_id").notNull(),
    viewerId: text("viewer_id").notNull(),
    viewedAt: timestamp("viewed_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "story_views_post_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.viewerId],
      foreignColumns: [users.userId],
      name: "story_views_viewer_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.postId, table.viewerId],
      name: "story_views_pkey",
    }),
  ],
);

// One emoji reaction per (story, user) — the ephemeral counterpart to feed
// hype. Re-reacting replaces the emoji. Shown to the author in the
// "seen by" list and pushed as a lightweight notification.
export const storyReactions = pgTable(
  "story_reactions",
  {
    postId: uuid("post_id").notNull(),
    userId: text("user_id").notNull(),
    emoji: varchar({ length: 16 }).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "story_reactions_post_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "story_reactions_user_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.postId, table.userId],
      name: "story_reactions_pkey",
    }),
  ],
);

// Abuse reports on posts (App Store Guideline 1.2). One report per
// (post, reporter); moderators action the open queue.
export const postReports = pgTable(
  "post_reports",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    postId: uuid("post_id").notNull(),
    reporterId: text("reporter_id").notNull(),
    reason: text().notNull(),
    details: text(),
    status: text().default("open").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("post_reports_dedupe_idx").using(
      "btree",
      table.postId.asc().nullsLast(),
      table.reporterId.asc().nullsLast(),
    ),
    index("idx_post_reports_status").using(
      "btree",
      table.status.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "post_reports_post_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.reporterId],
      foreignColumns: [users.userId],
      name: "post_reports_reporter_id_fkey",
    }).onDelete("cascade"),
    check(
      "post_reports_reason_check",
      sql`reason = ANY (ARRAY['spam'::text, 'nudity'::text, 'harassment'::text, 'violence'::text, 'other'::text])`,
    ),
  ],
);

// Instagram-style comments on feed posts. One level of nesting: a reply's
// parent_comment_id always points at a TOP-LEVEL comment (replies to replies
// are re-rooted at write time). Soft-deleted like posts; deleting a top-level
// comment also soft-deletes its replies.
export const postComments = pgTable(
  "post_comments",
  {
    commentId: uuid("comment_id").defaultRandom().primaryKey().notNull(),
    postId: uuid("post_id"),
    workoutId: varchar("workout_id", { length: 255 }),
    userId: text("user_id").notNull(),
    parentCommentId: uuid("parent_comment_id"),
    content: text().notNull(),
    // A sticker comment (a `COMMENT_STICKERS` id, iOS `FlameyPackSticker`).
    // `content` still holds a readable stand-in ("🔥 LET'S GOOO") so older
    // apps, pushes and admin tools that only read text show something true.
    stickerId: varchar("sticker_id", { length: 64 }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    deletedAt: timestamp("deleted_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    index("idx_post_comments_post")
      .using(
        "btree",
        table.postId.asc().nullsLast(),
        table.createdAt.asc().nullsLast(),
      )
      .where(sql`(deleted_at IS NULL AND post_id IS NOT NULL)`),
    index("idx_post_comments_workout")
      .using(
        "btree",
        table.workoutId.asc().nullsLast(),
        table.createdAt.asc().nullsLast(),
      )
      .where(sql`(deleted_at IS NULL AND workout_id IS NOT NULL)`),
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "post_comments_post_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.workoutId],
      foreignColumns: [workouts.workoutId],
      name: "post_comments_workout_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "post_comments_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.parentCommentId],
      foreignColumns: [table.commentId],
      name: "post_comments_parent_fkey",
    }).onDelete("cascade"),
    check(
      "post_comments_content_check",
      sql`char_length(content) >= 1 AND char_length(content) <= 1000`,
    ),
    check(
      "post_comments_one_target_check",
      sql`((post_id IS NOT NULL)::int + (workout_id IS NOT NULL)::int) = 1`,
    ),
  ],
);

// Abuse reports on comments (App Store Guideline 1.2) — mirrors post_reports.
// One report per (comment, reporter); moderators action the open queue.
export const commentReports = pgTable(
  "comment_reports",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    commentId: uuid("comment_id").notNull(),
    reporterId: text("reporter_id").notNull(),
    reason: text().notNull(),
    details: text(),
    status: text().default("open").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("comment_reports_dedupe_idx").using(
      "btree",
      table.commentId.asc().nullsLast(),
      table.reporterId.asc().nullsLast(),
    ),
    index("idx_comment_reports_status").using(
      "btree",
      table.status.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.commentId],
      foreignColumns: [postComments.commentId],
      name: "comment_reports_comment_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.reporterId],
      foreignColumns: [users.userId],
      name: "comment_reports_reporter_id_fkey",
    }).onDelete("cascade"),
    check(
      "comment_reports_reason_check",
      sql`reason = ANY (ARRAY['spam'::text, 'nudity'::text, 'harassment'::text, 'violence'::text, 'other'::text])`,
    ),
  ],
);

// Directed user blocks. Filtering applies in BOTH directions so neither party
// sees the other's posts/stories once a block exists.
export const userBlocks = pgTable(
  "user_blocks",
  {
    blockerId: text("blocker_id").notNull(),
    blockedId: text("blocked_id").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_user_blocks_blocked").using(
      "btree",
      table.blockedId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.blockerId],
      foreignColumns: [users.userId],
      name: "user_blocks_blocker_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.blockedId],
      foreignColumns: [users.userId],
      name: "user_blocks_blocked_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.blockerId, table.blockedId],
      name: "user_blocks_pkey",
    }),
  ],
);

// Operational error log for the admin dashboard. Written fire-and-forget by
// logError() at failure sites (push/APNs sends, auth, cron). No FK on user_id:
// a logging insert must never fail because a referenced row is gone.
export const errorLog = pgTable(
  "error_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    category: text().notNull(),
    userId: text("user_id"),
    message: text().notNull(),
    context: jsonb(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [
    index("idx_error_log_created_at").using(
      "btree",
      table.createdAt.desc().nullsFirst(),
    ),
    index("idx_error_log_category").using(
      "btree",
      table.category.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
  ],
);

// Live tracking presence: one row per user (PK), replaced by upsert on every
// session start — the table is bounded by user count, so there is no growth
// and no sweep. "Currently out" is a query-time predicate: ended_at IS NULL
// AND last_seen_at within LIVE_PRESENCE_WINDOW_SECONDS (liveTrackingService).
// session_id rotates per start so a zombie second device's heartbeats are
// rejectable instead of resurrecting an ended session.
export const liveTrackingSessions = pgTable(
  "live_tracking_sessions",
  {
    userId: text("user_id").primaryKey().notNull(),
    sessionId: uuid("session_id").defaultRandom().notNull(),
    workoutType: varchar("workout_type", { length: 50 }).notNull(),
    startedAt: timestamp("started_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    /// Live distance, in miles, as of the last heartbeat.
    ///
    /// Presence answered "they are out" and nothing else, so a friend's card
    /// could say someone was walking but never how it was going — which is the
    /// part anyone watching actually wants. Clamped MONOTONIC on write: a
    /// heartbeat that arrives out of order, or from a device whose GPS burped,
    /// must never make a friend's number go backwards in front of an audience.
    distanceMiles: doublePrecision("distance_miles").default(0).notNull(),
    lastSeenAt: timestamp("last_seen_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
    endedAt: timestamp("ended_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "live_tracking_sessions_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// "Looking for a buddy right now": one row per user, stamped while their buddy
// setup screen is open (a heartbeat). Read only inside a short window, so a
// row left behind by a closed app simply stops counting. Friends who are BOTH
// looking see each other, the Spotify-Jam moment. Coarse on purpose: no
// location, nothing but "now" and walk vs run.
export const buddyLooking = pgTable(
  "buddy_looking",
  {
    userId: text("user_id").primaryKey().notNull(),
    activityType: varchar("activity_type", { length: 16 }),
    lookingAt: timestamp("looking_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_looking_user_id_fkey",
    }).onDelete("cascade"),
    index("idx_buddy_looking_looking_at").using(
      "btree",
      table.lookingAt.desc().nullsFirst(),
    ),
  ],
);

// A walker's live route on a buddy walk. The row IS their opt-in for this walk:
// no row, nothing stored and nothing served. Ephemeral by design (deleted when
// they finish or leave and when the session closes). Points are [lat, lng], and
// the phone only releases one after moving past it by route_privacy_meters, so
// neither end of a walk is ever here. See buddyLiveRouteService.
export const buddyLiveRoutes = pgTable(
  "buddy_live_routes",
  {
    sessionId: varchar("session_id", { length: 32 }).notNull(),
    userId: text("user_id").notNull(),
    points: jsonb().default([]).notNull(),
    pointCount: integer("point_count").default(0).notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.sessionId, table.userId],
      name: "buddy_live_routes_pkey",
    }),
    foreignKey({
      columns: [table.sessionId],
      foreignColumns: [buddySessions.id],
      name: "buddy_live_routes_session_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_live_routes_user_id_fkey",
    }).onDelete("cascade"),
    index("idx_buddy_live_routes_updated_at").using(
      "btree",
      table.updatedAt.asc().nullsLast(),
    ),
  ],
);

// A walker's buddy-walk Live Activity (the lock-screen countdown), by the
// ActivityKit push token it reported. The server pushes the countdown, "it
// started — tap to record" and the end through it, so a phone locked in a
// pocket still shows the walk starting. One per walker per walk; deleted when
// the walk closes or they leave.
export const buddyLiveActivities = pgTable(
  "buddy_live_activities",
  {
    sessionId: varchar("session_id", { length: 32 }).notNull(),
    userId: text("user_id").notNull(),
    pushToken: text("push_token").notNull(),
    // 'production' | 'sandbox', as for device_tokens.
    environment: text().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.sessionId, table.userId],
      name: "buddy_live_activities_pkey",
    }),
    foreignKey({
      columns: [table.sessionId],
      foreignColumns: [buddySessions.id],
      name: "buddy_live_activities_session_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_live_activities_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// "Tell me when they're out": `user_id` asked to be pinged when `friend_id`
// starts a walk. Per-friend, opt-in, removable; who follows whom is never
// shown to the friend.
export const buddyOutAlerts = pgTable(
  "buddy_out_alerts",
  {
    userId: text("user_id").notNull(),
    friendId: text("friend_id").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.friendId],
      name: "buddy_out_alerts_pkey",
    }),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_out_alerts_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.friendId],
      foreignColumns: [users.userId],
      name: "buddy_out_alerts_friend_id_fkey",
    }).onDelete("cascade"),
    index("idx_buddy_out_alerts_friend").using("btree", table.friendId.asc().nullsLast()),
  ],
);

// One out-alert per (subscriber, friend, the FRIEND's local day): the claim
// that keeps a friend who walks three times a day from pinging you three
// times. Never deleted by the send path.
export const buddyOutAlertLog = pgTable(
  "buddy_out_alert_log",
  {
    userId: text("user_id").notNull(),
    friendId: text("friend_id").notNull(),
    localDate: date("local_date").notNull(),
    sentAt: timestamp("sent_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.friendId, table.localDate],
      name: "buddy_out_alert_log_pkey",
    }),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_out_alert_log_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.friendId],
      foreignColumns: [users.userId],
      name: "buddy_out_alert_log_friend_id_fkey",
    }).onDelete("cascade"),
  ],
);

// Nearby friends: a short random token a phone broadcasts over Bluetooth
// while buddy setup is open. It means nothing without this table, rotates,
// and expires in minutes, so the broadcast never identifies anyone.
export const buddyNearbyTokens = pgTable(
  "buddy_nearby_tokens",
  {
    token: varchar({ length: 16 }).primaryKey().notNull(),
    userId: text("user_id").notNull(),
    expiresAt: timestamp("expires_at", { withTimezone: true, mode: "string" }).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_nearby_tokens_user_id_fkey",
    }).onDelete("cascade"),
    index("idx_buddy_nearby_tokens_user").using("btree", table.userId.asc().nullsLast()),
    index("idx_buddy_nearby_tokens_expires").using("btree", table.expiresAt.asc().nullsLast()),
  ],
);

export const androidWaitlist = pgTable(
  "android_waitlist",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    // Stored normalized (trimmed + lowercased by waitlistService); the UNIQUE
    // constraint makes signups idempotent so the endpoint can't be used to
    // probe whether an address is already on the list.
    email: text().notNull(),
    source: text().default("website").notNull(),
    createdAt: timestamp("created_at", {
      withTimezone: true,
      mode: "string",
    }).defaultNow(),
  },
  (table) => [unique("android_waitlist_email_unique").on(table.email)],
);

// ---------------------------------------------------------------------------
// Buddy Walks & Runs
//
// A live shared walk/run: several friends move at the same time and see each
// other's progress. The session is SERVER-AUTHORITATIVE — every participant
// reports to the backend and reads everyone else back from it. There is no
// peer-to-peer link, which is what makes a remote session work at all and what
// keeps the session alive when two people on the same walk drift apart.
//
// A session DECORATES a normal workout; it never replaces one. Each participant
// is running the ordinary WorkoutTrackingView / HealthKit / upload path, so
// streaks, daily-mile, competitions and badges are untouched by this feature.
// The live numbers below are for DISPLAY; the authoritative result is stamped
// later by reconcileBuddySessions() from the real synced HKWorkout.
// ---------------------------------------------------------------------------
export const buddySessions = pgTable(
  "buddy_sessions",
  {
    id: varchar({ length: 32 })
      .default(sql`replace((gen_random_uuid())::text, '-'::text, ''::text)`)
      .primaryKey()
      .notNull(),
    // Short human-shareable code. Unique only among sessions that are still
    // open (partial index below) so codes recycle instead of exhausting.
    joinCode: varchar("join_code", { length: 8 }).notNull(),
    hostUserId: text("host_user_id"),
    mode: text().notNull(),
    // Miles for coop_goal/race_goal, minutes for race_time, NULL for 'together'.
    goalValue: doublePrecision("goal_value"),
    activityType: varchar("activity_type", { length: 50 }).notNull(),
    status: text().notNull(),
    // Which door people actually came through. Worth measuring before investing
    // in the proximity handshake.
    origin: text().notNull(),
    // Who may join WITHOUT an invite: 'friends' (any friend of the host — the
    // behaviour every walk had before this existed), 'close_friends' (only the
    // host's close friends), 'invite_only'. NULL = 'friends', so every row and
    // every client predating the field keeps exactly what it had.
    joinPolicy: text("join_policy"),
    // Set when the host folded this lobby into a friend's walk ("Combine
    // walks"): the row is cancelled and everyone on it moved there. Clients
    // still polling it follow this to the walk they're now on.
    mergedInto: varchar("merged_into", { length: 32 }),
    // Phase 4 (scheduled long-distance sessions). NULL for everything today.
    scheduledStartAt: timestamp("scheduled_start_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Claim column for the "starts in 15 minutes" push — claimed BEFORE the
    // send so overlapping containers on a deploy can't double-notify. Nullable
    // with NO default on purpose: a default of now() would be stored as a
    // missing-value and make every pre-existing row read as already-reminded
    // (PG 11+ ADD COLUMN behaviour), which here would be harmless but is the
    // trap documented in the backend rules and not worth rehearsing.
    scheduledReminderSentAt: timestamp("scheduled_reminder_sent_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Set a few seconds in the FUTURE at start, so every client counts down to
    // the same wall-clock instant instead of each starting when its own request
    // happens to return.
    startedAt: timestamp("started_at", { withTimezone: true, mode: "string" }),
    // Only meaningful for race_time — computed from goal_value at start.
    endsAt: timestamp("ends_at", { withTimezone: true, mode: "string" }),
    endedAt: timestamp("ended_at", { withTimezone: true, mode: "string" }),
    winnerUserId: text("winner_user_id"),
    // Bumped on EVERY mutation. This is the polling cursor: clients send
    // ?since=<version> and get a 304 when nothing has changed.
    stateVersion: integer("state_version").default(1).notNull(),
    localDate: date("local_date").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("uq_buddy_sessions_join_code_open")
      .using("btree", table.joinCode.asc().nullsLast())
      .where(sql`(status = ANY (ARRAY['lobby'::text, 'active'::text]))`),
    index("idx_buddy_sessions_status_created").using(
      "btree",
      table.status.asc().nullsLast(),
      table.createdAt.desc().nullsLast(),
    ),
    foreignKey({
      columns: [table.hostUserId],
      foreignColumns: [users.userId],
      name: "buddy_sessions_host_user_id_fkey",
    }).onDelete("set null"),
    foreignKey({
      columns: [table.winnerUserId],
      foreignColumns: [users.userId],
      name: "buddy_sessions_winner_user_id_fkey",
    }).onDelete("set null"),
    check(
      "buddy_sessions_mode_check",
      sql`mode = ANY (ARRAY['together'::text, 'coop_goal'::text, 'race_goal'::text, 'race_time'::text])`,
    ),
    check(
      "buddy_sessions_status_check",
      sql`status = ANY (ARRAY['lobby'::text, 'active'::text, 'completed'::text, 'cancelled'::text])`,
    ),
    check(
      "buddy_sessions_origin_check",
      sql`origin = ANY (ARRAY['invite'::text, 'code'::text, 'join_active'::text, 'nearby'::text])`,
    ),
    check(
      "buddy_sessions_join_policy_check",
      sql`join_policy IS NULL OR join_policy = ANY (ARRAY['friends'::text, 'close_friends'::text, 'invite_only'::text])`,
    ),
  ],
);

export const buddySessionParticipants = pgTable(
  "buddy_session_participants",
  {
    sessionId: varchar("session_id", { length: 32 }).notNull(),
    userId: text("user_id").notNull(),
    status: text().notNull(),
    invitedBy: text("invited_by"),
    joinedAt: timestamp("joined_at", { withTimezone: true, mode: "string" }),
    readyAt: timestamp("ready_at", { withTimezone: true, mode: "string" }),
    finishedAt: timestamp("finished_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Live, MONOTONIC. Progress is clamped up (never rejected, never lowered):
    // a rejected report freezes a participant whose GPS burped, which reads as a
    // bug to everyone else watching the roster.
    distanceMiles: doublePrecision("distance_miles").default(0).notNull(),
    durationSeconds: integer("duration_seconds").default(0).notNull(),
    // Staleness is derived from this at READ time (>90s → "out of range" in the
    // UI). No cron is involved in the live display.
    lastProgressAt: timestamp("last_progress_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Stamped by reconcileBuddySessions() once the real workout syncs.
    workoutId: varchar("workout_id", { length: 255 }),
    finalDistanceMiles: doublePrecision("final_distance_miles"),
    place: integer(),
    // Indoor vs outdoor is PER PARTICIPANT, not per session: two people can
    // walk "together" with one on a treadmill and one on a street, and the
    // choice decides which instrument that phone measures with (GPS vs
    // pedometer). NULL = never chosen, which the client reads as outdoor.
    locationType: text("location_type"),
    // Walk vs run is PER PARTICIPANT too, for the same reason: it is what that
    // person's own workout records, and a friend running beside a walker is
    // still on the walk. NULL = never chosen (every pre-field client), which
    // reads as the session's own `activity_type`.
    activityType: text("activity_type"),
    // The walker has MANUALLY paused (their instruction, not the tracker's
    // movement guess — the roster must never render an auto-pause, which is a
    // deliberately lenient chip that flaps). Written on every progress report,
    // and reports keep flowing through a pause precisely so a paused buddy
    // reads as paused rather than ageing into "out of range".
    //
    // Nullable with NO default, the additive convention here: an older client
    // never sends the flag, and NULL is exactly the behaviour it already has.
    isPaused: boolean("is_paused"),
    // Per-VIEWER removal of a finished walk from the history screen. Only ever
    // hides this participant's own row from their own archive — the walk
    // happened, and the other people on it keep it. Nothing is deleted, so an
    // accidental hide costs nothing and a shared total can't silently drift.
    hiddenAt: timestamp("hidden_at", { withTimezone: true, mode: "string" }),
    // When this person ASKED to join (status 'requested') rather than being
    // invited. Stays set once they're answered, which is how a 'declined'
    // row from a refused request is told apart from a declined invite —
    // the two are the same status and must not be the same authorization.
    // Nullable, no default: an invited row never had one.
    requestedAt: timestamp("requested_at", {
      withTimezone: true,
      mode: "string",
    }),
    // When this walker was last pushed "your phone isn't recording this walk"
    // (`alertSilentWalkers`): never reported once the walk started, or went
    // quiet mid-walk. The claim column, so the push fires once per silence.
    // Nullable, no default: a row that was never alerted has none.
    trackingAlertSentAt: timestamp("tracking_alert_sent_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Which device the latest progress report came from: 'phone' | 'watch'.
    // NULL from a client that doesn't say (every build before Watch buddy
    // walks), read as the phone. Lets the phone stand down while the Watch
    // is recording the walk instead of starting a second workout.
    reportingDevice: text("reporting_device"),
  },
  (table) => [
    index("idx_buddy_participants_user_status").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.status.asc().nullsLast(),
    ),
    // "Is this workout part of a walk that has already been posted?" — asked
    // once per candidate workout by the unified feed, which is the hottest
    // query in the product. Partial because a linked workout is a small slice
    // of the table and every lookup states `IS NOT NULL` (a partial index is
    // only usable when the planner can prove the query implies its predicate).
    index("idx_buddy_participants_workout")
      .using("btree", table.workoutId.asc().nullsLast())
      .where(sql`(workout_id IS NOT NULL)`),
    foreignKey({
      columns: [table.sessionId],
      foreignColumns: [buddySessions.id],
      name: "buddy_session_participants_session_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_session_participants_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.workoutId],
      foreignColumns: [workouts.workoutId],
      name: "buddy_session_participants_workout_id_fkey",
    }).onDelete("set null"),
    primaryKey({
      columns: [table.sessionId, table.userId],
      name: "buddy_session_participants_pkey",
    }),
    check(
      "buddy_session_participants_status_check",
      sql`status = ANY (ARRAY['invited'::text, 'joined'::text, 'ready'::text, 'active'::text, 'finished'::text, 'left'::text, 'declined'::text, 'requested'::text])`,
    ),
    check(
      "buddy_session_participants_location_type_check",
      sql`location_type IS NULL OR location_type = ANY (ARRAY['outdoor'::text, 'indoor'::text])`,
    ),
    check(
      "buddy_session_participants_activity_type_check",
      sql`activity_type IS NULL OR activity_type = ANY (ARRAY['walking'::text, 'running'::text])`,
    ),
  ],
);

// Append-only timeline. Drives the recap screen and the auto-generated caption
// on the collab post ("Rob hit the goal first at 22:14").
export const buddySessionEvents = pgTable(
  "buddy_session_events",
  {
    id: bigserial({ mode: "bigint" }).primaryKey().notNull(),
    sessionId: varchar("session_id", { length: 32 }).notNull(),
    userId: text("user_id"),
    kind: text().notNull(),
    payload: jsonb(),
    at: timestamp({ withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_buddy_events_session_at").using(
      "btree",
      table.sessionId.asc().nullsLast(),
      table.at.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.sessionId],
      foreignColumns: [buddySessions.id],
      name: "buddy_session_events_session_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "buddy_session_events_user_id_fkey",
    }).onDelete("set null"),
  ],
);

// Multi-person collab posts.
//
// The legacy coauthor mechanism is three SCALAR columns on `posts`
// (coauthor_user_id / coauthor_status / coauthor_workout_id) and therefore tops
// out at exactly two people — a 4-person buddy walk does not fit.
//
// This table COEXISTS with those columns rather than replacing them. A buddy
// post writes BOTH: a row here for every participant, and the legacy scalars
// populated with the first coauthor. A shipped client that knows nothing about
// buddy walks then renders a 4-person walk as an ordinary 2-person collab —
// degraded, but coherent — and visiblePostAuthor's existing predicate keeps
// working unchanged for every post that has no rows here.
export const postCoauthors = pgTable(
  "post_coauthors",
  {
    postId: uuid("post_id").notNull(),
    userId: text("user_id").notNull(),
    status: text().default("pending").notNull(),
    workoutId: varchar("workout_id", { length: 255 }),
    buddySessionId: varchar("buddy_session_id", { length: 32 }),
    // THIS participant's own photo on the shared post.
    //
    // A buddy walk is one walk, so it gets one post — but everyone on it was
    // there, and everyone took a picture. Rather than have the second person
    // open a second post for the same walk (which is what they did, because
    // "already posted" was answered from a device-local registry that cannot
    // see a friend's phone), they add their photo here and it becomes another
    // slide on the card that already exists.
    //
    // Null on every pre-existing row and on every participant who hasn't added
    // one, which are the same thing as far as any reader is concerned.
    mediaUrl: text("media_url"),
    // The FRONT & BACK twin of this participant's slide — the same swapped
    // composition `posts.dual_media_url` holds for the author's photo, and
    // null for everyone who shot a single. See that column for why two
    // finished pictures rather than two raw frames.
    dualMediaUrl: text("dual_media_url"),
    dualInsetCorner: text("dual_inset_corner"),
    photoAddedAt: timestamp("photo_added_at", {
      withTimezone: true,
      mode: "string",
    }),
    // THIS participant's caption for THEIR slide. A buddy post is one card
    // with everyone's picture on it, and a caption that belongs to the
    // author sits wrong under a friend's photo — so each slide carries its
    // own, Instagram-style, and the card shows whichever slide is showing.
    // Nullable: every pre-existing slide, and every slide added silently.
    caption: text("caption"),
    // THIS participant's reach consent, the multi-person mirror of
    // posts.coauthor_on_feed. NULL = TRUE (every pre-existing row), so the
    // column can only ever withhold reach that was previously granted, never
    // grant new reach.
    onFeed: boolean("on_feed"),
    // THIS participant's grid choice, the multi-person mirror of
    // posts.coauthor_on_profile — "keep this walk on MY Posts grid".
    //
    // Needed as its own column for the same reason on_feed was: the scalar
    // lives on the POST, so on a crew of five it can only ever record ONE
    // person's answer, and the other four had no way to say yes. NULL = "follow
    // my tagged_posts_on_profile setting", which is what every pre-existing row
    // means; an explicit value pins this one walk either way.
    onProfile: boolean("on_profile"),
    // THIS participant's per-post route consent, overriding their global
    // `share_route_maps` for this one card. Tri-state on purpose and in this
    // order: NULL = "follow my setting", which is what every existing crew
    // photo does — so the global switch keeps covering posts made before the
    // override existed. An explicit value pins one walk either way, which is
    // the actual ask ("share the park loop, never the one that starts at my
    // front door"). Read through crewRouteConsentSql; the poster's own
    // include_route still covers the whole card above it.
    includeRoute: boolean("include_route"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    respondedAt: timestamp("responded_at", {
      withTimezone: true,
      mode: "string",
    }),
    // Claim stamp for the hour-later "put your photo on it too" nudge, so the
    // cron sends it at most once per participant per post.
    //
    // NOT `DEFAULT now()`: on an existing table that stores the default once as
    // a missing-value, so every pre-existing row would read back the same
    // DDL-time timestamp — and a cron gating on "older than an hour" would then
    // stay silent for an hour and fire on the entire backlog in one tick
    // (backend.md). Nullable with no default: NULL means un-nudged, and the
    // cron's own window (sessions that ended in the last few hours) is what
    // keeps the backlog out.
    photoNudgeSentAt: timestamp("photo_nudge_sent_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    index("idx_post_coauthors_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.status.asc().nullsLast(),
    ),
    // The buddy history screen looks posts up BY session ("what did we take a
    // picture of on that walk"), which is the one direction this table had no
    // index for — the FK alone doesn't create one. Deliberately NOT partial on
    // `IS NOT NULL`: the lookup's predicate is `= ANY($1)`, and a partial index
    // is only usable when the planner can prove the query implies its
    // predicate, which is not worth betting a seq scan on for the handful of
    // pages this saves.
    index("idx_post_coauthors_buddy_session").using(
      "btree",
      table.buddySessionId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "post_coauthors_post_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "post_coauthors_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.workoutId],
      foreignColumns: [workouts.workoutId],
      name: "post_coauthors_workout_id_fkey",
    }).onDelete("set null"),
    foreignKey({
      columns: [table.buddySessionId],
      foreignColumns: [buddySessions.id],
      name: "post_coauthors_buddy_session_id_fkey",
    }).onDelete("set null"),
    primaryKey({
      columns: [table.postId, table.userId],
      name: "post_coauthors_pkey",
    }),
    check(
      "post_coauthors_status_check",
      sql`status = ANY (ARRAY['pending'::text, 'accepted'::text, 'declined'::text])`,
    ),
  ],
);

/**
 * A standing buddy walk — "us, 6pm, weekdays".
 *
 * The point of the feature is a habit, and until now every occurrence meant
 * rebuilding the lobby and re-inviting from scratch. This is the template; the
 * cron spawns a real `buddy_sessions` row from it shortly before each due time
 * and everything downstream (the scheduled-start promotion, the heads-up push,
 * the lobby) is the existing machinery unchanged.
 *
 * Time is stored as LOCAL wall-clock minutes plus an IANA zone, never as a
 * timestamp: "6pm on weekdays" has to survive DST, and a stored instant would
 * drift an hour twice a year. `minutes_of_day` rather than a `time` column
 * because the cron does arithmetic on it.
 */
export const buddyRecurringWalks = pgTable(
  "buddy_recurring_walks",
  {
    id: varchar({ length: 32 })
      .default(sql`replace((gen_random_uuid())::text, '-'::text, ''::text)`)
      .primaryKey()
      .notNull(),
    hostUserId: text("host_user_id").notNull(),
    mode: text().notNull(),
    goalValue: doublePrecision("goal_value"),
    activityType: varchar("activity_type", { length: 50 }).notNull(),
    // Who gets invited to every occurrence. Re-validated at spawn time against
    // friendship/block/enrollment/opt-out — a routine set up months ago must
    // not keep inviting someone who has since unfriended or opted out.
    inviteUserIds: text("invite_user_ids")
      .array()
      .default(sql`'{}'::text[]`)
      .notNull(),
    // 0=Sunday … 6=Saturday, matching Postgres EXTRACT(DOW).
    daysOfWeek: integer("days_of_week").array().notNull(),
    /** Local wall-clock minutes since midnight, 0…1439. */
    minutesOfDay: integer("minutes_of_day").notNull(),
    timezone: text().notNull(),
    isActive: boolean("is_active").default(true).notNull(),
    // The host's LOCAL date we last spawned for. Claimed before the spawn, so
    // overlapping containers on a deploy can't create the walk twice.
    lastSpawnedDate: date("last_spawned_date"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_buddy_recurring_active").using(
      "btree",
      table.isActive.asc().nullsLast(),
      table.hostUserId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.hostUserId],
      foreignColumns: [users.userId],
      name: "buddy_recurring_walks_host_user_id_fkey",
    }).onDelete("cascade"),
    check(
      "buddy_recurring_walks_mode_check",
      sql`mode = ANY (ARRAY['together'::text, 'coop_goal'::text, 'race_goal'::text, 'race_time'::text])`,
    ),
    check(
      "buddy_recurring_walks_minutes_check",
      sql`minutes_of_day >= 0 AND minutes_of_day <= 1439`,
    ),
  ],
);

/**
 * Catalog of weekly challenges. One THEME is served globally per ISO week
 * (deterministic by week index, so friends share the week's event), but the
 * TARGET is scaled per user from their own trailing four weeks — a flat global
 * number is either trivial for a high-volume runner or impossible for a new
 * one.
 *
 * `icon` must exist in SF Symbols 5: the app's deployment target is iOS 17 and
 * a newer symbol renders as a blank box rather than falling back, which a
 * build against a newer SDK will not catch.
 *
 * Seeded post-boot by `seedWeeklyChallenges()` rather than in a migration, so
 * copy edits and new rows never need one.
 */
export const weeklyChallenges = pgTable(
  "weekly_challenges",
  {
    challengeKey: text("challenge_key").primaryKey().notNull(),
    title: text().notNull(),
    // Supports {target} and {unit} substitution.
    descriptionTemplate: text("description_template").notNull(),
    icon: text().notNull(),
    gradientStart: text("gradient_start").notNull(),
    gradientEnd: text("gradient_end").notNull(),
    metric: text().notNull(),
    unit: text().notNull(),
    // Floor, and the target for anyone without enough history to scale from.
    baseTarget: doublePrecision("base_target").notNull(),
    scaleMultiplier: doublePrecision("scale_multiplier").default(1.1).notNull(),
    // Clamp band, expressed as multiples of base_target, so one freak week
    // can't set an impossible target and a very high-volume user isn't handed
    // something absurd.
    scaleMinMultiplier: doublePrecision("scale_min_multiplier")
      .default(1)
      .notNull(),
    scaleMaxMultiplier: doublePrecision("scale_max_multiplier")
      .default(2.5)
      .notNull(),
    targetCeiling: doublePrecision("target_ceiling").notNull(),
    // Rounding step, so the number stays legible (0.5 mi, 1000 steps, 1 day).
    targetStep: doublePrecision("target_step").default(1).notNull(),
    active: boolean().default(true).notNull(),
    rotationIndex: integer("rotation_index").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    unique("weekly_challenges_rotation_index_key").on(table.rotationIndex),
  ],
);

/**
 * Which weekly challenge a user was SERVED, and — load-bearing — the target
 * they were set.
 *
 * The target is FROZEN here on first serve (first-write-wins, same reason
 * `user_daily_challenges` stamps the day's pick). Every read afterwards uses
 * this value and never re-derives it. Without the freeze the target chases the
 * runner as their trailing average moves, a change to the scaling formula
 * silently rewrites history, and someone can be told "completed" on Monday and
 * "not completed" on Thursday.
 *
 * Written on the user's own read and by the Monday cron — never from a friend's
 * read, which resolves someone else's week.
 */
export const userWeeklyChallenges = pgTable(
  "user_weekly_challenges",
  {
    userId: text("user_id").notNull(),
    // Monday of the user's local week.
    weekStart: date("week_start", { mode: "string" }).notNull(),
    challengeKey: text("challenge_key").notNull(),
    target: doublePrecision().notNull(),
    // What the target was scaled from, for the "based on your last 4 weeks"
    // explainer. Null when the user had no history and got base_target.
    baseline: doublePrecision(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "user_weekly_challenges_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.challengeKey],
      foreignColumns: [weeklyChallenges.challengeKey],
      name: "user_weekly_challenges_challenge_key_fkey",
    }),
    primaryKey({
      columns: [table.userId, table.weekStart],
      name: "user_weekly_challenges_pkey",
    }),
  ],
);

/**
 * A completed week. Separate from the daily tables because those hardcode
 * one-per-day in their PK/UNIQUE — a weekly row keyed on a Monday would collide
 * with that Monday's daily row.
 */
export const userWeeklyChallengeCompletions = pgTable(
  "user_weekly_challenge_completions",
  {
    id: bigserial({ mode: "bigint" }).primaryKey().notNull(),
    userId: text("user_id").notNull(),
    weekStart: date("week_start", { mode: "string" }).notNull(),
    challengeKey: text("challenge_key").notNull(),
    // Snapshotted so history reads never depend on the served row surviving.
    target: doublePrecision().notNull(),
    finalValue: doublePrecision("final_value").notNull(),
    completedAt: timestamp("completed_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_uwcc_user_week").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.weekStart.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "user_weekly_challenge_completions_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.challengeKey],
      foreignColumns: [weeklyChallenges.challengeKey],
      name: "user_weekly_challenge_completions_challenge_key_fkey",
    }),
    unique("user_weekly_challenge_completions_user_id_week_start_key").on(
      table.userId,
      table.weekStart,
    ),
  ],
);

/**
 * Claim-then-send log for the weekly pushes, one row per (user, week, kind).
 *
 * A separate table rather than a nullable timestamp column on
 * `user_weekly_challenges` on purpose: `ADD COLUMN ts timestamptz DEFAULT now()`
 * stores one DDL-time missing-value for every pre-existing row, so a cron
 * gating on "not yet sent" would stay silent and then fire on the whole
 * backlog at once.
 */
export const weeklyChallengePushLog = pgTable(
  "weekly_challenge_push_log",
  {
    userId: text("user_id").notNull(),
    weekStart: date("week_start", { mode: "string" }).notNull(),
    // 'new' | 'nudge'
    kind: text().notNull(),
    sentAt: timestamp("sent_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "weekly_challenge_push_log_user_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.userId, table.weekStart, table.kind],
      name: "weekly_challenge_push_log_pkey",
    }),
  ],
);

/**
 * A named, permanent collection of the owner's own posts — Instagram's Story
 * Highlights, applied to the thing this app actually accumulates: walks.
 *
 * The point is that a story is the only content here with an expiry, and the
 * expiry is the reason people don't bother making one. `story_expires_at`
 * retires a story from the RAIL; it never deletes the row, and a story-only
 * post already survives on its author's profile in the "not on your feed"
 * strip. A highlight is therefore nothing more than a name and an ordered list
 * of post ids the owner already has — no copies, no second media path, and no
 * new privacy surface: every read re-resolves the member posts through the
 * ordinary post-visibility rules, so a post that later goes private or gets
 * deleted simply leaves the highlight for everyone but its owner.
 *
 * A highlight holds posts the owner AUTHORED and posts they are an accepted
 * coauthor on — a buddy walk is one shared card, so a walk the owner took is
 * routinely somebody else's post, and gating on authorship alone made the
 * walks people most want to keep the only ones they could not. Nothing about
 * that widens what a viewer may see: membership is only ever a pointer, and
 * every read re-derives the AUTHOR's visibility, the collab's liveness and
 * blocks in either direction, so a post whose author restricts it (or a
 * collab that ends) leaves every highlight it was in.
 */
export const postHighlights = pgTable(
  "post_highlights",
  {
    highlightId: uuid("highlight_id").defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    title: text().notNull(),
    // Which member post's photo is the circle on the profile rail. Nullable and
    // SET NULL on delete: a cover whose post is gone falls back to the first
    // member at read time rather than leaving a broken tile.
    coverPostId: uuid("cover_post_id"),
    // An uploaded cover image (/uploads/posts/...), chosen from the camera
    // roll instead of from the member posts. Wins over cover_post_id at read
    // time; NULL means "use a member's photo", which is the shipped behaviour
    // and what every highlight created before this column has.
    coverImageUrl: text("cover_image_url"),
    // Owner-chosen order of the rail itself. Ties break on created_at so a
    // batch created with the same index still has a stable order.
    sortIndex: integer("sort_index").default(0).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_post_highlights_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.sortIndex.asc().nullsLast(),
      table.createdAt.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "post_highlights_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.coverPostId],
      foreignColumns: [posts.postId],
      name: "post_highlights_cover_post_id_fkey",
    }).onDelete("set null"),
    check(
      "post_highlights_title_check",
      sql`char_length(title) BETWEEN 1 AND 30`,
    ),
  ],
);

/**
 * Ordered membership of a highlight. Cascades from both sides.
 *
 * A member is a post AND WHICH FACE OF IT (`slide_key`), because a buddy
 * walk's post is one card carrying several people's pictures plus the route,
 * and "keep this walk" usually means one of those, not all of them. Keying on
 * the post alone let a highlight hold a walk exactly once and always play the
 * author's photo.
 */
export const postHighlightItems = pgTable(
  "post_highlight_items",
  {
    highlightId: uuid("highlight_id").notNull(),
    postId: uuid("post_id").notNull(),
    /**
     * Which face of the post this member is:
     *   ''      the whole post, i.e. its own lead photo. The DEFAULT, so every
     *           row written before this column — and by every shipped client,
     *           which sends only post ids — means exactly what it meant then.
     *   'map'   the walk's route face.
     *   <uid>   that person's photo slide: the author's own id for the lead
     *           photo, a credited participant's id for theirs.
     * Part of the primary key, which is why it is NOT NULL with a constant
     * default rather than nullable — a nullable key column cannot hold the
     * uniqueness this table depends on.
     */
    slideKey: text("slide_key").default("").notNull(),
    sortIndex: integer("sort_index").default(0).notNull(),
    addedAt: timestamp("added_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_post_highlight_items_order").using(
      "btree",
      table.highlightId.asc().nullsLast(),
      table.sortIndex.asc().nullsLast(),
      table.addedAt.asc().nullsLast(),
    ),
    // "Which highlights is this post in?" — asked when a post is deleted from
    // the grid and when the composer offers "add to a highlight".
    index("idx_post_highlight_items_post").using(
      "btree",
      table.postId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.highlightId],
      foreignColumns: [postHighlights.highlightId],
      name: "post_highlight_items_highlight_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "post_highlight_items_post_id_fkey",
    }).onDelete("cascade"),
    primaryKey({
      columns: [table.highlightId, table.postId, table.slideKey],
      name: "post_highlight_items_pkey",
    }),
  ],
);

/**
 * Manual resolution for a referral that names nobody we can find.
 *
 * Attribution is the free-text name a user types at onboarding, so plenty of
 * it never resolves: a real name instead of a handle, a typo, a nickname. An
 * admin who KNOWS who was meant records it here rather than rewriting what
 * the user typed — `users.referral_detail` stays exactly as entered, which
 * keeps the mapping reversible and the original answer auditable.
 *
 * `alias` is the normalised handle the graph already computes (trimmed,
 * case-folded, leading "@" stripped), so a lookup is a plain equality join.
 */
export const referralAliases = pgTable(
  "referral_aliases",
  {
    alias: text().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    // Who made the call, for when the number is questioned later.
    createdBy: text("created_by"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "referral_aliases_user_id_fkey",
    }).onDelete("cascade"),
    index("idx_referral_aliases_user").on(table.userId),
  ],
);

// Coalescing claim for widget-refresh silent pushes (widgetRefreshService):
// one row per user, `last_sent_at` is when the last one went out. A NEW table,
// so no pre-existing rows can read back a DDL-time default — and the column
// has none anyway: it is only ever written by the claim itself.
export const widgetRefreshPushes = pgTable(
  "widget_refresh_pushes",
  {
    userId: text("user_id").primaryKey().notNull(),
    lastSentAt: timestamp("last_sent_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
    lastReason: text("last_reason"),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "widget_refresh_pushes_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// One row per completed one-shot maintenance job (post-listen backfills whose
// "done" can't be read off an index the way backfillLongestStreaks does).
// Written ONLY when a run finishes, so an interrupted run simply runs again;
// the jobs themselves are idempotent. A new version of a job takes a new
// name (e.g. `badge_retro_v2` once the evaluator sees more history, `holiday_medals_v2` once the holiday catalog grows).
export const maintenanceRuns = pgTable("maintenance_runs", {
  name: text().primaryKey().notNull(),
  completedAt: timestamp("completed_at", {
    withTimezone: true,
    mode: "string",
  }).notNull(),
  detail: jsonb(),
});

// Flamey's Closet saved outfits: up to 5 named looks per user, in the order
// the user keeps them (`position`, 0-based). `look` has exactly the shape of
// `users.flamey_look` and the same rules — validated for ownership at WRITE
// and re-validated at READ (a revoked medal drops its item, row untouched).
// The list is REPLACED wholesale by PUT /users/:id/flamey-outfits, keeping an
// entry's id + created_at when the client sends its id back.
/**
 * One row per real change to a user's Flamey outfit (`kind = 'look'`) or name
 * (`'name'`), written by `saveFlameyLook` / `saveFlameyName`. Read only as a
 * count per year (Year in Miles). Cascades with the account.
 */
export const flameyChangeLog = pgTable(
  "flamey_change_log",
  {
    id: bigserial({ mode: "bigint" }).primaryKey().notNull(),
    userId: text("user_id")
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    kind: text().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_flamey_change_log_user_created").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
  ],
).enableRLS();

// One row per (user, year) the "Your Year in Miles is here" push was sent
// for: the cron runs hourly through the first week of January to catch every
// timezone, and this is what makes it ring exactly once.
export const yearInMilesPushLog = pgTable(
  "year_in_miles_push_log",
  {
    userId: text("user_id")
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    year: integer().notNull(),
    sentAt: timestamp("sent_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.year],
      name: "year_in_miles_push_log_pkey",
    }),
  ],
).enableRLS();

export const flameyOutfits = pgTable(
  "flamey_outfits",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    position: integer().notNull(),
    name: text().notNull(),
    look: jsonb().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_flamey_outfits_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.position.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "flamey_outfits_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// Desk display keys (the LED "Mile A Day counter"). A key lets ONE device read
// GET /display/feed as ONE user: community aggregates + that user's own mile,
// streak and nudges/hypes. Only the SHA-256 of the key is stored; the key
// itself is shown once at creation. Created/revoked by admins only.
export const displayKeys = pgTable(
  "display_keys",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    keyHash: varchar("key_hash", { length: 64 }).notNull(),
    keyPrefix: varchar("key_prefix", { length: 16 }).notNull(),
    label: text().default("").notNull(),
    createdBy: text("created_by"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    lastUsedAt: timestamp("last_used_at", {
      withTimezone: true,
      mode: "string",
    }),
    revokedAt: timestamp("revoked_at", { withTimezone: true, mode: "string" }),
    // What the box reports with each poll (X-Desk-State): the style and
    // mascot on its screen, awake or asleep, its sleep hours. Lets the phone
    // remote show the box as it really is, buttons and all.
    state: jsonb(),
    stateAt: timestamp("state_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    unique("display_keys_key_hash_key").on(table.keyHash),
    index("idx_display_keys_user").using(
      "btree",
      table.userId.asc().nullsLast(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "display_keys_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

/// Short desk-to-desk messages: an admin types one in Admin -> Displays and it
/// scrolls across that user's desk display. Only the recipient's own display
/// key ever reads it, and it expires after a day.
export const displayMessages = pgTable(
  "display_messages",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    toUserId: text("to_user_id").notNull(),
    fromUserId: text("from_user_id"),
    body: varchar({ length: 80 }).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    expiresAt: timestamp("expires_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
  },
  (table) => [
    index("idx_display_messages_to").using(
      "btree",
      table.toUserId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.toUserId],
      foreignColumns: [users.userId],
      name: "display_messages_to_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.fromUserId],
      foreignColumns: [users.userId],
      name: "display_messages_from_user_id_fkey",
    }).onDelete("set null"),
  ],
);

// The desk remote (Admin -> My desk on a phone): which style and mascot the
// owner's board(s) should show. `rev` goes up on every change so a board
// applies a change once and its own button presses aren't overridden.
export const deskSettings = pgTable(
  "desk_settings",
  {
    userId: text("user_id").primaryKey().notNull(),
    style: smallint(),
    mascot: smallint(),
    rev: integer().default(0).notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "desk_settings_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// "Play this on my desk" taps from the remote. A board plays each id once;
// rows older than a few minutes are ignored (and cleaned up on write).
export const deskCommands = pgTable(
  "desk_commands",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    // Which box (display key) it was for; the remote works per box.
    keyId: uuid("key_id"),
    kind: varchar({ length: 24 }).notNull(),
    // What changed, for the box's activity log ("ARCADE / FLAMEY").
    detail: varchar({ length: 60 }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_desk_commands_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    index("idx_desk_commands_key").using(
      "btree",
      table.keyId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "desk_commands_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.keyId],
      foreignColumns: [displayKeys.id],
      name: "desk_commands_key_id_fkey",
    }).onDelete("cascade"),
  ],
);

// Doodles drawn on the phone remote and sent to another desk: just pixels
// (64x32, one palette code 0-7 per pixel), shown once, gone after 24 h.
export const deskDoodles = pgTable(
  "desk_doodles",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    toUserId: text("to_user_id").notNull(),
    fromUserId: text("from_user_id").notNull(),
    pixels: varchar({ length: 2048 }).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    expiresAt: timestamp("expires_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
  },
  (table) => [
    index("idx_desk_doodles_to").using(
      "btree",
      table.toUserId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.toUserId],
      foreignColumns: [users.userId],
      name: "desk_doodles_to_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.fromUserId],
      foreignColumns: [users.userId],
      name: "desk_doodles_from_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// The phone remote's choice of style / mascot for ONE box (display key):
// Rob's and Dave's desks are set separately. `rev` goes up on every change
// so the box applies each change once and its buttons still work.
export const deskBoxSettings = pgTable(
  "desk_box_settings",
  {
    keyId: uuid("key_id").primaryKey().notNull(),
    style: smallint(),
    mascot: smallint(),
    rev: integer().default(0).notNull(),
    // Sleep hours from the remote (minutes after midnight, the box owner's
    // local time); null = the box's own settings.toml. never_sleep wins.
    sleepStart: smallint("sleep_start"),
    sleepEnd: smallint("sleep_end"),
    neverSleep: boolean("never_sleep").default(false).notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.keyId],
      foreignColumns: [displayKeys.id],
      name: "desk_box_settings_key_id_fkey",
    }).onDelete("cascade"),
  ],
);

/**
 * A user's shoes, for per-pair mileage. PRIVATE to the owner: nothing here is
 * read by a feed, profile, friend or post query, and every route is
 * `requireSelfAccess` — a shoe is gear, not something friends are shown.
 * Entered by hand (brand, model as `name`, optional colorway and photo), the
 * way Strava's gear works.
 */
export const shoes = pgTable(
  "shoes",
  {
    shoeId: uuid("shoe_id").defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    name: text().notNull(),
    brand: text(),
    colorway: text(),
    // /uploads/shoes/<file>, written only by the image upload endpoint.
    imageUrl: text("image_url"),
    // Miles the pair already had before it was tracked here.
    startingMiles: doublePrecision("starting_miles").default(0).notNull(),
    // Optional "replace at" mileage; NULL = no target.
    replaceAtMiles: doublePrecision("replace_at_miles"),
    // LEGACY (0087): one default for every activity. Superseded by
    // `shoe_defaults` (0092), which backfilled from these; neither column is
    // read or written any more. Left in place rather than dropped.
    isDefault: boolean("is_default").default(false).notNull(),
    defaultSince: timestamp("default_since", {
      withTimezone: true,
      mode: "string",
    }),
    retiredAt: timestamp("retired_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_shoes_user").on(table.userId),
    uniqueIndex("shoes_one_default_per_user")
      .on(table.userId)
      .where(sql`is_default`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "shoes_user_id_fkey",
    }).onDelete("cascade"),
    check("shoes_name_check", sql`char_length(name) BETWEEN 1 AND 120`),
  ],
);

/**
 * The pair new workouts get, per ACTIVITY ('walking' | 'running') — the
 * same pair need not go on both (running shoes stay off walks). No row = no
 * default for that activity: the sync stamps nothing.
 *
 * `since` is when that pair became the default FOR THAT ACTIVITY: the sync
 * only stamps workouts that ended after it, so choosing a default never
 * rewrites history. Changing the walking default leaves the running row's
 * `since` alone.
 */
export const shoeDefaults = pgTable(
  "shoe_defaults",
  {
    userId: text("user_id").notNull(),
    activity: text().notNull(),
    shoeId: uuid("shoe_id").notNull(),
    since: timestamp({ withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.activity],
      name: "shoe_defaults_pkey",
    }),
    index("idx_shoe_defaults_shoe").on(table.shoeId),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "shoe_defaults_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.shoeId],
      foreignColumns: [shoes.shoeId],
      name: "shoe_defaults_shoe_id_fkey",
    }).onDelete("cascade"),
    check(
      "shoe_defaults_activity_check",
      sql`activity IN ('walking', 'running')`,
    ),
  ],
);

/**
 * Which shoe a workout was done in. Keyed by (user, workout) and with NO
 * foreign key to `workouts`, on purpose: the app lets you pick the pair on
 * the recap, i.e. before HealthKit has handed the workout to the sync, and a
 * per-user key means nobody can pre-claim someone else's workout id (they
 * are visible in feed payloads). Mileage joins back on BOTH columns.
 *
 * `shoe_id` NULL is an explicit "no shoe" — it stops the sync re-stamping the
 * default on that workout, and it is what a deleted shoe leaves behind.
 */
export const workoutShoes = pgTable(
  "workout_shoes",
  {
    userId: text("user_id").notNull(),
    workoutId: varchar("workout_id", { length: 255 }).notNull(),
    shoeId: uuid("shoe_id"),
    // 'default' (stamped by the sync) or 'user' (picked in the app).
    assignedBy: text("assigned_by").notNull(),
    assignedAt: timestamp("assigned_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.workoutId],
      name: "workout_shoes_pkey",
    }),
    index("idx_workout_shoes_shoe")
      .on(table.shoeId)
      .where(sql`shoe_id IS NOT NULL`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "workout_shoes_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.shoeId],
      foreignColumns: [shoes.shoeId],
      name: "workout_shoes_shoe_id_fkey",
    }).onDelete("set null"),
    check(
      "workout_shoes_assigned_by_check",
      sql`assigned_by IN ('default', 'user')`,
    ),
  ],
);

// "I'd buy a desk box" signups from mileaday.run/desk. Founders read them in
// Admin; nothing else ever does. Email stored normalized; UNIQUE so a repeat
// signup just updates the answers (and the endpoint can't probe the list).
export const deskInterest = pgTable(
  "desk_interest",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    name: varchar({ length: 60 }).notNull(),
    email: varchar({ length: 254 }).notNull(),
    price: varchar({ length: 8 }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [unique("desk_interest_email_unique").on(table.email)],
);

// Web push for the desk remote (the admin PWA on a founder's phone). One row
// per browser subscription, always the subscriber's own; `kinds` = which
// desk notifications that phone wants.
export const deskPushSubscriptions = pgTable(
  "desk_push_subscriptions",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    endpoint: varchar({ length: 1024 }).notNull(),
    p256dh: varchar({ length: 128 }).notNull(),
    auth: varchar({ length: 64 }).notNull(),
    kinds: text().array().notNull(),
    failures: integer().default(0).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    lastOkAt: timestamp("last_ok_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    unique("desk_push_subscriptions_endpoint_unique").on(table.endpoint),
    index("idx_desk_push_user").using("btree", table.userId.asc().nullsLast()),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "desk_push_subscriptions_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// What the desk push job last saw (user count, newest review, who led...),
// so each event is sent once.
export const deskPushState = pgTable("desk_push_state", {
  key: varchar({ length: 128 }).primaryKey().notNull(),
  value: text().notNull(),
  updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
});

// Desk notifications whose event has no table of its own (App Store reviews,
// record days, the Versus lead, a desk going offline), one row per person it
// was for, so the remote's Activity log shows every push. Pruned after 30 days.
export const deskPushLog = pgTable(
  "desk_push_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    kind: varchar({ length: 32 }).notNull(),
    text: varchar({ length: 300 }).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_desk_push_log_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.createdAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "desk_push_log_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

// Laundry on the desk (services/laundryService.ts): a smart plug under the
// washer or dryer, with its own key (only the SHA-256 kept, like display
// keys). `state` is the engine's memory: the current load and what it has
// learned about this machine's loads. One live plug per person per machine.
export const laundryPlugs = pgTable(
  "laundry_plugs",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    machine: varchar({ length: 16 }).notNull(),
    keyHash: varchar("key_hash", { length: 64 }).notNull(),
    keyPrefix: varchar("key_prefix", { length: 16 }).notNull(),
    state: jsonb(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    lastSeenAt: timestamp("last_seen_at", { withTimezone: true, mode: "string" }),
    revokedAt: timestamp("revoked_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    unique("laundry_plugs_key_hash_key").on(table.keyHash),
    index("idx_laundry_plugs_user").using("btree", table.userId.asc().nullsLast()),
    uniqueIndex("laundry_plugs_one_live")
      .using("btree", table.userId.asc().nullsLast(), table.machine.asc().nullsLast())
      .where(sql`(revoked_at IS NULL)`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "laundry_plugs_user_id_fkey",
    }).onDelete("cascade"),
    check("laundry_plugs_machine_check", sql`machine IN ('washer', 'dryer')`),
  ],
);

// Finished loads (for the remote's history and tuning the engine from real
// power traces). Pruned after 60 days.
export const laundryLoads = pgTable(
  "laundry_loads",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    plugId: uuid("plug_id").notNull(),
    machine: varchar({ length: 16 }).notNull(),
    startedAt: timestamp("started_at", { withTimezone: true, mode: "string" }).notNull(),
    endedAt: timestamp("ended_at", { withTimezone: true, mode: "string" }).notNull(),
    seconds: integer().notNull(),
    trace: text().default("").notNull(),
  },
  (table) => [
    index("idx_laundry_loads_user").using(
      "btree",
      table.userId.asc().nullsLast(),
      table.endedAt.desc().nullsFirst(),
    ),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "laundry_loads_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.plugId],
      foreignColumns: [laundryPlugs.id],
      name: "laundry_loads_plug_id_fkey",
    }).onDelete("cascade"),
  ],
);

/**
 * MCP database connector (src/mcp). Six tables, all ROW LEVEL SECURITY with no
 * policies: the connector's own database roles (pg_read_all_data, plus row
 * grants for the write role) do NOT bypass RLS, so through the connector these
 * tables read as empty and refuse every write. Only the app's own role (the
 * owner) touches them. That is what stops a connector session from reading
 * token hashes, planting a token, or erasing its audit trail.
 */

/// OAuth clients Claude registered with itself (dynamic client registration).
/// Registration is open by spec; a client is powerless without a sign-in.
export const mcpOauthClients = pgTable("mcp_oauth_clients", {
  clientId: text("client_id").primaryKey().notNull(),
  metadata: jsonb().notNull(),
  createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
}).enableRLS();

/// One /authorize in flight (10 minutes). `browser_key_hash` binds it to the
/// browser that opened it, so a sign-in link sent to someone else is useless.
export const mcpOauthRequests = pgTable("mcp_oauth_requests", {
  id: text().primaryKey().notNull(),
  browserKeyHash: text("browser_key_hash").notNull(),
  clientId: text("client_id").notNull(),
  redirectUri: text("redirect_uri").notNull(),
  codeChallenge: text("code_challenge").notNull(),
  state: text(),
  scope: text().notNull(),
  resource: text().notNull(),
  nonce: text().notNull(),
  expiresAt: timestamp("expires_at", {
    withTimezone: true,
    mode: "string",
  }).notNull(),
}).enableRLS();

/// Authorization codes: hashed, single use, two minutes.
export const mcpOauthCodes = pgTable("mcp_oauth_codes", {
  codeHash: text("code_hash").primaryKey().notNull(),
  clientId: text("client_id").notNull(),
  userId: text("user_id").notNull(),
  redirectUri: text("redirect_uri").notNull(),
  codeChallenge: text("code_challenge").notNull(),
  scope: text().notNull(),
  resource: text().notNull(),
  expiresAt: timestamp("expires_at", {
    withTimezone: true,
    mode: "string",
  }).notNull(),
}).enableRLS();

/// One completed sign-in. Every token hangs off a grant; revoking the grant
/// (or it reaching expires_at, 30 days after sign-in) kills all of them.
export const mcpOauthGrants = pgTable(
  "mcp_oauth_grants",
  {
    grantId: uuid("grant_id").defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    clientId: text("client_id").notNull(),
    scope: text().notNull(),
    resource: text().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    expiresAt: timestamp("expires_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
    revokedAt: timestamp("revoked_at", { withTimezone: true, mode: "string" }),
    lastUsedAt: timestamp("last_used_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "mcp_oauth_grants_user_id_fkey",
    }).onDelete("cascade"),
  ],
).enableRLS();

/// Access (1 hour) and refresh tokens, stored as SHA-256 only.
export const mcpOauthTokens = pgTable(
  "mcp_oauth_tokens",
  {
    tokenHash: text("token_hash").primaryKey().notNull(),
    grantId: uuid("grant_id").notNull(),
    kind: text().notNull(),
    expiresAt: timestamp("expires_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
    // Refresh tokens rotate: set when this one was exchanged. Presenting it
    // again after a short grace period revokes the whole grant.
    usedAt: timestamp("used_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_mcp_oauth_tokens_grant").on(table.grantId),
    foreignKey({
      columns: [table.grantId],
      foreignColumns: [mcpOauthGrants.grantId],
      name: "mcp_oauth_tokens_grant_id_fkey",
    }).onDelete("cascade"),
    check("mcp_oauth_tokens_kind_check", sql`kind IN ('access', 'refresh')`),
  ],
).enableRLS();

/// Every statement the connector runs, written by the app's role BEFORE the
/// statement runs (no audit row, no statement) and finished after — plus
/// sign-ins, refusals and token alarms (`tool` = sign_in, sign_in_denied, …).
export const mcpAuditLog = pgTable(
  "mcp_audit_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    // No foreign key: the record outlives the account.
    userId: text("user_id"),
    grantId: uuid("grant_id"),
    tool: text().notNull(),
    statement: text().notNull(),
    commitRequested: boolean("commit_requested").default(false).notNull(),
    // Rows the statement returned (query) or changed (execute).
    rowCount: integer("row_count"),
    // execute only: what changed, per table, as counted by Postgres.
    changes: jsonb(),
    committed: boolean().default(false).notNull(),
    durationMs: integer("duration_ms"),
    error: text(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    finishedAt: timestamp("finished_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [index("idx_mcp_audit_log_created").on(table.createdAt.desc())],
).enableRLS();

// ─── Coach MCP (Run Plans for Claude, src/coachMcp) ─────────────────────
// Same shape as the mcp_* tables above, but a separate authorization server:
// its own issuer (https://mileaday.run), resource (…/mcp) and rows, so a
// coach token can never open the DB connector and vice versa. RLS on with no
// policies, so the DB connector's roles read these as empty too.

/// Loopback OAuth clients (Claude Code) that registered with the coach.
export const coachMcpOauthClients = pgTable("coach_mcp_oauth_clients", {
  clientId: text("client_id").primaryKey().notNull(),
  metadata: jsonb().notNull(),
  createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
}).enableRLS();

/// One coach /authorize in flight (10 minutes), bound to its browser.
export const coachMcpOauthRequests = pgTable("coach_mcp_oauth_requests", {
  id: text().primaryKey().notNull(),
  browserKeyHash: text("browser_key_hash").notNull(),
  clientId: text("client_id").notNull(),
  redirectUri: text("redirect_uri").notNull(),
  codeChallenge: text("code_challenge").notNull(),
  state: text(),
  scope: text().notNull(),
  resource: text().notNull(),
  nonce: text().notNull(),
  expiresAt: timestamp("expires_at", { withTimezone: true, mode: "string" }).notNull(),
}).enableRLS();

/// Coach authorization codes: hashed, single use, two minutes.
export const coachMcpOauthCodes = pgTable("coach_mcp_oauth_codes", {
  codeHash: text("code_hash").primaryKey().notNull(),
  clientId: text("client_id").notNull(),
  userId: text("user_id").notNull(),
  redirectUri: text("redirect_uri").notNull(),
  codeChallenge: text("code_challenge").notNull(),
  scope: text().notNull(),
  resource: text().notNull(),
  expiresAt: timestamp("expires_at", { withTimezone: true, mode: "string" }).notNull(),
}).enableRLS();

/// One coach sign-in (30 days max). `last_used_at` = the last MCP request,
/// which the app shows as "Claude last used your plan".
export const coachMcpOauthGrants = pgTable(
  "coach_mcp_oauth_grants",
  {
    grantId: uuid("grant_id").defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    clientId: text("client_id").notNull(),
    scope: text().notNull(),
    resource: text().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    expiresAt: timestamp("expires_at", { withTimezone: true, mode: "string" }).notNull(),
    revokedAt: timestamp("revoked_at", { withTimezone: true, mode: "string" }),
    lastUsedAt: timestamp("last_used_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    index("idx_coach_mcp_oauth_grants_user").on(table.userId),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "coach_mcp_oauth_grants_user_id_fkey",
    }).onDelete("cascade"),
  ],
).enableRLS();

/// Coach access (1 hour) and rotating refresh tokens, SHA-256 only.
export const coachMcpOauthTokens = pgTable(
  "coach_mcp_oauth_tokens",
  {
    tokenHash: text("token_hash").primaryKey().notNull(),
    grantId: uuid("grant_id").notNull(),
    kind: text().notNull(),
    expiresAt: timestamp("expires_at", { withTimezone: true, mode: "string" }).notNull(),
    usedAt: timestamp("used_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_coach_mcp_oauth_tokens_grant").on(table.grantId),
    foreignKey({
      columns: [table.grantId],
      foreignColumns: [coachMcpOauthGrants.grantId],
      name: "coach_mcp_oauth_tokens_grant_id_fkey",
    }).onDelete("cascade"),
    check("coach_mcp_oauth_tokens_kind_check", sql`kind IN ('access', 'refresh')`),
  ],
).enableRLS();

/// Every coach tool call (tool, arguments, outcome) plus sign-ins, refusals
/// and token alarms (`outcome` = 'event').
export const coachMcpAuditLog = pgTable(
  "coach_mcp_audit_log",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    // No foreign key: the record outlives the account.
    userId: text("user_id"),
    grantId: uuid("grant_id"),
    tool: text().notNull(),
    args: jsonb(),
    outcome: text().notNull(),
    detail: text(),
    durationMs: integer("duration_ms"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_coach_mcp_audit_log_user_created").on(table.userId, table.createdAt.desc()),
  ],
).enableRLS();

// ─── Mile A Day+ ─────────────────────────────────────────────────────────
// The purchase ledger. One row per (Apple original transaction, MAD account):
// a subscription or the lifetime unlock, as last VERIFIED from a StoreKit 2
// signed transaction (client post or App Store Server Notification). Rows are
// never deleted — a refund stamps `revoked_at`, a lapse is just `expires_at`
// in the past. Entitlement is DERIVED at read (`plusActiveSql`), never stored.
export const plusPurchases = pgTable(
  "plus_purchases",
  {
    originalTransactionId: text("original_transaction_id").notNull(),
    userId: text("user_id").notNull(),
    productId: text("product_id").notNull(),
    // The latest transaction seen for this original (renewals move it).
    transactionId: text("transaction_id").notNull(),
    // 'subscription' | 'lifetime'
    kind: text().notNull(),
    // Apple's ownershipType: PURCHASED | FAMILY_SHARED
    ownership: text().notNull(),
    // Apple's environment: Production | Sandbox
    environment: text().notNull(),
    purchasedAt: timestamp("purchased_at", {
      withTimezone: true,
      mode: "string",
    }).notNull(),
    // NULL = never expires (lifetime).
    expiresAt: timestamp("expires_at", { withTimezone: true, mode: "string" }),
    revokedAt: timestamp("revoked_at", { withTimezone: true, mode: "string" }),
    inTrial: boolean("in_trial").default(false).notNull(),
    // From renewal info when a notification carried it; NULL = unknown.
    autoRenew: boolean("auto_renew"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.originalTransactionId, table.userId],
      name: "plus_purchases_pkey",
    }),
    index("idx_plus_purchases_user").on(table.userId),
  ],
);

// "Gift a year of Plus": one row per gift purchase (a consumable), carrying
// the shareable code. Redeeming stamps the redeemer and the window it grants;
// a refund of the purchase stamps `voided_at`, which ends that window too.
export const plusGifts = pgTable(
  "plus_gifts",
  {
    code: varchar({ length: 16 }).primaryKey().notNull(),
    purchaserId: text("purchaser_id").notNull(),
    transactionId: text("transaction_id").notNull(),
    productId: text("product_id").notNull(),
    environment: text().notNull(),
    months: integer().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    redeemedBy: text("redeemed_by"),
    redeemedAt: timestamp("redeemed_at", {
      withTimezone: true,
      mode: "string",
    }),
    grantStartsAt: timestamp("grant_starts_at", {
      withTimezone: true,
      mode: "string",
    }),
    grantEndsAt: timestamp("grant_ends_at", {
      withTimezone: true,
      mode: "string",
    }),
    voidedAt: timestamp("voided_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    unique("plus_gifts_transaction_unique").on(table.transactionId),
    index("idx_plus_gifts_purchaser").on(table.purchaserId),
    index("idx_plus_gifts_redeemed_by").on(table.redeemedBy),
  ],
);

// Sign in with Apple refresh token per account, kept only so account deletion
// can revoke it (appleSignInTokenService). Its own table, never `users`, so no
// user-row read can return it. AES-256-GCM, and RLS with no policy hides the
// table from the MCP read roles, like the mcp_* tables.
export const appleSignInTokens = pgTable("apple_sign_in_tokens", {
  userId: text("user_id")
    .primaryKey()
    .notNull()
    .references(() => users.userId, { onDelete: "cascade" }),
  encryptedRefreshToken: text("encrypted_refresh_token").notNull(),
  clientId: text("client_id").notNull(),
  updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
}).enableRLS();

// A shared target all users walk toward together (docs/specs/community-goals.md).
// Rows come from `seedCommunityGoals`; ids are permanent.
export const communityGoals = pgTable("community_goals", {
  goalId: text("goal_id").primaryKey().notNull(),
  title: text("title").notNull(),
  description: text("description").notNull(),
  targetMiles: numeric("target_miles").notNull(),
  startsOn: date("starts_on").notNull(),
  endsOn: date("ends_on").notNull(),
  checkpoints: jsonb("checkpoints")
    .notNull()
    .default(sql`'[]'::jsonb`),
  rewardTiers: jsonb("reward_tiers")
    .notNull()
    .default(sql`'[]'::jsonb`),
  rewardsGrantedAt: timestamp("rewards_granted_at", {
    withTimezone: true,
    mode: "string",
  }),
}).enableRLS();

// The public numbers, recomputed by cron so a read never scans every workout.
export const communityGoalTotals = pgTable("community_goal_totals", {
  goalId: text("goal_id")
    .primaryKey()
    .notNull()
    .references(() => communityGoals.goalId, { onDelete: "cascade" }),
  totalMiles: numeric("total_miles").notNull().default("0"),
  walkers: integer("walkers").notNull().default(0),
  updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
}).enableRLS();

// One row per push sent, so a cron overlap can never send it twice.
export const communityGoalPushLog = pgTable(
  "community_goal_push_log",
  {
    goalId: text("goal_id")
      .notNull()
      .references(() => communityGoals.goalId, { onDelete: "cascade" }),
    userId: text("user_id")
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    kind: text("kind").notNull(),
    sentAt: timestamp("sent_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.goalId, table.userId, table.kind],
      name: "community_goal_push_log_pkey",
    }),
  ],
).enableRLS();

// Special-event pushes (Champ 5K Day): one row per event, person and kind,
// claimed before sending so a re-run never pushes twice. Events are code
// constants (specialEventService.ts), so event_id has no foreign key.
export const specialEventPushLog = pgTable(
  "special_event_push_log",
  {
    eventId: text("event_id").notNull(),
    userId: text("user_id")
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    kind: text("kind").notNull(),
    sentAt: timestamp("sent_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.eventId, table.userId, table.kind],
      name: "special_event_push_log_pkey",
    }),
  ],
).enableRLS();

// Who referred whom. One referrer per person, chosen from real accounts. A
// referral counts only once `status` is 'qualified' (docs/specs/referrals.md).
export const referrals = pgTable(
  "referrals",
  {
    refereeId: text("referee_id")
      .primaryKey()
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    referrerId: text("referrer_id")
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    status: text("status").notNull().default("pending"),
    // 'picked' from real accounts, or 'typed' when matched from a name written
    // at sign-up. Typed links are older or from old app versions.
    origin: text("origin").notNull().default("picked"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    qualifiedAt: timestamp("qualified_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [
    index("idx_referrals_referrer").on(table.referrerId, table.status),
  ],
).enableRLS();

// Rewards a person has reached. `claimed_at` is set for the ones they collect.
export const referralRewards = pgTable(
  "referral_rewards",
  {
    userId: text("user_id")
      .notNull()
      .references(() => users.userId, { onDelete: "cascade" }),
    rewardCount: integer("reward_count").notNull(),
    earnedAt: timestamp("earned_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    claimedAt: timestamp("claimed_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    primaryKey({
      columns: [table.userId, table.rewardCount],
      name: "referral_rewards_pkey",
    }),
  ],
).enableRLS();

// App Store Connect offer codes waiting to be handed out. Loaded by
// `scripts/load-offer-codes.mjs`. Never served to anyone but their owner.
export const referralOfferCodes = pgTable(
  "referral_offer_codes",
  {
    code: text("code").primaryKey().notNull(),
    assignedTo: text("assigned_to").references(() => users.userId, {
      onDelete: "set null",
    }),
    assignedAt: timestamp("assigned_at", {
      withTimezone: true,
      mode: "string",
    }),
  },
  (table) => [index("idx_referral_offer_codes_owner").on(table.assignedTo)],
).enableRLS();

// Tokens of deleted accounts, waiting on Apple. No user id: the account is gone
// and a row is removed as soon as Apple answers, or after the last retry.
export const appleTokenRevocations = pgTable(
  "apple_token_revocations",
  {
    id: uuid().primaryKey().notNull(),
    encryptedRefreshToken: text("encrypted_refresh_token").notNull(),
    clientId: text("client_id").notNull(),
    attempts: integer().default(0).notNull(),
    nextAttemptAt: timestamp("next_attempt_at", {
      withTimezone: true,
      mode: "string",
    })
      .defaultNow()
      .notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [index("idx_apple_token_revocations_due").on(table.nextAttemptAt)],
).enableRLS();

// The marketing site's own analytics (mileaday.run): one row per page view or
// tracked click, written by POST /public/web-events and read only by the
// admin Website tab (adminWebService). Anonymous by construction: no cookie,
// no user id, no IP. `visitor` is a hash of (IP, user agent, a salt that
// changes every UTC day), so a person is one visitor per day and can't be
// followed across days or tied back to an address.
export const webEvents = pgTable(
  "web_events",
  {
    id: bigserial({ mode: "number" }).primaryKey().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    kind: varchar({ length: 8 }).notNull(),
    path: varchar({ length: 200 }).notNull(),
    target: varchar({ length: 80 }),
    referrerHost: varchar("referrer_host", { length: 100 }),
    utmSource: varchar("utm_source", { length: 60 }),
    utmMedium: varchar("utm_medium", { length: 60 }),
    utmCampaign: varchar("utm_campaign", { length: 80 }),
    visitor: varchar({ length: 24 }).notNull(),
    device: varchar({ length: 8 }),
    country: varchar({ length: 2 }),
  },
  (table) => [
    index("idx_web_events_created_at").on(table.createdAt),
    index("idx_web_events_kind_created_at").on(table.kind, table.createdAt),
  ],
).enableRLS();

// ─── Run Plans v2 (Mile A Day+; services/runPlans) ─────────────────────────
// Every plan change is a PROPOSAL the user decides (run_plan_proposals); the
// days table only ever moves by applying one (or the user's own settings
// edit, or the admin's overseer `set_plan` on their own plan). Owner-only:
// nothing outside services/runPlans and the admin Coach tab reads these.

/** One plan per user at a time (`status = 'active'`); archived plans stay for history. */
export const runPlans = pgTable(
  "run_plans",
  {
    planId: uuid("plan_id").defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    status: text().default("active").notNull(),
    goals: jsonb().notNull(),
    targetDate: date("target_date", { mode: "string" }),
    runsPerWeek: smallint("runs_per_week").notNull(),
    difficulty: smallint().notNull(),
    walkMode: text("walk_mode").notNull(),
    fixedWalkDays: jsonb("fixed_walk_days").default([]).notNull(),
    coachNotes: text("coach_notes").default("").notNull(),
    // { easy|long|tempo|intervals|race|walk: shoe_id | null }
    shoeAssignments: jsonb("shoe_assignments").default({}).notNull(),
    startDate: date("start_date", { mode: "string" }).notNull(),
    // The fitness the plan was built from (profile snapshot + derived paces).
    baseline: jsonb().notNull(),
    source: text().default("formula").notNull(),
    lastOpenDate: date("last_open_date", { mode: "string" }),
    lastNightlyDate: date("last_nightly_date", { mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    archivedAt: timestamp("archived_at", { withTimezone: true, mode: "string" }),
    // Flexible plans (Dec 2 2026): { mode, busy_days, patterns, day_notes }; '{}' = fixed, no busy days.
    schedule: jsonb().default({}).notNull(),
  },
  (table) => [
    uniqueIndex("run_plans_one_active_per_user")
      .on(table.userId)
      .where(sql`status = 'active'`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_plans_user_id_fkey",
    }).onDelete("cascade"),
    check("run_plans_status_check", sql`status IN ('active', 'archived')`),
    check("run_plans_runs_per_week_check", sql`runs_per_week BETWEEN 1 AND 7`),
    check("run_plans_difficulty_check", sql`difficulty BETWEEN 1 AND 4`),
    check(
      "run_plans_walk_mode_check",
      sql`walk_mode IN ('built_in', 'fixed', 'flexible')`,
    ),
  ],
);

/** One row per plan day. `day` = the engine's Day (title, distance, segments[]). */
export const runPlanDays = pgTable(
  "run_plan_days",
  {
    planId: uuid("plan_id").notNull(),
    localDate: date("local_date", { mode: "string" }).notNull(),
    kind: text().notNull(),
    day: jsonb().notNull(),
    note: text(),
    noteSource: text("note_source").default("template").notNull(),
    version: integer().default(1).notNull(),
    source: text().default("formula").notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.planId, table.localDate],
      name: "run_plan_days_pkey",
    }),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_plan_days_plan_id_fkey",
    }).onDelete("cascade"),
  ],
);

/** The phone's compact fitness profile (never raw samples). */
export const runFitnessProfiles = pgTable(
  "run_fitness_profiles",
  {
    userId: text("user_id").primaryKey().notNull(),
    profile: jsonb().notNull(),
    computedAt: timestamp("computed_at", { withTimezone: true, mode: "string" }),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_fitness_profiles_user_id_fkey",
    }).onDelete("cascade"),
  ],
).enableRLS();

/** Every suggested change, from any source; nothing applies without a decision. */
export const runPlanProposals = pgTable(
  "run_plan_proposals",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    planId: uuid("plan_id").notNull(),
    userId: text("user_id").notNull(),
    source: text().notNull(),
    kind: text().notNull(),
    status: text().default("pending").notNull(),
    title: text().notNull(),
    reason: text().notNull(),
    goalImpact: jsonb("goal_impact"),
    // [{ local_date, before, after, before_version }]
    changes: jsonb().notNull(),
    checks: jsonb().notNull(),
    firstDate: date("first_date", { mode: "string" }).notNull(),
    applyAfterDate: date("apply_after_date", { mode: "string" }),
    // Formula proposals carry a dedupe key so a re-run doesn't repeat them.
    dedupeKey: text("dedupe_key"),
    aiCallId: uuid("ai_call_id"),
    createdBy: text("created_by"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    decidedAt: timestamp("decided_at", { withTimezone: true, mode: "string" }),
    appliedAt: timestamp("applied_at", { withTimezone: true, mode: "string" }),
    undoUntil: timestamp("undo_until", { withTimezone: true, mode: "string" }),
    // Claimed by the notification cron (once per proposal).
    notifiedAt: timestamp("notified_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    index("idx_run_plan_proposals_plan_status").on(table.planId, table.status),
    index("idx_run_plan_proposals_pending_notify")
      .on(table.firstDate)
      .where(sql`status = 'pending' AND notified_at IS NULL`),
    uniqueIndex("run_plan_proposals_dedupe")
      .on(table.planId, table.dedupeKey)
      .where(sql`dedupe_key IS NOT NULL`),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_plan_proposals_plan_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_plan_proposals_user_id_fkey",
    }).onDelete("cascade"),
    check(
      "run_plan_proposals_source_check",
      sql`source IN ('formula', 'apple', 'anthropic', 'overseer', 'user_claude', 'user')`,
    ),
    check(
      "run_plan_proposals_status_check",
      sql`status IN ('pending', 'scheduled', 'applied', 'declined', 'superseded', 'undone', 'expired')`,
    ),
  ],
);

/** Plan history: every proposal, decision and direct change. */
export const runPlanHistory = pgTable(
  "run_plan_history",
  {
    id: bigserial({ mode: "number" }).primaryKey().notNull(),
    planId: uuid("plan_id").notNull(),
    userId: text("user_id").notNull(),
    at: timestamp({ withTimezone: true, mode: "string" }).defaultNow().notNull(),
    event: text().notNull(),
    source: text(),
    proposalId: uuid("proposal_id"),
    summary: text().notNull(),
    dates: jsonb().default([]).notNull(),
    detail: jsonb(),
  },
  (table) => [
    index("idx_run_plan_history_plan_at").on(table.planId, table.at),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_plan_history_plan_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_plan_history_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

/** Pre-run check-ins (all fields optional). `text` is read only by the coach model. */
export const runPlanCheckins = pgTable(
  "run_plan_checkins",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    planId: uuid("plan_id").notNull(),
    localDate: date("local_date", { mode: "string" }).notNull(),
    timeAvailableMin: smallint("time_available_min"),
    energy: smallint(),
    soreness: smallint(),
    goFurtherMi: doublePrecision("go_further_mi"),
    text: text(),
    coachMode: boolean("coach_mode"),
    proposalId: uuid("proposal_id"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_run_plan_checkins_user_date").on(table.userId, table.localDate),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_plan_checkins_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_plan_checkins_plan_id_fkey",
    }).onDelete("cascade"),
    check("run_plan_checkins_energy_check", sql`energy BETWEEN 0 AND 10`),
    check("run_plan_checkins_soreness_check", sql`soreness BETWEEN 0 AND 10`),
  ],
);

/** Post-run grade (research rule 24), one per plan day. */
export const runPlanGrades = pgTable(
  "run_plan_grades",
  {
    planId: uuid("plan_id").notNull(),
    localDate: date("local_date", { mode: "string" }).notNull(),
    userId: text("user_id").notNull(),
    workoutId: varchar("workout_id", { length: 255 }),
    score: smallint().notNull(),
    completion: smallint().notNull(),
    // Nullable (Nov 29 2026): no evidence for a part = null, never a free 100.
    onTarget: smallint("on_target"),
    consistency: smallint(),
    source: text().notNull(),
    summary: text(),
    summarySource: text("summary_source").default("template").notNull(),
    inputs: jsonb(),
    gradedAt: timestamp("graded_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.planId, table.localDate],
      name: "run_plan_grades_pkey",
    }),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_plan_grades_plan_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_plan_grades_user_id_fkey",
    }).onDelete("cascade"),
    check("run_plan_grades_source_check", sql`source IN ('phone', 'server')`),
  ],
);

/**
 * Post-run effort guess (RPE 1–10) and the runner's correction, one per
 * workout. The phone computes `raw_guess` from HR samples (never uploaded);
 * `guess` = raw + the user's calibration offset for `effort_type` at submit
 * time. Calibration is derived from the rated rows (EWMA). Health-derived.
 */
export const runEffortRatings = pgTable(
  "run_effort_ratings",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    planId: uuid("plan_id"),
    workoutId: varchar("workout_id", { length: 255 }).notNull(),
    localDate: date("local_date", { mode: "string" }).notNull(),
    runType: text("run_type").notNull(),
    effortType: text("effort_type").notNull(),
    features: jsonb().default({}).notNull(),
    rawGuess: doublePrecision("raw_guess").notNull(),
    offsetApplied: doublePrecision("offset_applied").default(0).notNull(),
    guess: smallint().notNull(),
    userRating: smallint("user_rating"),
    ratedAt: timestamp("rated_at", { withTimezone: true, mode: "string" }),
    /** The runner's own words about the run (Dec 6 2026): how it felt, why they stopped. */
    note: text("note"),
    notedAt: timestamp("noted_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("run_effort_ratings_user_workout").on(table.userId, table.workoutId),
    index("idx_run_effort_ratings_user_date").on(table.userId, table.localDate),
    index("idx_run_effort_ratings_user_type_rated")
      .on(table.userId, table.effortType, table.ratedAt)
      .where(sql`user_rating IS NOT NULL`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_effort_ratings_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_effort_ratings_plan_id_fkey",
    }).onDelete("cascade"),
    check("run_effort_ratings_effort_type_check", sql`effort_type IN ('easy', 'long', 'quality')`),
    check("run_effort_ratings_raw_guess_check", sql`raw_guess BETWEEN 1 AND 10`),
    check("run_effort_ratings_guess_check", sql`guess BETWEEN 1 AND 10`),
    check("run_effort_ratings_user_rating_check", sql`user_rating IS NULL OR user_rating BETWEEN 1 AND 10`),
  ],
).enableRLS();

/**
 * A plan run's 15 s series (HR, speed, incline, cadence, targets, coach cues) and what the phone
 * derived from it (contract v3 §2), one row per plan day. Kept server-side so the coach can be
 * re-analysed; the derived block also rides the grade's inputs. Health-derived; cascades with the
 * plan and the user.
 */
export const runPlanRunSeries = pgTable(
  "run_plan_run_series",
  {
    planId: uuid("plan_id").notNull(),
    userId: text("user_id").notNull(),
    localDate: date("local_date", { mode: "string" }).notNull(),
    workoutId: varchar("workout_id", { length: 255 }),
    prescriptionVersion: integer("prescription_version"),
    series: jsonb(),
    derived: jsonb(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({ columns: [table.planId, table.localDate], name: "run_plan_run_series_pkey" }),
    index("idx_run_plan_run_series_user_date").on(table.userId, table.localDate),
    foreignKey({
      columns: [table.planId],
      foreignColumns: [runPlans.planId],
      name: "run_plan_run_series_plan_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "run_plan_run_series_user_id_fkey",
    }).onDelete("cascade"),
  ],
).enableRLS();

/**
 * Every AI Coach call: Apple calls uploaded by the phone, Anthropic calls
 * recorded by the server with tokens and cost. Health-derived: admins only,
 * swept after 90 days (`sweepAiCallLogs`).
 */
export const coachAiCalls = pgTable(
  "coach_ai_calls",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id").notNull(),
    provider: text().notNull(),
    kind: text().notNull(),
    trigger: text(),
    model: text(),
    clientCallId: text("client_call_id"),
    startedAt: timestamp("started_at", { withTimezone: true, mode: "string" }),
    latencyMs: integer("latency_ms"),
    input: text(),
    output: text(),
    toolCalls: jsonb("tool_calls"),
    tokensIn: integer("tokens_in"),
    tokensOut: integer("tokens_out"),
    tokensCached: integer("tokens_cached"),
    tokensCacheWrite: integer("tokens_cache_write"),
    costUsd: doublePrecision("cost_usd"),
    error: text(),
    dailyLimitHit: boolean("daily_limit_hit").default(false).notNull(),
    proposalIds: jsonb("proposal_ids").default([]).notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    index("idx_coach_ai_calls_created").on(table.createdAt),
    index("idx_coach_ai_calls_user_created").on(table.userId, table.createdAt),
    uniqueIndex("coach_ai_calls_client_id")
      .on(table.userId, table.clientCallId)
      .where(sql`client_call_id IS NOT NULL`),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "coach_ai_calls_user_id_fkey",
    }).onDelete("cascade"),
    check("coach_ai_calls_provider_check", sql`provider IN ('apple', 'anthropic')`),
  ],
).enableRLS();

/** Per-user AI Coach mode (no row = 'apple'), set from the admin site. */
export const coachSettings = pgTable(
  "coach_settings",
  {
    userId: text("user_id").primaryKey().notNull(),
    aiMode: text("ai_mode").default("apple").notNull(),
    userOptOut: boolean("user_opt_out").default(false).notNull(),
    anthropicConsentAt: timestamp("anthropic_consent_at", {
      withTimezone: true,
      mode: "string",
    }),
    lastAnthropicRunAt: timestamp("last_anthropic_run_at", {
      withTimezone: true,
      mode: "string",
    }),
    updatedBy: text("updated_by"),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "coach_settings_user_id_fkey",
    }).onDelete("cascade"),
    check("coach_settings_ai_mode_check", sql`ai_mode IN ('off', 'apple', 'anthropic')`),
  ],
);

/** Small global switches (key → jsonb value). Run Plans uses `coach`. */
export const appSettings = pgTable("app_settings", {
  key: text().primaryKey().notNull(),
  value: jsonb().notNull(),
  updatedBy: text("updated_by"),
  updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
});

/** Anthropic spend per calendar month (UTC), the counter that stops at the cap. */
export const coachSpendMonthly = pgTable("coach_spend_monthly", {
  month: varchar({ length: 7 }).primaryKey().notNull(),
  spentUsd: doublePrecision("spent_usd").default(0).notNull(),
  calls: integer().default(0).notNull(),
  warnedLowAt: timestamp("warned_low_at", { withTimezone: true, mode: "string" }),
  warnedHighAt: timestamp("warned_high_at", { withTimezone: true, mode: "string" }),
  stoppedAt: timestamp("stopped_at", { withTimezone: true, mode: "string" }),
  updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
    .defaultNow()
    .notNull(),
});

/** Review notes from the overseer (admin's Claude) or an admin, shown on the Coach tab. */
export const coachReviewNotes = pgTable(
  "coach_review_notes",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    userId: text("user_id"),
    planId: uuid("plan_id"),
    proposalId: uuid("proposal_id"),
    body: text().notNull(),
    status: text().default("open").notNull(),
    source: text().default("admin").notNull(),
    authorId: text("author_id"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    resolvedAt: timestamp("resolved_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    index("idx_coach_review_notes_status").on(table.status, table.createdAt),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "coach_review_notes_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.authorId],
      foreignColumns: [users.userId],
      name: "coach_review_notes_author_id_fkey",
    }).onDelete("set null"),
    check("coach_review_notes_status_check", sql`status IN ('open', 'resolved')`),
  ],
);

// ---------------------------------------------------------------------------
// Run Clubs (docs/specs/run-clubs.md). A club is a container: members, roles
// and settings. Ownership is the `owner` ROLE in club_members, never a column
// here, so any club can have co-owners. Nothing is hard-deleted: a club is
// archived, a membership moves to `left`/`removed`/`banned`.
// ---------------------------------------------------------------------------
export const clubs = pgTable(
  "clubs",
  {
    clubId: varchar("club_id", { length: 32 })
      .default(sql`replace((gen_random_uuid())::text, '-'::text, ''::text)`)
      .primaryKey()
      .notNull(),
    // The link (`mileaday.run/c/<slug>`) and QR code. Permanent once issued:
    // a renamed club keeps its slug so printed posters keep working.
    slug: text().notNull(),
    name: text().notNull(),
    description: text().default("").notNull(),
    avatarUrl: text("avatar_url"),
    bannerUrl: text("banner_url"),
    tags: text()
      .array()
      .default(sql`'{}'::text[]`)
      .notNull(),
    style: text().notNull(),
    activity: text().notNull(),
    joinPolicy: text("join_policy").notNull(),
    visibility: text().default("public").notNull(),
    membersCanInvite: boolean("members_can_invite").default(false).notNull(),
    // Whether plain members may post messages in the club's Updates. Owners
    // and admins always can; replies and votes are open to every member.
    membersCanPost: boolean("members_can_post").default(true).notNull(),
    homeLabel: text("home_label"),
    homeLat: doublePrecision("home_lat"),
    homeLng: doublePrecision("home_lng"),
    timezone: text(),
    createdBy: text("created_by"),
    isPartner: boolean("is_partner").default(false).notNull(),
    isOfficial: boolean("is_official").default(false).notNull(),
    // NULL = no cap (the official club).
    memberCap: integer("member_cap"),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    archivedAt: timestamp("archived_at", { withTimezone: true, mode: "string" }),
  },
  (table) => [
    uniqueIndex("uq_clubs_slug").on(table.slug),
    index("idx_clubs_browse").on(table.visibility, table.archivedAt),
    foreignKey({
      columns: [table.createdBy],
      foreignColumns: [users.userId],
      name: "clubs_created_by_fkey",
    }).onDelete("set null"),
    check(
      "clubs_style_check",
      sql`style IN ('in_person', 'virtual', 'anytime')`,
    ),
    check("clubs_activity_check", sql`activity IN ('run', 'walk', 'both')`),
    check(
      "clubs_join_policy_check",
      sql`join_policy IN ('open', 'request', 'invite_only')`,
    ),
    check("clubs_visibility_check", sql`visibility IN ('public', 'unlisted')`),
  ],
);

export const clubMembers = pgTable(
  "club_members",
  {
    clubId: varchar("club_id", { length: 32 }).notNull(),
    userId: text("user_id").notNull(),
    role: text().default("member").notNull(),
    // active: in the club. pending: asked to join. invited: asked by the club.
    // left / removed / banned keep the row so a ban holds and history survives.
    status: text().notNull(),
    muted: boolean().default(false).notNull(),
    // Opt-in "someone posted in this club" push. Off unless the member asks.
    postAlerts: boolean("post_alerts").default(false).notNull(),
    invitedBy: text("invited_by"),
    // When they last became `active`. NULL until then.
    joinedAt: timestamp("joined_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    updatedAt: timestamp("updated_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.clubId, table.userId],
      name: "club_members_pkey",
    }),
    index("idx_club_members_user").on(table.userId, table.status),
    index("idx_club_members_club_status").on(
      table.clubId,
      table.status,
      table.joinedAt,
    ),
    foreignKey({
      columns: [table.clubId],
      foreignColumns: [clubs.clubId],
      name: "club_members_club_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "club_members_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.invitedBy],
      foreignColumns: [users.userId],
      name: "club_members_invited_by_fkey",
    }).onDelete("set null"),
    check("club_members_role_check", sql`role IN ('owner', 'admin', 'member')`),
    check(
      "club_members_status_check",
      sql`status IN ('active', 'pending', 'invited', 'left', 'removed', 'banned')`,
    ),
  ],
);

// Abuse reports on a club (App Store Guideline 1.2). Same shape and reasons as
// post_reports; one per (club, reporter).
export const clubReports = pgTable(
  "club_reports",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    clubId: varchar("club_id", { length: 32 }).notNull(),
    reporterId: text("reporter_id").notNull(),
    reason: text().notNull(),
    details: text(),
    status: text().default("open").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("club_reports_dedupe_idx").on(table.clubId, table.reporterId),
    index("idx_club_reports_status").on(table.status, table.createdAt),
    foreignKey({
      columns: [table.clubId],
      foreignColumns: [clubs.clubId],
      name: "club_reports_club_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.reporterId],
      foreignColumns: [users.userId],
      name: "club_reports_reporter_id_fkey",
    }).onDelete("cascade"),
    check(
      "club_reports_reason_check",
      sql`reason IN ('spam', 'nudity', 'harassment', 'violence', 'other')`,
    ),
  ],
);

// A post shared INTO a club. The post stays its author's own post, on their
// own feed; this row only extends who may see it to the club's members. A row
// is the author's choice; `removed_at` is the club staff's, and is kept so the
// author can't put a removed post straight back.
export const clubPosts = pgTable(
  "club_posts",
  {
    clubId: varchar("club_id", { length: 32 }).notNull(),
    postId: uuid("post_id").notNull(),
    sharedBy: text("shared_by"),
    sharedAt: timestamp("shared_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    removedAt: timestamp("removed_at", { withTimezone: true, mode: "string" }),
    removedBy: text("removed_by"),
  },
  (table) => [
    primaryKey({
      columns: [table.clubId, table.postId],
      name: "club_posts_pkey",
    }),
    index("idx_club_posts_feed").on(table.clubId, table.sharedAt.desc()),
    index("idx_club_posts_post").on(table.postId),
    foreignKey({
      columns: [table.clubId],
      foreignColumns: [clubs.clubId],
      name: "club_posts_club_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.postId],
      foreignColumns: [posts.postId],
      name: "club_posts_post_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.sharedBy],
      foreignColumns: [users.userId],
      name: "club_posts_shared_by_fkey",
    }).onDelete("set null"),
    foreignKey({
      columns: [table.removedBy],
      foreignColumns: [users.userId],
      name: "club_posts_removed_by_fkey",
    }).onDelete("set null"),
  ],
);

// Club Updates (docs/specs/run-clubs.md § Updates): what a club says to
// itself. One row is a message, an announcement or a poll. Announcements and
// polls are written by owners and admins; a message by any member the club
// lets post. Soft-deleted only, so a reported message can still be reviewed.
export const clubMessages = pgTable(
  "club_messages",
  {
    messageId: uuid("message_id").defaultRandom().primaryKey().notNull(),
    clubId: varchar("club_id", { length: 32 }).notNull(),
    userId: text("user_id").notNull(),
    kind: text().default("message").notNull(),
    // What an announcement is about, so the app can say "Run cancelled"
    // without parsing the words. NULL = a plain announcement.
    notice: text(),
    body: text().default("").notNull(),
    // A bare /uploads/posts/ path (signed at read), e.g. a flyer.
    imageUrl: text("image_url"),
    // width / height, so the app lays the picture out before it loads.
    imageAspect: doublePrecision("image_aspect"),
    pollMulti: boolean("poll_multi").default(false).notNull(),
    pollClosesAt: timestamp("poll_closes_at", { withTimezone: true, mode: "string" }),
    pinnedAt: timestamp("pinned_at", { withTimezone: true, mode: "string" }),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    deletedAt: timestamp("deleted_at", { withTimezone: true, mode: "string" }),
    // Set when an owner or admin took down someone else's message.
    removedBy: text("removed_by"),
  },
  (table) => [
    index("idx_club_messages_club").on(table.clubId, table.createdAt.desc()),
    index("idx_club_messages_image").on(table.imageUrl),
    foreignKey({
      columns: [table.clubId],
      foreignColumns: [clubs.clubId],
      name: "club_messages_club_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "club_messages_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.removedBy],
      foreignColumns: [users.userId],
      name: "club_messages_removed_by_fkey",
    }).onDelete("set null"),
    check(
      "club_messages_kind_check",
      sql`kind IN ('message', 'announcement', 'poll')`,
    ),
    check(
      "club_messages_notice_check",
      sql`notice IS NULL OR notice IN ('cancelled', 'changed')`,
    ),
  ],
);

export const clubPollOptions = pgTable(
  "club_poll_options",
  {
    optionId: uuid("option_id").defaultRandom().primaryKey().notNull(),
    messageId: uuid("message_id").notNull(),
    position: integer().notNull(),
    label: text().notNull(),
  },
  (table) => [
    uniqueIndex("uq_club_poll_options_position").on(table.messageId, table.position),
    foreignKey({
      columns: [table.messageId],
      foreignColumns: [clubMessages.messageId],
      name: "club_poll_options_message_id_fkey",
    }).onDelete("cascade"),
  ],
);

export const clubPollVotes = pgTable(
  "club_poll_votes",
  {
    optionId: uuid("option_id").notNull(),
    userId: text("user_id").notNull(),
    messageId: uuid("message_id").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    primaryKey({
      columns: [table.optionId, table.userId],
      name: "club_poll_votes_pkey",
    }),
    index("idx_club_poll_votes_message").on(table.messageId, table.userId),
    foreignKey({
      columns: [table.optionId],
      foreignColumns: [clubPollOptions.optionId],
      name: "club_poll_votes_option_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.messageId],
      foreignColumns: [clubMessages.messageId],
      name: "club_poll_votes_message_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "club_poll_votes_user_id_fkey",
    }).onDelete("cascade"),
  ],
);

export const clubMessageReplies = pgTable(
  "club_message_replies",
  {
    replyId: uuid("reply_id").defaultRandom().primaryKey().notNull(),
    messageId: uuid("message_id").notNull(),
    userId: text("user_id").notNull(),
    content: text().notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
    deletedAt: timestamp("deleted_at", { withTimezone: true, mode: "string" }),
    removedBy: text("removed_by"),
  },
  (table) => [
    index("idx_club_message_replies_message").on(table.messageId, table.createdAt),
    foreignKey({
      columns: [table.messageId],
      foreignColumns: [clubMessages.messageId],
      name: "club_message_replies_message_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.userId],
      foreignColumns: [users.userId],
      name: "club_message_replies_user_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.removedBy],
      foreignColumns: [users.userId],
      name: "club_message_replies_removed_by_fkey",
    }).onDelete("set null"),
  ],
);

// Abuse reports on a club message or a reply to one (App Store Guideline
// 1.2). `target_id` is the message's or the reply's id; one per reporter.
export const clubMessageReports = pgTable(
  "club_message_reports",
  {
    id: uuid().defaultRandom().primaryKey().notNull(),
    messageId: uuid("message_id").notNull(),
    targetType: text("target_type").notNull(),
    targetId: uuid("target_id").notNull(),
    reporterId: text("reporter_id").notNull(),
    reason: text().notNull(),
    details: text(),
    status: text().default("open").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true, mode: "string" })
      .defaultNow()
      .notNull(),
  },
  (table) => [
    uniqueIndex("club_message_reports_dedupe_idx").on(table.targetId, table.reporterId),
    index("idx_club_message_reports_status").on(table.status, table.createdAt),
    index("idx_club_message_reports_reporter").on(table.reporterId, table.targetId),
    foreignKey({
      columns: [table.messageId],
      foreignColumns: [clubMessages.messageId],
      name: "club_message_reports_message_id_fkey",
    }).onDelete("cascade"),
    foreignKey({
      columns: [table.reporterId],
      foreignColumns: [users.userId],
      name: "club_message_reports_reporter_id_fkey",
    }).onDelete("cascade"),
    check(
      "club_message_reports_target_check",
      sql`target_type IN ('message', 'reply')`,
    ),
    check(
      "club_message_reports_reason_check",
      sql`reason IN ('spam', 'nudity', 'harassment', 'violence', 'other')`,
    ),
  ],
);
