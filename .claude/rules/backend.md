---
paths: backend/**
---

# Backend Conventions
One line per rule. The why, incidents and evidence live in `docs/conventions/backend.md` under the same heading: read it before changing that area, and put any new explanation there, not here. `Check: x-check` = run `backend/scripts/x-check.mjs`.
Details: docs/conventions/backend.md § Backend Conventions
- Keep feed reads bounded: each `UNIFIED_FEED_SQL` arm is a per-owner LATERAL `LIMIT` with the cursor pushed in; hype predicates carry `CONTEXTFUL`; keep `jit = off`. Verify by diffing old vs new output.
- Photo gate `getPostWindowStatus`: `cameraOpen` (10 min) only for live `photo_source`, else `photoOpen`; gate `POST /posts` AND `PATCH {add_to_feed}`; keep `post_window_closed`, `posted_fresh`.
- Serve `moving_seconds` only via `displayMovingSecondsSql` (NULL under 50% of `total_duration`, per leg, or once `original_duration` ≠ `total_duration`); iOS mirror `DisplayPace`/`madMovingSeconds`.
- Weekly `last_week` reads the SERVED row (`final_value`, else fresh `measure()`); never re-pick a past week.
- Goal checks use `DAILY_GOAL_TOLERANCE` (0.95), never `>= 1.0`; `user_daily_challenges` stamps what was SERVED; split-based challenge queries also need `countedWorkoutSql('w')`.
- A day is DONE at 0.95 mi OR 10k steps (`STREAK_QUALIFYING_STEPS`): SQL via `stepGoalDaysSql`/`stepGoalMetSql`, in-memory `dailyGoalMet`; never for posting, feed, meters, challenges; a crossing runs `stepGoalDaysLanded`. Check: `streak-check` §S.
- `sweepCrewPhotoNudges` is library-tier copy, re-checks `photoOpen`, claims `photo_nudge_sent_at` (no default); `BUDDY_GROUP_JSON` miles are derived, never stored.
- `getBuddyHistory`: post ids via `buddySessionPostIds` behind `DIRECT_POST_ACCESS_SQL`; NULL `final_distance_miles` = "not synced". Check: `buddy-history-check`.
- Crew slides via `PUT /posts/:id/crew-photo`; resolve `coauthors[].route` at READ under each owner's `share_route_maps`; `lockUnearnedPhotos` blanks slides. Check: `buddy-group-post-check`.
- `addCrewPhoto` CREDITS a walker before adding their slide (session participant per `walkedBuddyWalkSql` + author's accepted friend + no block), insert-only so a `declined` row stays off; the 409 handoff finds the walk's post by session, not by credit. Check: `buddy-group-post-check`.
- One post per walk through every door: guard a declared `buddy_session_id` even without `workout_id`; `linkSessionPosts`; link at `finishParticipation`. Check: `buddy-post-doors-check`.
- `createPost` refuses a 2nd card per walk (`buddyWalkPostForWorkout`, incl. time OVERLAP) as 409 `workout_already_posted` + `reason`/`post_id`/`mine` + `photo_block`/`author` (`crewPhotoBlock`: why the photo can't join, never revealing a block); exclude by WORKOUT, not author.
- Post rules decide "walked it" with `walkedBuddyWalkSql` (`active`/`finished`, or `left` at the END: ≥ 0.2 mi and reporting within 15 min of close), never a bare `IN ('active','finished')`; rosters, history, medals keep the bare set. Check: `buddy-left-walker-check`.
- `GET`/`POST /posts/:id/walk-move` (`resolveWalkMove`, `moveOwnPostToWalk`): own solo photo post → the caller's slide on the walk's earliest post, walk resolved from the participant row + clock overlap, `addCrewPhoto`'s credit rule, one transaction; a live story stays (only `share_to_feed` cleared). Check: `buddy-left-walker-check`.
- `is_paused` (nullable, no default, unclamped) via `recordProgress`; `last_heard_seconds` is an AGE, never a timestamp. Check: `buddy-live-check`.
- A walker whose phone isn't recording (no report `BUDDY_NOT_RECORDING_GRACE_SECONDS` after max(start, join), or silent `BUDDY_WENT_QUIET_SECONDS`) is pushed once per silence by `alertSilentWalkers` (claim `tracking_alert_sent_at`; from `recordProgress` + cron), as `buddy_started` + `data.kind`, never a new type. Check: `buddy-tracking-alert-check`.
- `GET /buddy/candidates` adds `walks_together`/`last_walk_together` (the `getBuddyPartners` rule) and `active_days_ago` (latest COUNTED workout, friend's local day, capped 60, NULL unless `VIEWER_MAY_SEE_WORKOUT_CONTENT_SQL`); never a timestamp. Check: `buddy-candidates-check`.
- Buddy lock-screen cards: tokens in `buddy_live_activities` (participants only, `registerLiveActivity`); start pushes an alerting countdown to everyone registered and not reporting except the starter (`pushCountdownToActivities`), the first report/leave/finish/cancel/close end it (`endLiveActivities`); APNs shape only via `buildLiveActivityPushRequest`. Check: `buddy-live-activity-check`.
- "Tell me when they're out" (`buddyOutAlertService`): opt-in per friend, fired from live-presence start, claimed once per friend per walker-local day (`buddy_out_alert_log`), gated on the walker's `share_live_presence`, blocks, `allowedRecipients(..., "buddy")`; push `buddy_friend_out` only to `buddy_out_alert_v1` devices. Check: `buddy-out-alert-check`.
- Nearby tokens (`buddyNearbyService`): random 8-hex, 10 min, resolved ONLY to the caller's friends (presence symmetric, blocks, enrolled, opted in), echoing the heard token; never a stranger. Progress `device` is served as `reporting_device`. Check: `buddy-nearby-check`, `buddy-live-activity-check`.
- `updateParticipantSettings` moves only `joined`↔`ready`, never rewrites `active`; push the host once. Check: `buddy-ready-check`.
- Keep `JOIN_POLICY_ALLOWS_SQL` and `assertJoinPolicyAllows` in agreement; restricted walks: `join_closed`, `invites_host_only`. Check: `buddy-join-policy-check`.
- `mergeSession` joins via `joinSession`, returns `left_behind`, cancels the source silently with `merged_into`. Check: `buddy-merge-check`.
- `…/invite` for any member/phase; `…/request` parks `'requested'` (no slot; only in `join_requests`, never `participants`); one `JOINABLE_WINDOW_SQL`.
- `buddy_looking` is a 150s heartbeat (`markLookingAndList`): friends-only, enrolled, opted in, blocks both ways, and `share_live_presence` SYMMETRIC (not recorded, sees nobody); create/join clear it; never push, never location. Check: `buddy-looking-check`.
- A join into a running session lands `'active'`; keep `getJoinableFriendSessions` = `friendsOutNow`; cancel releases as `'left'`, never `'finished'`.
- Buddy day = HOST's (`SESSION_LOCAL_DATE_SQL`); `closeSession` runs `linkSyncedWorkouts` first; no-progress sweep CANCELS; `startSessionNow` moves `ends_at`. Check: `buddy-lifecycle-check`.
- Gaps-and-islands: `ORDER BY d DESC` pairs with `d + rn`, ASC with `d - rn`; verify on seeded dates.
- `streak_events.prior_streak` is write-once; user-facing reads re-derive it (`stampedBreakDetail`).
- `workouts.feed_role` is FEED display only, never in `SUM(distance)`; written only by `feedRoleStatements` (advisory lock), after every mutation incl. the OLD local_date.
- Splice `duplicateExclusionStatements` after the upsert, before `feedRoleStatements`; write only NULL `exclusion_reason`; gate on `users.dedupe_since`, except same-app exact copies (`exactCopySql`). Check: `dedupe-containment-check`.
- Streak Assist = recipient token + donor's extra mile, coverage only on accept; targets via `pickTargetDay`; re-check `stampedBreakDetail().bridged`; show `restored_streak`.
- Streak Save meter is in RUN-day units: run-alone ≥0.95 = 1, any other mile day = `STREAK_SAVE_WALK_DAY_CREDIT` (½); same rule in `getMeters` and `adminAnalyticsService`. Check: `plus-check`.
- `refundEarnedCoverage` DELETES a run day's `streak_coverage` row; every spend writes `prior_last_used` + `spent_stamp`. Check: `streak-check` §G2.
- Today surfaces read `today_covered` / `fetchTodayCoverage`; never re-derive coverage from `frozen_dates`.
- A held Save committed to a miss is served as `pending_save` (`getPendingSave`), which must mirror `sweepOneUser`'s day/morning choice; never fold it into the stored streak. Check: `streak-check` §G3.
- Streak is STORED: write via `refreshCurrentStreak`, read via `readStoredStreak`/`effectiveStreakSql`; every qualifying mutation awaits `refreshCurrentStreak`. Check: `streak-check`.
- Coauthor switches stay independent (NULL = permissive); reach gate goes INSIDE `collabReachSql`'s non-self arm; `setCoauthorFeedVisibility` writes both shapes.
- `dual_media_url` rides `POST_COLUMNS`, `FEED_ENTRY_PROJECTION`, `MULTI_COAUTHORS_JSON`; validate via `normalizeDualMediaUrl`, write wholesale; lock/sweep/repair it too.
- Grid params absent ⇒ byte-identical output; `userGridWhere` binds by placeholder; covers via `normalizeHighlightCoverImage`. Check: `grid-controls-check`.
- Admin analytics: bounded aggregates + TTL cache; DELTA assertions only; import constants from `streakFeatureService.ts`. Check: `admin-analytics-check`.
- Stealth is a RECORDING rule (`stealth_windows`, sticky `workouts.stealth`): a stealth workout has NO `workout_routes` row; serve `stealth` owner-only.
- Serve routes to non-owners only via `servedRouteFrom(...)`; a cut change ⇒ NULL `privacy_bounds`, bump marker, update `RoutePrivacyTrim`. Check: `route-privacy-check`.
- `servedRouteFrom` fills walked long steps (`mad_route_fill_walked_steps`, route ≈ `workouts.distance`) so iOS `RouteGaps` doesn't cut straights; keep its bars equal to `RouteGaps`'. Check: `route-walked-steps-check`.
- Resolve `users.referral_detail` against usernames (trim, case-fold, strip `@`); report unmatched separately.
- `profile_banner_url` is written only by `POST /users/:id/banner/upload`; `PATCH /users/:id` can only CLEAR it.
- Flamey gates on `dashboard_style = 'fun'`; `flamey` block friends-only; pokes need both sides Fun; date medals by history (`redateBadges`). Check: `flamey-check`.
- `PUT …/flamey-look` rejects unknown/unowned (`invalid_flamey_look`); `servedFlameyLook` drops revoked items without rewriting. Check: `flamey-closet-check`.
- Community Goals: `communityGoalService.ts` `goalDaysSql` is the ONE definition of what counts (device-measured, capped per day); rewards are medals granted by `grantRewards`, category `competition` so a deletion can't revoke them; the stored total only rises; responses carry totals and the caller's own numbers, never another person's; `daily` (`goalDaily`: per-day miles, running total, steady-pace `on_pace` at each day's end, cached 10 min) rides both responses additively. Check: `community-goal-check`.
- `seedCommunityGoals` updates `reward_tiers` freely only while `starts_on > CURRENT_DATE`; once started only an EASIER catalog applies (`TIERS_ONLY_LOOSEN_SQL`: same tiers in order, `days` ≤ stored, not yet granted; `was_days` is display-only); `description` always syncs.
- `goalPace(..., localNowMs)` divides by the time actually gone (user: wall clock via `USER_OFFSET_MINUTES_P1_SQL`; public: `Date.now()`), never whole days for the rate; whole days only gate the projection. New tier = `rewardTiers` + `EXTRA_BADGES` + skin file.
- Special events (`specialEventService.ts` `SPECIAL_EVENTS`): a day's counted, device-measured miles vs `eventTargetMiles` (distance × `DAILY_GOAL_TOLERANCE`); medal judged in `evaluateForUser` like holidays, category `competition`; pushes claimed in `special_event_push_log`. New event = constant + `EXTRA_BADGES` + skins. Check: `special-event-check`.
- Extra workouts reach friends by default only if `isNotableWorkout`; an explicit extra-workout audience (`hasExplicitEventAudience`) sends all. Check: `special-event-check`.
- Referrals: `referrals` links only real accounts via `setReferrer`; `linkTypedReferrals` backfills typed names (real account or alias, referrer joined first, no blocks); credit waits for `settleReferrals` (7 device-measured days in 30 of joining); free Plus goes through App Store Connect offer codes (`referral_offer_codes`, guideline 3.1.1), never a server unlock; lifetime stays behind `REFERRAL_LIFETIME_ENABLED`. Token meters are derived: reward tokens only via `grantStreakAssist`. Check: `referral-check`.
- Flamey skins = `backend/flamey-skins/<id>.json` (`flameySkins.ts`, loaded once; bad file = log + skip); ids beyond ROWS join `FLAMEY_CATALOG` (ROWS wins, `mood_prop` never); `GET /flamey/skins` ETag + pre-gzipped; Dockerfile copies the folder. Check: `flamey-skins-check`.
- A new slot old builds don't know (`waist`) is never a skin file's `slot`: file the item under the old slot + `rules.layer`; validate looks with `wearsIn(item, slot)`, never `item.slot === slot`.
- A worn medal is `medal:<badge id>` in `chest` only (`isWornMedalId`): `ownedFlameyItemIds` adds one per earned badge; emit `owned_item_ids` via `clientOwnedItemIds`, never `[...owned]`.
- Monthly Flames: a month's form is owned once that calendar month was PERFECT (every day done by the streak's union: miles, `stepGoalDaysSql`, `streak_coverage`) in any year — derived at read (`perfectMonths`), never a badge row; ids in `MONTHLY_FLAMES` = catalog `month:N`. Check: `monthly-flames-check`.
- Flamey names go through `parseDisplayName`; `earned_detail` is one query per badge FAMILY reusing evaluator rules. Check: `flamey-profile-check`.
- Medals judge WHOLE history; `recalibrateBadges` is award-only; > `BADGE_PUSH_BURST_LIMIT` ⇒ one summary push. Check: `badge-recalibrate-check`.
- User rows in lists read by someone else (friends, close friends, requests) use `FRIEND_SAFE_USER_COLUMNS`, never `u.*`; keep `'' AS email`. Check: `close-friends-fields-check`.
- Rate limits key on `clientIp()`, never `req.ip`; `TRUST_PROXY_HOPS`, never `true`; unknown IP ⇒ skip. Check: `rate-limit-check`.
- Shoes are OWNER-ONLY (only `shoeService` reads them); one rule `shoeActivitySql` (iOS `ShoeActivity.of`); mileage derived. Check: `shoes-check`.
- `/public/users/:username` comes only from `publicProfileService.getPublicProfile`: streak via `effectiveStreakSql` (also `getPublicPostPreview`); `total_miles`/`friend_count`/`medals` null for `workout_visibility = 'private'`. Check: `public-profile-check`.
- A new user-scoped table with no FK cascade gets a `DELETE` in `deleteUser` (`error_log` also by `apple_sub` + email); never log raw email in `context`. Keep `DELETE /users/:id` response all strings. Check: `apple-revocation-check`.
- Apple refresh tokens live only in `apple_sign_in_tokens` (encrypted, RLS), never on `users`; deletion moves them via `appleRevocationStatements` in its transaction; Apple never blocks sign-in or deletion. Check: `apple-revocation-check`.
- `GET /users/:id` reads via `getUserProfileRow`: full row for the owner only, `OTHER_VIEWER_PROFILE_COLUMNS` for everyone else; list a field there only if shipped clients need it, keep `'' AS email`. Check: `user-profile-fields-check`.
- `/public/showcase` (onboarding photos, signed-out) serves ONLY the `showcasePostIds()` allowlist (`SHOWCASE_POST_IDS` env, empty = off) via `getShowcasePhotos`: signed urls, deleted/off-feed dropped, never a feed query. Check: `showcase-check`.

## Architecture: Routes -> Controllers -> Services
Details: docs/conventions/backend.md § Architecture: Routes -> Controllers -> Services
- `routes/`: thin Routers wiring verbs to controllers + middleware.
- `controllers/`: parse params/body, call services, format responses.
- `services/`: business logic + DB queries; no Express types.
- `services/postService.ts` is a barrel over `services/posts/*`: import via it, re-export new names, keep posts/* acyclic.
- `types/`: domain interfaces.
- `cron/`: scheduled jobs.

## Database
Details: docs/conventions/backend.md § Database
- Get the pool via `PostgresService.getInstance()`.
- Raw parameterized SQL and Drizzle share one pool; new code may use the ORM.
- Connection string comes from `DATABASE_URL`.
- `server.ts` must `import 'dotenv/config'` as its FIRST line.
- A user's local now/today offset is ALWAYS `userOffsetMinutesSql(col)` / `USER_OFFSET_MINUTES_P1_SQL` / `userOffsetMinutesOrNullSql` (`dailyResetTime.ts`); never inline `SELECT timezone_offset FROM workouts … ORDER BY device_end_date DESC LIMIT 1`. A workout's own `local_date` is its own.

## Drizzle ORM + Migrations
Details: docs/conventions/backend.md § Drizzle ORM + Migrations
- `src/db/drizzle/schema.ts` is the source of truth (`drizzle.config.ts`).
- ORM keys are camelCase, raw SQL snake_case: don't swap under existing callers.
- Keep date/timestamp columns `mode: 'string'`.
- Edit `schema.ts` → `npm run db:generate` → review; never edit an applied migration; they auto-apply at boot.
- Merged migration branches corrupt `meta/_journal.json`: regenerate one side; `npx drizzle-kit check` must pass.
- Run `scripts/drizzle-baseline.mjs` once per environment.
- After `drizzle-kit pull`, fix defaults, strip default `.op(...)`, add `.js` in `relations.ts`.
- Cast a `$n` used as both INSERT value and operand (`$1::varchar`), and each `INSERT … SELECT` param.
- Never put `timestamptz::text` in URLs; use `URL_SAFE_CURSOR` (iOS: `PostService.queryValueAllowed`).

## Auth Pattern
Details: docs/conventions/backend.md § Auth Pattern
- Public routes mount BEFORE `authenticateToken`; `/dev/*` 403s unless `NODE_ENV=development`.
- Protected routes mount AFTER; `req.userId` comes from the middleware.
- Use `requireSelfAccess('paramName')` for own-resource routes.
- MCP connector (`src/mcp`): who gets in AND which Apple ID is whom come only from env `MCP_ALLOWED_USERS` (+ `role = 'admin'`); `mcp_*` tables `.enableRLS()`; commits need the dry run's `confirm_token`; write role never `pg_write_all_data`; never `query_timeout`, a plain `Cursor` (use `SafeCursor`), or a checked-out client without an `error` listener. Check: `mcp-check`.

## Adding a New Endpoint
Details: docs/conventions/backend.md § Adding a New Endpoint
Service (`services/`) → controller (`controllers/`) → route (`routes/`) → if a new route file, register in `server.ts` (before/after `authenticateToken` per auth needs).

## Daily Challenges
Details: docs/conventions/backend.md § Daily Challenges
- The reminder names the challenge via `challengeForNotification`, never stamping `user_daily_challenges`; a pinned duel outranks it.
- `head_to_head` is scored end-of-day by `h2hChallengeCron`; repeat via `rotationSequence`, never a 2nd catalog row; `recentRivalPenalty` ranks, never filters.
- Live H2H pushes reuse `lead_change` + `challenge_key: 'head_to_head'`, debounced on `lead_notified_state`.
- Rivals pin per day in `h2h_matchups`; never fork `challengeRotation.ts`/`hasH2hRivalCandidates`.

## Competition Resolution
Details: docs/conventions/backend.md § Competition Resolution
- Score a team as ONE entity (`scoreEntities`), never a sum of members; outcomes via `teamAwareOutcome`. Check: `competition-team-scoring-check`.
- Standings recompute LIVE on every read, so stored `end_date` bounds which days count.
- Seed check dates relative to the constant (`beforeCutoff(n)`), never to today.
- Score device-measured miles only (`deviceMeasuredOnly` on all four reads); keep `source='manual'` sticky. Check: `competition-scoring-check`.
- Early resolution sets `end_date` = `lastCompletedIntervalEnd`, never today.

## Hypes & Posts
Details: docs/conventions/backend.md § Hypes & Posts
- 'mile' hypes key on `<userId>:<localDate>`; match via `mileHypeKeyMatchSql`.
- `/friends/activity/today` serves `current_streak` (`effectiveStreakSql`) and `minutes_left_today` (`minutesLeftTodaySql`, offset via `userOffsetMinutesSql`) additively; the nudge push words what's at stake via `nudgeCopy(getStreakStakes)` (same type/data).
- Keep the `express.json` limit at 2mb.
- `posts.is_auto` is tri-state; a user post replaces only an auto post, else 409.
- Wrap `media_url` responses in `signMediaUrlsDeep(...)`; `stripMediaQuery(...)` inputs; store bare paths.
- Others' photos go behind `DIRECT_POST_ACCESS_SQL` (`visiblePostAuthor(s)`) + `lockUnearnedPhotos`; the stories rail's `preview_url` goes through `gateStoryRailPreviews`.
- Story reads filter photo-less frames by `STORY_FRAME_VISIBLE_SQL` (`story_finish_card_v1`); auto cards never push friends.
- `POST /friends/:id/photo-ask` only for a friend who's done, hasn't posted (`hasPostedToday`, auto cards excluded) and declares `photo_ask_v1`; once per pair per day (`photo_ask_log`); push `photo_ask` under the nudge setting, cap-exempt, stale by morning.
- One walk = one feed card: resolve the walk via `buddy_session_participants`, never stored links.
- Live auto cards store `media_url = ''`; `AUTO_FLAG_SQL` gates on `live_auto_card_v1`. Check: `live-auto-card-check`.
- Crew session = `CREW_SESSION_SQL`; duel standing via one `standing()`.
- Crew figures read `CREW_WORKOUT_ID_SQL`; `coauthors[].distance_miles` reads the participant row.
- `comment_preview` filters `user_blocks` directly (not the `blocked` CTE); the count doesn't.
- Sticker comments: `post_comments.sticker_id` from the `COMMENT_STICKERS` allowlist (mirrors iOS `FlameyPackSticker`), `content` = `stickerFallbackText` so text-only readers stay true; serve `sticker_id` in `COMMENT_SELECT` and `commentPreviewSql`. Check: `comment-sticker-check`.
- `postCommentMatchSql` is the only "comments of this post" rule, for threads and every count.
- Collabs: hypes authorize on `visiblePostAuthors`, file on `posts.user_id`; use `collabActiveSql`; `coauthorOnProfileSql` is grid-only.
- Every post-shaped read ships `AUTHOR_ROUTE_SQL`, no `is_auto` gate.
- `author_flamey` = `authorFlameySql("u")`, no subquery. Check: `flamey-author-look-check`.
- Mention/comment/collab pushes carry `post_id`; mentions are cap-exempt.
- Coauthors are `'accepted'` at insert; "Remove me" gated on `collabTagV1`.
- Social pushes gate on `shouldSendNotification(..., "hype")`; mention replaces the comment push.
- Gate feed-dependent features with `userHasFeedFeature`.

## Push Notifications
Details: docs/conventions/backend.md § Push Notifications
- Every cron job runs through `runJob(name, fn)`, never a bare try/catch. Check: `cron-runner-check`.
- Last call (`lastCallService`) re-verifies via `refreshCurrentStreak` and SKIPS quiet hours; `streak_last_call` is HIGH_PRIORITY + cap-exempt.
- `daily_reminder` `data.kind` is additive; keep legacy routing.
- Win-back is reminder COPY (`WIN_BACK_DAYS`), never a second push. Check: `win-back-check`.
- Weekly recap: Sunday week (`sundayWeekStartSql`); per-device variant, keep the legacy push; claim in `weekly_recap_log`. Check: `weekly-recap-check`.
- Year in Miles (`yearInReviewService`, `GET /users/:id/year-in-review[/years]`, self-only): a year is served only once it is OVER in the user's zone (403 `year_not_ready`; `role = 'admin'` previews the running one, and outside January gets it as `featured_year`); every block is `null` below its own threshold, never a zero; timestamped tables use the user-offset edges (`T0`/`T1`), workouts their own `local_date`; people are four fields and never a blocked account; the heat map is home-turf cells only (`buildHeatMap`), no raw points. nudges are counted from `in_app_notifications` (`NUDGE_ROWS`, sender in `data.user_id`, partial index `idx_in_app_notifications_nudge_sender`), never the 7-day-pruned `friend_nudge_log`/`nudge_log`; `flamey_change_log` is written only by `saveFlameyLook`/`saveFlameyName`, on a REAL change, best-effort. Duels (`compete.duels`/`rival`) are re-scored from miles exactly like `getMatchupHistory`, never read from `h2h_matchups.won`; `friends_rank` (incl. `friends`) gives a listed friend's place and year `miles` (owner's decision), and nothing about a private, blocked or zero-mile friend; `friends` drops private (`OWNER_NOT_PRIVATE_SQL`) and zero-mile friends; `ghost.races` names a friend only while still a friend, unblocked and not private. Check: `year-in-review-check`. `comeback` (injury mode, `streak_pauses`) is null for anyone who never paused, and nothing else in the response may hint at it. `calendar.kinds` (r/w/b/. per day) is every counted workout of the day and stays index-aligned with `calendar.days`.
- Year in Miles push (`yearInMilesPushService`, cron :45): local Jan 1–`YEAR_IN_MILES_LAST_DAY` at 10:00 (11:00 if the reminder owns 10), type `year_in_miles` + `data.year`, ONLY to `year_in_miles_v1` devices, gated on `weekly_recap_enabled`, quiet hours SKIP without claiming, claim in `year_in_miles_push_log` before the send. Check: `year-in-miles-push-check`.
- The 18/day cap is for chatter only; addressed-to-you pushes go in `CAP_EXEMPT_TYPES`.
- Pick the APNs host via `device_tokens.environment`, not `APNS_PRODUCTION`.
- Hype banners ring once per pair+context via `hype_notify_log` (`claimFirstHypeNotification`; never delete rows).
- Self-hypes allowed but never notified, badged or listed as received.
- Keep `HYPE_DAILY_ABUSE_CEILING`.
- `ADD COLUMN … DEFAULT now()` stamps old rows: backfill claim columns in the same migration; judge eligibility per USER.
- Only small backfills in migrations (30s boot timeout); big ones and `CREATE INDEX CONCURRENTLY` run post-`listen()`.
- Held pushes flush as a morning briefing (`planBriefing`). Check: `morning-briefing-check`.
- Push `data` values must be strings; inbox previews authorize via `visiblePostPreviews`.
- `sendPush` AWAITS its inbox row (`storeInboxSafely`: awaited, errors logged, never thrown), never fire-and-forget; checks compare nudge words via `nudgeCopy`, never a literal. Check: `flamey-check`.
- Gate client-visible changes PER DEVICE (`client_features`, `userSupports`); never reuse a string; env flags are kill switches only.
- Widget refresh = silent `widget_refresh` push, only to `widget_refresh_push_v1` devices with matching `widget_kinds`, one per window. Check: `widget-refresh-check`.
- Every desk PWA push (`pushTo`) must show in the remote's Activity (`boxActivity`): read it from its own table, else add the kind to `LOGGED_KINDS` (`desk_push_log`). Check: `display-check`.

## Mile A Day+
Details: docs/conventions/backend.md § Mile A Day+
- A non-member's history floor is FIXED at signup (`historyFloorSql`: signup date − `HISTORY_WINDOW_DAYS` − 1, served as `history_floor`); full history = founder OR any purchase row OR redeemed gift (`fullHistorySql`, permanent once unlocked); `uploadWorkouts` and the daily-steps batch drop days before it (`skipped_before_floor`). Check: `plus-check`.
- Entitlement is DERIVED at read (`plusActiveSql`/`isPlusActive`/`getPlusStatus`), never stored on `users`; perks read it live (`getMeters`, `ownedFlameyItems`). Check: `plus-check`.
- Record only VERIFIED StoreKit JWS (`appleStoreVerifier.verifyTransaction`) via `recordTransaction`; product → grant only from `plusCatalog.ts` (`PLUS_PRODUCTS`, mirrored by iOS `PlusProducts`); never rename a product id.
- `plus_purchases` upserts move FORWARD only (`purchased_at <=`); a refund stamps `revoked_at`, never deletes; gifts are one code per Apple `transaction_id`, voided (never deleted) on refund.
- Founding Runners are Plus for life (no end constant). Never move `FOUNDING_CUTOFF` back; check scripts seed users AFTER it (or they become Founding Runners).
- A Plus meter target lives in `plusCatalog.ts`; any SQL that decides "holds an Assist" must use the same per-user target (`getAssistableFriends`).

## ESM Reminder
Details: docs/conventions/backend.md § ESM Reminder
All imports MUST end with `.js` extension, e.g. `import { foo } from './services/fooService.js';`
- `getRecentWorkouts` gates on `VIEWER_MAY_SEE_WORKOUT_CONTENT_SQL`; `/friends/list/:userId` is friends+self: empty array, never 403.
- Route `times`/`started_at` share the points' downsample (`sanitizeRoute`) and gates; `started_at` as epoch seconds.
- `checkLeadChanges` ranks ENTITIES (teams in team comps).
- Highlight members are (post, `slide_key`); `highlightMemberWhere` gates on `p.user_id`; `getHighlight` serves the key, never a url.
- `setCrewCaption` is NOT behind the posting window.
- Walkers reach the post via `VIEWER_WAS_ON_THIS_WALK`, driven from `idx_post_coauthors_user`.
- Grid/tagged reads and writes carry a `post_coauthors` arm (`coauthorOnProfileMultiSql`).
- The photo-first gate reads the GRID OWNER's `auto_posts_on_profile`.
- Any table storing an `uploads/posts/` path joins `sweepOrphanedMedia`. Check: `orphan-sweep-check`.
- Rank via `rankCompetitors`/`levelWith` (iOS `Competition.ranked`); checks call `resolveCompetitionIfComplete(id)`.
- `supersedePreGoalWorkoutNotification` gates on `mileIsReachingFriends`; call it from the claimed early return and unconditionally on the edit path. Check: `friend-notification-dedupe-check`.
- One walk = one friend announcement: supersede the pre-goal row, keyed on `completedByWorkoutId`; EXPIRE, never delete.
- Admin Network serves 0.25° cells + counts only, never a point. Check: `admin-network-check`.
- `web_events` (site analytics) stays anonymous: `visitor` = `visitorHash` (IP + UA + a per-UTC-day salt), never an IP, cookie or user id; bots/junk dropped in `recordWebEvent`; the admin read's current window is open-ended (µs rows vs ms `now`). Check: `web-analytics-check`.

## Buddy live routes
- `buddy_live_routes` row = that walker's opt-in; serve only through `getLiveRoutes` (participants who also share, blocks respected), and delete on finish, leave and close. `scripts/buddy-live-route-check.mjs` pins every door.

## Run Plans
Details: docs/conventions/backend.md § Run Plans v2
- Every plan change is a `run_plan_proposals` row the user decides; `run_plan_days` is written only by `applyProposal`/`applyScheduledFor`, `undoProposal`, `updatePlan` (user), `applyOverseerChange` and `materialize` (new days, `ON CONFLICT DO NOTHING`). Check: `run-plans-v2-check`.
- Every number comes from `services/runPlans/engine.ts` (`buildDay` from a `DaySpec`); proposals from ANY source pass `validateChanges`: HARD = `spike_guard`, `no_back_to_back_hard` (422 `hard_rule_violation`); conventions need `deviation_reason`.
- `applyOverseerChange` (overseer `set_plan`) needs `confirmed_in_chat === true`, a `summary`, `role = admin` and the admin's OWN plan; everyone else gets `proposeOverseerChange` (pending).
- AI access via `getAiStatus` only (`coach_settings.ai_mode`, default `apple`; `app_settings['coach']`; `COACH_AI_DISABLED`); Anthropic also needs `ANTHROPIC_API_KEY`, consent and month spend < `COACH_ANTHROPIC_STOP_USD` (48), every call through `runAnthropicCoach` (`recordAiCall` + `addAnthropicSpend`).
- `coach_ai_calls` is health-derived: admins only, swept at 90 days (`sweepAiCallLogs`); shoes still only via `shoeService` (`listShoes`).
- Overseer tools (`src/mcp/runPlanTools.ts`) call runPlans services, never SQL; each re-checks `role = 'admin'`, runs inside `audited()`, and `set_plan` goes only through `applyOverseerChange`. Check: `overseer-check`.
- Coach MCP (`src/coachMcp`, the runner's own Claude) is proposal-only: tools self-scoped on the token's user, `isPlusActive` on every call, `createProposal` with source `user_claude`, never an apply; `coach_mcp_*` `.enableRLS()`; off unless `COACH_MCP_ENABLED=1`. Check: `coach-mcp-check`.
- Level is the SERVER's (`experienceFor(profile)`: new/novice/intermediate/experienced, hysteresis, re-derived weekly, served `plan.experience`+`experience_reason`); start volume from `chronic` (best of 4-wk mean/median/best-3-of-6), persisted in the baseline; long run funded first (floor from the 30-day longest); hard count volume-aware (`hardSessionsFor`), T/I alternate, intervals sized ≤ 8% V; per-distance VDOT (`all_out` efforts set R/I, endurance VDOT sets easy/long/T); efforts decay after 6 weeks (`decayedVdot`), T/I are capped by recent zone-4 evidence (`thresholdCapVdot`, `getProfile` attaches `threshold_evidence_pace_s` from grades on ANY plan), race estimates use the nearest-distance effort (`estimateVdotFor`). Check: `run-plans-v2-check` (David fixture).
- Validator and `COACH_RULES_TEXT` come from ONE rule table (hard_count, quality_cap, easy_share, adjacency always, ramp by difficulty); proposals carry `rule_ids` + `evidence` checked against the context; AI plan builds use the stateless `/run-plans/draft/build-day|validate`.
- Goals: one `role: "primary"` (drives phases, `focusOf`, `target_date`) + ≤ 1 secondary (one `for_goal: "secondary"` session inside the hard count); legacy lists go through `withRoles`. Estimates only from `goalEstimate`; promotion is a `goal_promotion` proposal (`plan_patch.goals`); `applyGoalPatch` snapshots dropped days into `checks.dropped_days`, `undoGoalPatch` restores them version-checked.
- Shoes: `SHOE_RUN_TYPES` has no `walk`; `shoeRunTypeFor("walk")` is null, a sent `walk` key is skipped, `walk` is served null.
- Effort (RPE): `run_effort_ratings`, first submission per workout wins; the runner's words go in `note` via `POST /effort/:workoutId/note` (`noteEffort`: `noteReply`, and `noteSignal` → `noteLighterProposal`, a PENDING `effort_fatigue` only, never an applied change); served `guess` = phone `raw_guess` + `effortCalibration` offset (EWMA, applied from `EFFORT_MIN_SAMPLES`, own rating excluded); signals only via `rateEffort` → `effort_fatigue` / `effort_progression` proposals.
- Pace learning skips unsure distances: grade `inputs.distance_source` (`DISTANCE_SOURCES`) → `distanceConfidence`; `gradeRecord` nulls `pace_delta` when `low` (phone-only indoors), served additively as `grade.distance_confidence`. Check: `run-plans-v2-check`.
- Zone 2 holds both sides: `hrBandsFor` serves `easy_floor` (Z2.low, else HRR 60%), on `steady` easy/long blocks only (never warm-up/cool-down); stored days get it at serve via `withEasyFloor` (never rewrite rows). Easy/long paces centre on a slower measured `zone2_pace_s` (`zone2Paces`, applied in `contextFor`; VDOT/hard paces untouched); existing days learn it only via `easyPaceProposal` (per-day `spec.pace_factor`, never `plan_patch`, which would slow hard days). Check: `run-plans-v2-check`.
- Grades never score missing evidence as 100 (null + reweight); easy pace from the steady block only; strides graded as `stride_delta`. `POST /grades` takes the phone's `series` (15 s rows, `SERIES_COLS`) + `derived` (`run_plan_run_series`, migration 0115); a malformed series is dropped, never the grade. Learning rules read `derived` (decoupling holds long runs, zone-2 speed (never from a recovery day: `gradeRecord` nulls `z2_speed_mps` when every steady block is zone 1), stride and hard-pace progression vs `TARGET_RPE`); fatigue uses the 60-day baselines; safety drafts supersede pace proposals. Check: `run-plans-v2-check`.
- Easy days: one medium-long (`mlDay`, ≤ `MEDIUM_LONG_MAX` 75% of the long run, titled from `MEDIUM_LONG_MIN` 60%, never beside the long run), the rest ≤ `EASY_MAX` 50%; overflow → recovery days ≤ 40%. Long run only via `longRunMiFor`, pre-capped by `spikeLimit`.
- Goal estimates: `estimateSourceFor` (skips `all_out === false`, Riegel 1.10 past 2× the effort, label names the effort, never a converted 5K); the distance date from `planLongRunWeeks` (same formula as the generator). Speed gap only from `shorterEffortVdot` (hard efforts 2.5 mi to half the goal), never the stretched goal estimate.
- Time trials: `testNeededFor` (phone `calibration_needed`, or no hard 5K+ effort, freshest > 8 weeks, or efforts > 3 VDOT apart) puts ONE test on week 1's first hard day (week 2 if the plan starts after them), never an extra hard day.
- Flexible plans: `run_plans.schedule` (0116, `normalizeSchedule`; `{}` = fixed); `restBank`/`zone2Balance`/`weekBudget` derived at read, never stored; today's options only from `flexOptions` (each passes `validateChanges`), a pick = `flex_pick` proposal applied by `flexPick`; options for today…today+6 over the week from today (`flexDate`), every pick locks its date (`Day.flex_locked`: never moved, a fixed neighbour like a race; `auto` unlocks); options rearrange the NEXT 7 DAYS (max(today, Monday) → max(Sunday, today+6)), never stopping at Sunday, but only this week's sessions are offered and each session stays in its own week (next week's days only shift to make room; drops come from the overfull week); every other changed day carries `why`, dropped ones `why`, and the option `weeks` (before/after mi) for the app's confirm step; a run day a pick empties gets an easy run (a dropped session's miles first, capped), never a walk (only a rest pick or a rest-constraint day); patterns/day notes written only by `addPattern`/`addDayNote` (coach just suggests). Check: `run-plans-flex-check`.
- Flexible plans, coach + check: the model gets options via `dayOptionsForModel` (must fit `MAX_TOOL_RESULT_CHARS` whole); the plan's shape follows the weekday, so assert per weekday in `run-plans-flex-check`'s `WEEK` loop, never only for today.
- `run_plan_proposal` push: next-run proposals only, `notificationDueAt` (run hour < 9 → 8 PM eve, else 9 AM), `run_plans_v2` devices, claimed on `notified_at`.

## Run Clubs
Details: docs/conventions/backend.md § Run Clubs
- Clubs (`clubService.ts`, spec `docs/specs/run-clubs.md`): ownership is the `owner` ROLE in `club_members` (1…`CLUB_MAX_OWNERS`), never a column; nothing is hard-deleted (`archived_at`, member `status`); every refusal is a `ClubError` code. Check: `clubs-check`.
- Limits live in one place each: `assertJoinRoom` (free `CLUB_FREE_JOIN_LIMIT`, Plus `CLUB_PLUS_JOIN_LIMIT`, re-checked on approve) and `ownedCount`; official and partner clubs are `exempt`. Only `createClub` needs Plus.
- People in a club are read with `FRIEND_SAFE_USER_COLUMNS` + `notBlockedSql`; leaderboard, roll call and totals go through `rankedMemberIds` / `clubAggregate`, which drop `workout_visibility = 'private'` members. The friends leaderboard is untouched: `scopeUserIds` is opt-in.
- Club pushes go only through `clubNotifications.ts` `send` (`allowedRecipients(..., "club")` + `run_clubs_v1` devices, never throws), called AFTER the transaction; `club_post` only to `post_alerts AND NOT muted` members and stays under the daily cap. Check: `clubs-check`.
- Club streak, records and awards come from `clubHighlights` (per-club cache, device-measured, since `joined_at`, private members out); it keeps `RANKED_KEPT` candidates so `getClubStats` picks the first one the viewer isn't blocked with — never cache per viewer, never serve a list.
- `seedOfficialClub` is insert-only (never syncs an existing row); `deleteUser` calls `releaseClubsOwnedBy` BEFORE its transaction; `clubs.avatar_url` is written only by `POST /clubs/:id/avatar`.
- Club feed: a share is a `club_posts` row and is LIVE only by `clubPostLiveSql` (club not archived, not staff-removed, author AND every live coauthor active members), judged at read. A post reaches non-friends only via `VIEWER_SHARES_CLUB_WITH_POST` inside `DIRECT_POST_ACCESS_SQL` and via `getClubFeed`; keep the two in agreement. Never add a club arm to `UNIFIED_FEED_SQL`/`getFeed`. Check: `clubs-check` § feed.
- Club Updates (`clubUpdatesService.ts`, `club_messages` + poll options/votes + replies): announcements, polls and pins are owner/admin (`staff_only`), a plain message also needs `clubs.members_can_post` (`posting_closed`); replies, votes and reports are every member's. Every read goes through `visibleAuthorSql` (blocks both ways, removed/banned members, the viewer's own reports); soft-delete only. Check: `club-updates-check`.
- A club message's picture is a bare `/uploads/posts/` path (signed via `signMediaUrlsDeep`, listed in `sweepOrphanedMedia`); validate with `parseMessage` + `assertCanPostMessage` BEFORE writing the file. Pushes `club_announcement` (not awaited, `lastAnnouncementPush`), `club_message` (`post_alerts` only), `club_reply` go only to `club_updates_v1` devices.
