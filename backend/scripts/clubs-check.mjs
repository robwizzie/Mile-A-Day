/**
 * Run Clubs check (docs/specs/run-clubs.md, phase 1): the Plus gate, the join
 * and owned limits, every join policy, the role table, bans and blocks, the
 * member-scoped leaderboard, stats, reports, account deletion and the official
 * club seed, the club feed (who a shared post reaches, and when it stops), the
 * club streak, records and weekly awards, and the four club pushes.
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/clubs-check.mjs
 */
import { PostgresService } from "../dist/services/DbService.js";
import * as clubs from "../dist/services/clubService.js";
import { getLeaderboard, periodStartDate } from "../dist/services/leaderboardService.js";
import { CLIENT_FEATURES } from "../dist/services/clientFeatures.js";
import { getUnifiedFeed, getFeedEntryForPost, visiblePostAuthor } from "../dist/services/postService.js";

const db = PostgresService.getInstance();
const q = (sql, params) => db.query(sql, params);

// P* are Plus members, F* are free.
const IDS = ["p1", "p2", "f1", "f2", "f3", "f4", "f5", "f6", "f7"].map((n) => `clubs-check-${n}`);
const [P1, P2, F1, F2, F3, F4, F5, F6, F7] = IDS;
const OFFICIAL_SLUG = "clubs-check-official";

let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"}  ${label} → ${JSON.stringify(actual)} (expected ${JSON.stringify(expected)})`);
}
/** The refusal code of a call, or "ok" when it went through. */
async function code(fn) {
  try {
    await fn();
    return "ok";
  } catch (e) {
    if (e instanceof clubs.ClubError) return e.code;
    throw e;
  }
}

async function cleanup() {
  await q(
    `DELETE FROM clubs WHERE slug = $2 OR created_by = ANY($1::text[])
       OR club_id IN (SELECT club_id FROM club_members WHERE user_id = ANY($1::text[]))`,
    [IDS, OFFICIAL_SLUG],
  );
  await q(`DELETE FROM user_blocks WHERE blocker_id = ANY($1::text[]) OR blocked_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM hype_log WHERE sender_id = ANY($1::text[]) OR target_id = ANY($1::text[])`, [IDS]);
  for (const t of ["in_app_notifications", "pending_notifications", "notification_log", "device_tokens"]) {
    await q(`DELETE FROM ${t} WHERE user_id = ANY($1::text[])`, [IDS]);
  }
  await q(`DELETE FROM friendships WHERE user_id = ANY($1::text[]) OR friend_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM posts WHERE user_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM workouts WHERE user_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM notification_settings WHERE user_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM plus_purchases WHERE user_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM users WHERE user_id = ANY($1::text[])`, [IDS]);
}

let wseq = 0;
async function workout(userId, daysAgo, miles) {
  await q(
    `INSERT INTO workouts (workout_id, user_id, distance, local_date, date, timezone_offset, workout_type,
                           device_end_date, calories, total_duration, source)
     VALUES ($1, $2, $3, CURRENT_DATE - $4::int, CURRENT_DATE - $4::int, 0, 'running',
             (CURRENT_DATE - $4::int) + interval '1 minute', 100, 1200, 'healthkit')`,
    [`clubs-check-w${++wseq}`, userId, miles, daysAgo],
  );
}
async function befriend(a, b) {
  for (const [x, y] of [[a, b], [b, a]]) {
    await q(`INSERT INTO friendships (user_id, friend_id, status) VALUES ($1, $2, 'accepted')`, [x, y]);
  }
}
async function post(userId, { onFeed = true, crew = [] } = {}) {
  const [row] = await q(
    `INSERT INTO posts (user_id, media_url, local_date, share_to_feed, share_to_story, is_auto)
     VALUES ($1, $2, CURRENT_DATE, $3, $4, FALSE) RETURNING post_id`,
    [userId, `/uploads/posts/${userId}-${++wseq}.jpg`, onFeed, !onFeed],
  );
  for (const uid of crew) {
    await q(`INSERT INTO post_coauthors (post_id, user_id, status) VALUES ($1, $2, 'accepted')`, [row.post_id, uid]);
  }
  return row.post_id;
}
const feedIds = async (viewer, clubId, limit = 20, before = null) =>
  (await clubs.getClubFeedPage(viewer, clubId, limit, before)).map((e) => e.id);
const base = (name, extra = {}) => ({ name, style: "anytime", activity: "both", join_policy: "open", ...extra });
const role = async (clubId, userId) =>
  (await q(`SELECT role, status FROM club_members WHERE club_id = $1 AND user_id = $2`, [clubId, userId]))[0] ?? null;
/** The club pushes a user has been sent, oldest first (the inbox row every send writes). */
const pushes = async (userId) =>
  (await q(`SELECT type FROM in_app_notifications WHERE user_id = $1 AND type LIKE 'club\\_%' ORDER BY created_at, id`, [userId])).map((r) => r.type);
const device = (userId, features) =>
  q(`INSERT INTO device_tokens (user_id, device_token, environment, client_features) VALUES ($1, $2, 'sandbox', $3)`, [userId, `tok-${userId}`, features]);
const daysAgoOf = async (isoDate) => (await q(`SELECT (CURRENT_DATE - $1::date)::int AS n`, [isoDate]))[0].n;
const act = (actor, clubId, target, action) => code(() => clubs.updateClubMember(actor, clubId, target, action));

async function main() {
  await cleanup();
  for (const id of IDS) {
    await q(
      `INSERT INTO users (user_id, apple_sub, email, username, first_name) VALUES ($1, $2, $3, $4, 'Club')`,
      [id, `sub-${id}`, `${id}@example.com`, id.replaceAll("-", "_")],
    );
  }
  for (const id of [P1, P2]) {
    await q(
      `INSERT INTO plus_purchases (original_transaction_id, user_id, product_id, transaction_id, kind, ownership, environment, purchased_at)
       VALUES ($1, $2, 'mad_plus_lifetime', $1, 'lifetime', 'PURCHASED', 'Sandbox', now())`,
      [`clubs-tx-${id}`, id],
    );
  }

  console.log("\n— create");
  check("a free member can't create a club", await code(() => clubs.createClub(F1, base("Free Club"))), "plus_required");
  check("our own name is reserved", await code(() => clubs.createClub(P1, base("MAD Run Club"))), "name_not_allowed");
  check("...however it is spaced", await code(() => clubs.createClub(P1, base("Mile-A-Day Fans"))), "name_not_allowed");
  check("a name needs 3 characters", await code(() => clubs.createClub(P1, base("ab"))), "name_too_short");
  check("an unknown tag is refused", await code(() => clubs.createClub(P1, base("Tagged", { tags: ["nope"] }))), "tags_invalid");
  check("a style is required", await code(() => clubs.createClub(P1, { name: "No Style", activity: "run", join_policy: "open" })), "style_required");

  const open = (await clubs.createClub(P1, base("Riverside Runners & Co.", { tags: ["social"] }))).club;
  check("the creator is the owner", open.viewer, { status: "active", role: "owner", muted: false, post_alerts: false });
  check("slug from the name", open.slug, "riverside-runners-and-co");
  check("share link", open.share_url, "https://mileaday.run/c/riverside-runners-and-co");
  check("community member cap", open.member_cap, clubs.CLUB_COMMUNITY_MEMBER_CAP);
  const twin = (await clubs.createClub(P2, base("Riverside Runners & Co."))).club;
  check("a second club of the same name gets its own slug", twin.slug, "riverside-runners-and-co-2");
  check("found by slug, any case", (await clubs.getClub(F1, { slug: "Riverside-Runners-And-Co" })).club.club_id, open.club_id);

  const request = (await clubs.createClub(P1, base("Ask First", { join_policy: "request" }))).club;
  check("a third owned club is refused", await code(() => clubs.createClub(P1, base("One Too Many"))), "owned_limit");
  const closed = (await clubs.createClub(P2, base("Invite Only", { join_policy: "invite_only", visibility: "unlisted" }))).club;

  console.log("\n— join limits");
  check("a free member joins an open club", (await clubs.joinClub(F1, open.club_id)).status, "active");
  check("joining again changes nothing", (await clubs.joinClub(F1, open.club_id)).status, "active");
  let refusal;
  try {
    await clubs.joinClub(F1, twin.club_id);
  } catch (e) {
    refusal = { code: e.code, ...e.extra };
  }
  check("a second club needs Plus", refusal, { code: "join_limit", limit: 1, joined: 1, plus_required: true });
  check("a request counts against the limit too", await code(() => clubs.joinClub(F1, request.club_id)), "join_limit");

  await clubs.seedOfficialClub({ slug: OFFICIAL_SLUG, name: "Check Official", description: "x", owners: ["CLUBS_CHECK_P1", "clubs_check_f7"] });
  const official = (await clubs.getClub(F1, { slug: OFFICIAL_SLUG })).club;
  check("the official club is seeded", [official.is_official, official.member_cap, official.join_policy, official.member_count], [true, null, "open", 2]);
  check("...with both owners", (await clubs.getClub(F1, { slug: OFFICIAL_SLUG })).owners.map((o) => o.user_id), [P1, F7]);
  check("seeding again does nothing", await clubs.seedOfficialClub({ slug: OFFICIAL_SLUG, name: "Changed", description: "y", owners: ["clubs_check_p2"] }), false);
  check("a seed with no known owner is skipped", await clubs.seedOfficialClub({ slug: "clubs-check-none", name: "None", description: "", owners: ["nobody-here"] }), false);
  check("the official club doesn't count toward the limit", (await clubs.joinClub(F1, official.club_id)).status, "active");
  check("owning it doesn't count toward owned clubs", (await clubs.getLimits(P1)).owned, 2);
  check("it can't be archived", await code(() => clubs.archiveClub(P1, official.club_id)), "official_club");
  const limits = await clubs.getLimits(F1);
  check("limits for a free member", [limits.is_plus, limits.joined, limits.join_limit, limits.can_create], [false, 1, 1, false]);

  console.log("\n— request to join");
  check("a request waits", (await clubs.joinClub(F2, request.club_id)).status, "pending");
  check("a pending member isn't a member", await code(() => clubs.listClubMembers(F2, request.club_id, 25, 0)), "members_only");
  check("the owner sees the request", (await clubs.listClubRequests(P1, request.club_id)).requests.map((r) => r.user_id), [F2]);
  check("a stranger can't approve", await act(F3, request.club_id, F2, "approve"), "members_only");
  check("the owner approves", await act(P1, request.club_id, F2, "approve"), "ok");
  check("...and they are in", await role(request.club_id, F2), { role: "member", status: "active" });
  await clubs.joinClub(F3, request.club_id);
  check("a declined request is closed", [await act(P1, request.club_id, F3, "decline"), (await role(request.club_id, F3)).status], ["ok", "removed"]);
  check("...and they may ask again", (await clubs.joinClub(F3, request.club_id)).status, "pending");
  // F3 joins another club while the request waits, so approval would break the limit.
  await clubs.leaveClub(F3, request.club_id);
  await clubs.joinClub(F3, request.club_id);
  await q(`INSERT INTO club_members (club_id, user_id, role, status, joined_at) VALUES ($1, $2, 'member', 'active', now())`, [twin.club_id, F3]);
  check("approval re-checks the member's limit", await act(P1, request.club_id, F3, "approve"), "member_at_limit");
  await clubs.leaveClub(F3, request.club_id);

  console.log("\n— invites");
  check("an invite-only club refuses a walk-in", await code(() => clubs.joinClub(F4, closed.club_id)), "invite_only");
  check("only a friend can be invited", await code(() => clubs.inviteToClub(P2, closed.club_id, F4)), "not_a_friend");
  await befriend(P2, F4);
  check("the owner invites a friend", (await clubs.inviteToClub(P2, closed.club_id, F4)).status, "invited");
  check("the invite shows in their clubs", (await clubs.listMyClubs(F4)).clubs.map((c) => [c.club_id, c.viewer.status]), [[closed.club_id, "invited"]]);
  check("an unlisted club still opens from its link for them", (await clubs.getClub(F4, { clubId: closed.club_id })).club.viewer.status, "invited");
  check("the invited friend joins", (await clubs.joinClub(F4, closed.club_id)).status, "active");
  await befriend(F4, F5);
  check("a member can't invite unless the club allows it", await code(() => clubs.inviteToClub(F4, closed.club_id, F5)), "not_allowed");
  await clubs.updateClub(P2, closed.club_id, { members_can_invite: true });
  check("...and can once it does", (await clubs.inviteToClub(F4, closed.club_id, F5)).status, "invited");
  await clubs.leaveClub(F5, closed.club_id);
  check("turning an invite down clears it", (await role(closed.club_id, F5)).status, "left");
  await q(`INSERT INTO user_blocks (blocker_id, blocked_id) VALUES ($1, $2)`, [F5, F4]);
  check("a blocked friend can't be invited", await code(() => clubs.inviteToClub(F4, closed.club_id, F5)), "not_a_friend");
  await q(`DELETE FROM user_blocks WHERE blocker_id = $1`, [F5]);

  console.log("\n— roles");
  for (const id of [F5, F6]) await clubs.joinClub(id, open.club_id);
  check("a member can't make an admin", await act(F1, open.club_id, F5, "make_admin"), "not_allowed");
  check("the owner makes two admins", [await act(P1, open.club_id, F1, "make_admin"), await act(P1, open.club_id, F5, "make_admin")], ["ok", "ok"]);
  check("an admin can't remove another admin", await act(F1, open.club_id, F5, "remove"), "not_allowed");
  check("an admin can't remove the owner", await act(F1, open.club_id, P1, "remove"), "not_allowed");
  check("an admin can't ban the owner", await act(F1, open.club_id, P1, "ban"), "not_allowed");
  check("an admin can't edit the club", await code(() => clubs.updateClub(F1, open.club_id, { name: "Hijacked" })), "not_allowed");
  check("an admin can't add an owner", await act(F1, open.club_id, F5, "make_owner"), "not_allowed");
  check("an admin removes a member", [await act(F1, open.club_id, F6, "remove"), (await role(open.club_id, F6)).status], ["ok", "removed"]);
  check("a removed member may rejoin", (await clubs.joinClub(F6, open.club_id)).status, "active");
  check("an admin bans a member", [await act(F1, open.club_id, F6, "ban"), (await role(open.club_id, F6)).status], ["ok", "banned"]);
  check("a banned member can't rejoin", await code(() => clubs.joinClub(F6, open.club_id)), "banned");
  check("...and no longer sees the club when browsing", (await clubs.browseClubs(F6, { limit: 50, offset: 0 })).clubs.some((c) => c.club_id === open.club_id), false);
  check("the owner removes an admin", await act(P1, open.club_id, F5, "remove"), "ok");
  check("nobody acts on themself", await act(P1, open.club_id, P1, "remove"), "action_invalid");
  check("an unknown action is refused", await act(P1, open.club_id, F1, "promote"), "action_invalid");

  console.log("\n— owners");
  check("the last owner can't leave", await code(() => clubs.leaveClub(P1, open.club_id)), "last_owner");
  check("...or step down", await act(P1, open.club_id, P1, "step_down"), "last_owner");
  check("a co-owner needs no Plus", [await act(P1, open.club_id, F1, "make_owner"), await role(open.club_id, F1)], ["ok", { role: "owner", status: "active" }]);
  check("a co-owner can't remove the creator", await act(F1, open.club_id, P1, "remove_owner"), "not_allowed");
  check("the creator can remove a co-owner", [await act(P1, open.club_id, F1, "remove_owner"), (await role(open.club_id, F1)).role], ["ok", "admin"]);
  await act(P1, open.club_id, F1, "make_owner");
  check("an owner steps down to admin", [await act(F1, open.club_id, F1, "step_down"), (await role(open.club_id, F1)).role], ["ok", "admin"]);
  // P2 owns two clubs already, so can't be handed a third.
  await clubs.joinClub(P2, open.club_id);
  check("a co-owner at their owned limit is refused", await act(P1, open.club_id, P2, "make_owner"), "member_owned_limit");
  await q(
    `INSERT INTO club_members (club_id, user_id, role, status, joined_at)
     SELECT $1, u, 'owner', 'active', now() FROM unnest($2::text[]) AS u
     ON CONFLICT (club_id, user_id) DO UPDATE SET role = 'owner', status = 'active'`,
    [open.club_id, [F2, F3, F4, F7]],
  );
  check("a sixth owner is refused", await act(P1, open.club_id, F1, "make_owner"), "owner_limit");
  await q(`UPDATE club_members SET role = 'member' WHERE club_id = $1 AND user_id = ANY($2::text[])`, [open.club_id, [F2, F3, F4, F7]]);

  console.log("\n— people and blocks");
  const list = await clubs.listClubMembers(F1, open.club_id, 50, 0);
  check("owner first, then admins", list.members.slice(0, 2).map((m) => [m.user_id, m.role]), [[P1, "owner"], [F1, "admin"]]);
  check("no email in a member row", [...new Set(list.members.map((m) => m.email))], [""]);
  check("a non-member can't list members", await code(() => clubs.listClubMembers(F6, open.club_id, 25, 0)), "members_only");
  await q(`INSERT INTO user_blocks (blocker_id, blocked_id) VALUES ($1, $2)`, [F2, F1]);
  check("a block hides them from each other's list", [
    (await clubs.listClubMembers(F1, open.club_id, 50, 0)).members.some((m) => m.user_id === F2),
    (await clubs.listClubMembers(F2, open.club_id, 50, 0)).members.some((m) => m.user_id === F1),
  ], [false, false]);

  console.log("\n— leaderboard and stats");
  await workout(P1, 0, 3);
  await workout(F1, 0, 1);
  await workout(F2, 0, 5);
  await workout(F3, 0, 0.5);
  await workout(F4, 12, 9); // before joining: counts for nothing in the club
  await q(`INSERT INTO notification_settings (user_id, workout_visibility) VALUES ($1, 'private')`, [F7]);
  await workout(F7, 0, 20);
  clubs.clearClubStatsCache();
  const board = await clubs.getClubLeaderboard(P1, open.club_id, "miles_total", "week", 25, 0);
  check("members rank together, friends or not", board.entries.map((e) => [e.user_id, e.value]), [[F2, 5], [P1, 3], [F1, 1], [F3, 0.5]]);
  check("a private member is left out", board.entries.some((e) => e.user_id === F7), false);
  check("a blocked member is left out for the blocker", (await clubs.getClubLeaderboard(F1, open.club_id, "miles_total", "week", 25, 0)).entries.some((e) => e.user_id === F2), false);
  check("the friends leaderboard is still friends only", (await getLeaderboard({ metric: "miles_total", period: "week", userId: P1, limit: 25, offset: 0 })).entries.map((e) => e.user_id), [P1]);
  check("a non-member gets no leaderboard", await code(() => clubs.getClubLeaderboard(F6, open.club_id, "miles_total", "week", 25, 0)), "members_only");
  const stats = await clubs.getClubStats(P1, open.club_id);
  // Counted: P1, P2, F1, F2, F3, F4 (F7 is private). Done today: P1, F1, F2.
  check("roll call counts who got their mile", [stats.roll_call.done, stats.roll_call.of, stats.roll_call.viewer_done], [3, 6, true]);
  check("...with their faces", stats.roll_call.faces.map((f) => f.user_id).sort(), [F1, F2, P1].sort());
  check("club miles count from the day each member joined", stats.miles, { week: 9.5, month: 9.5, since_joining: 9.5 });
  check("a blocked member's face is hidden", (await clubs.getClubStats(F1, open.club_id)).roll_call.faces.map((f) => f.user_id).sort(), [F1, P1].sort());

  console.log("\n— streak, records, awards");
  check("a club streak counts back from today", clubs.clubStreakFrom(["2026-03-04", "2026-03-03", "2026-03-02", "2026-02-27"], "2026-03-04"), 3);
  check("...or from yesterday", clubs.clubStreakFrom(["2026-03-03", "2026-03-02"], "2026-03-04"), 2);
  check("...and is over after a missed day", clubs.clubStreakFrom(["2026-03-02", "2026-03-01"], "2026-03-04"), 0);
  check("the club has a one day streak", stats.club_streak, { days: 1, at_least: false });
  check("the longest workout holds the record", [stats.records.longest_workout.user.user_id, stats.records.longest_workout.value], [F2, 5]);
  check("...the next one, for someone blocked", (await clubs.getClubStats(F1, open.club_id)).records.longest_workout.user.user_id, P1);
  check("no record without a mile split", stats.records.fastest_mile, null);
  check("nobody has earned last week's awards yet", [stats.awards.most_miles, stats.awards.biggest_jump, stats.awards.early_bird, stats.awards.most_hype], [null, null, null, null]);
  const split = (userId, pace) =>
    q(`INSERT INTO workout_splits (workout_id, split_number, split_duration, split_distance, split_pace)
       SELECT workout_id, 1, $2, 1, $2 FROM workouts WHERE user_id = $1 AND local_date = CURRENT_DATE`, [userId, pace]);
  await split(F1, 420);
  await split(P1, 480);
  await split(F2, 60); // faster than anyone runs: not a record
  // Last week and the one before, for members who were already in the club then.
  const weekStart = (() => {
    const d = new Date(`${periodStartDate("week")}T00:00:00Z`);
    d.setUTCDate(d.getUTCDate() - 7);
    return d.toISOString().slice(0, 10);
  })();
  const lw = await daysAgoOf(weekStart); // days ago of last week's Sunday
  await q(`UPDATE club_members SET joined_at = now() - interval '30 days' WHERE club_id = $1 AND user_id = ANY($2::text[])`, [open.club_id, [P1, F1, F2, F3]]);
  await workout(P1, lw - 1, 4);
  await workout(P1, lw + 6, 2); // the week before: a jump of 2
  await workout(F1, lw - 2, 6);
  await workout(F1, lw + 5, 5.5); // a jump of 0.5
  await workout(F2, lw - 1, 10);
  await q(`UPDATE workouts SET source = 'manual' WHERE user_id = $1 AND distance = 10`, [F2]); // typed in: counts for nothing
  await workout(F3, lw - 1, 1.5);
  await workout(F3, lw - 3, 1.5); // no week before, so no jump
  await q(`UPDATE workouts SET device_end_date = local_date + interval '6 hours' WHERE user_id = $1 AND distance = 1.5`, [F3]); // two 5:40am starts
  const hype = (from, to, n) =>
    q(`INSERT INTO hype_log (sender_id, target_id, created_at, context_type, context_id) VALUES ($1, $2, $3::date + interval '36 hours', 'mile', $4)`, [from, to, weekStart, `clubs-check-${n}`]);
  await hype(P1, F1, 1);
  await hype(P1, F3, 2);
  await hype(F1, P1, 3);
  await hype(F3, F6, 4); // F6 is banned: not a hype for a clubmate
  clubs.clearClubStatsCache();
  const high = await clubs.getClubStats(P1, open.club_id);
  const who = (a) => (a ? [a.user.user_id, a.value] : null);
  check("the fastest plausible mile holds the record", who(high.records.fastest_mile), [F1, 420]);
  check("a typed-in distance holds no record", who(high.records.longest_workout), [F1, 6]);
  check("the awards are for last week", [high.awards.week_starts_on, await daysAgoOf(high.awards.week_ends_on)], [weekStart, lw - 6]);
  check("most miles", who(high.awards.most_miles), [F1, 6]);
  check("biggest jump over the week before", who(high.awards.biggest_jump), [P1, 2]);
  check("early bird", who(high.awards.early_bird), [F3, 2]);
  check("most hype for clubmates", who(high.awards.most_hype), [P1, 2]);
  check("an award names a person, without their email", [typeof high.awards.most_miles.user.username, high.awards.most_miles.user.email ?? ""], ["string", ""]);
  check("a non-member gets no stats", await code(() => clubs.getClubStats(F6, open.club_id)), "members_only");

  console.log("\n— pushes");
  // `request`: P1 owner, F2 member. `closed`: P2 owner, F4 member, members may invite. F5 is in no club.
  const NEW = [CLIENT_FEATURES.runClubsV1];
  for (const id of [P1, F1, F4, F5]) await device(id, NEW);
  await device(F3, ["some_older_feature"]); // a build from before Run Clubs
  await clubs.setClubNotifications(P1, request.club_id, { muted: true });
  await clubs.joinClub(F5, request.club_id);
  check("a muted owner isn't told about a request", await pushes(P1), []);
  await clubs.leaveClub(F5, request.club_id);
  await clubs.setClubNotifications(P1, request.club_id, { muted: false });
  await clubs.joinClub(F5, request.club_id);
  check("a join request reaches the owner", await pushes(P1), ["club_join_request"]);
  check("...and not a plain member", await pushes(F2), []);
  await act(P1, request.club_id, F5, "approve");
  check("approval reaches the new member", await pushes(F5), ["club_request_approved"]);
  await clubs.leaveClub(F5, request.club_id);
  await clubs.inviteToClub(F4, closed.club_id, F5);
  check("an invite reaches the friend", await pushes(F5), ["club_request_approved", "club_invite"]);
  await clubs.leaveClub(F5, closed.club_id);
  await q(
    `INSERT INTO notification_settings (user_id, club_notifications_enabled) VALUES ($1, FALSE)
     ON CONFLICT (user_id) DO UPDATE SET club_notifications_enabled = FALSE`,
    [F5],
  );
  await clubs.inviteToClub(F4, closed.club_id, F5);
  check("...unless they turned club pushes off", (await pushes(F5)).length, 2);
  await clubs.leaveClub(F5, closed.club_id);
  await q(`DELETE FROM notification_settings WHERE user_id = $1`, [F5]);
  check("post alerts start off", (await clubs.getClub(F1, { clubId: open.club_id })).club.viewer.post_alerts, false);
  check("a bad notification setting is refused", await code(() => clubs.setClubNotifications(F1, open.club_id, { post_alerts: "yes" })), "notifications_invalid");
  check("a non-member has no notification settings", await code(() => clubs.setClubNotifications(F6, open.club_id, { muted: true })), "members_only");
  for (const id of [F1, F3, F4]) await clubs.setClubNotifications(id, open.club_id, { post_alerts: true });
  await clubs.setClubNotifications(F4, open.club_id, { muted: true });
  check("post alerts are saved", (await clubs.getClub(F1, { clubId: open.club_id })).club.viewer.post_alerts, true);
  const alerted = await post(P1);
  await clubs.sharePostToClub(P1, open.club_id, alerted);
  await clubs.sharePostToClub(P1, open.club_id, alerted);
  check("a new post reaches a member who asked, once", await pushes(F1), ["club_post"]);
  check("...not a build from before Run Clubs", await pushes(F3), []);
  check("...not a member who muted the club", await pushes(F4), []);
  check("...and never the author", (await pushes(P1)).includes("club_post"), false);
  check("a club push carries the club and the post", (await q(`SELECT data FROM in_app_notifications WHERE user_id = $1 AND type = 'club_post'`, [F1]))[0].data, { club_id: open.club_id, post_id: alerted, user_id: P1 });
  await clubs.removePostFromClub(P1, open.club_id, alerted);
  await q(`DELETE FROM posts WHERE post_id = $1`, [alerted]);
  for (const id of [F1, F3, F4]) await clubs.setClubNotifications(id, open.club_id, { post_alerts: false, muted: false });

  console.log("\n— feed");
  // In `open`: P1 owner, F1 admin, P2 F2 F3 F4 F7 members. F2 has blocked F1. F7 is private.
  const club = open.club_id;
  const f2Post = await post(F2);
  check("a non-friend can't open a post before it is shared", await visiblePostAuthor(P1, f2Post), null);
  check("only the author can share a post", await code(() => clubs.sharePostToClub(P1, club, f2Post)), "post_not_found");
  check("a non-member can't share into the club", await code(async () => clubs.sharePostToClub(F5, club, await post(F5))), "members_only");
  check("a story-only post can't be shared", await code(async () => clubs.sharePostToClub(F2, club, await post(F2, { onFeed: false }))), "post_not_on_feed");
  check("a private account can't share", await code(async () => clubs.sharePostToClub(F7, club, await post(F7))), "author_private");
  check("a bad post id is refused", await code(() => clubs.sharePostToClub(F2, club, "nope")), "post_not_found");
  check("the author shares it", await code(() => clubs.sharePostToClub(F2, club, f2Post)), "ok");
  check("sharing twice changes nothing", [await code(() => clubs.sharePostToClub(F2, club, f2Post)), (await q(`SELECT COUNT(*)::int AS n FROM club_posts WHERE post_id = $1`, [f2Post]))[0].n], ["ok", 1]);
  check("a member who isn't a friend sees it in the club", await feedIds(P1, club), [f2Post]);
  const entry = (await clubs.getClubFeedPage(P1, club, 20, null))[0];
  check("...as a normal feed card", [entry.kind, entry.user_id, entry.media_url.startsWith("/uploads/posts/"), typeof entry.cursor], ["post", F2, true, "string"]);
  check("...and can open, hype and comment on it", [await visiblePostAuthor(P1, f2Post), (await getFeedEntryForPost(P1, f2Post))?.id], [F2, f2Post]);
  check("it stays out of that member's friends feed", (await getUnifiedFeed(P1, 20, null)).some((e) => e.id === f2Post), false);
  check("a non-member can't read the feed", await code(() => feedIds(F5, club)), "members_only");
  check("...or open the post", await visiblePostAuthor(F5, f2Post), null);
  check("a blocked member sees neither", [await feedIds(F1, club), await visiblePostAuthor(F1, f2Post)], [[], null]);
  check("the author sees where it is shared", await clubs.listClubsForPost(F2, f2Post), { clubs: [{ club_id: club, removed: false }] });
  check("nobody else does", await clubs.listClubsForPost(P1, f2Post), { clubs: [] });

  const strangerCrew = await post(F3, { crew: [F5] });
  check("a post with someone outside the club can't be shared", await code(() => clubs.sharePostToClub(F3, club, strangerCrew)), "crew_not_in_club");
  check("...and leaves no row behind", (await q(`SELECT COUNT(*)::int AS n FROM club_posts WHERE post_id = $1`, [strangerCrew]))[0].n, 0);
  const crewPost = await post(F3, { crew: [F4] });
  await new Promise((r) => setTimeout(r, 15));
  check("a post whose crew is all in the club can", await code(() => clubs.sharePostToClub(F3, club, crewPost)), "ok");
  await new Promise((r) => setTimeout(r, 15));
  const p1Post = await post(P1);
  await clubs.sharePostToClub(P1, club, p1Post);
  check("newest share first", await feedIds(P1, club), [p1Post, crewPost, f2Post]);
  const page1 = await clubs.getClubFeedPage(P1, club, 2, null);
  check("the cursor pages on", await feedIds(P1, club, 2, page1[1].cursor), [f2Post]);
  await clubs.leaveClub(F4, club);
  check("a crew member leaving takes the post out", [await feedIds(P1, club), await visiblePostAuthor(P1, crewPost)], [[p1Post, f2Post], null]);
  await q(`UPDATE club_members SET status = 'active' WHERE club_id = $1 AND user_id = $2`, [club, F4]);
  check("...and it is back when they return", (await feedIds(P1, club)).includes(crewPost), true);

  check("a member can't remove someone else's post", await code(() => clubs.removePostFromClub(F3, club, p1Post)), "not_allowed");
  check("an admin removes a member's post", [await code(() => clubs.removePostFromClub(F1, club, crewPost)), (await feedIds(P1, club)).includes(crewPost)], ["ok", false]);
  check("...and it can't be shared back", await code(() => clubs.sharePostToClub(F3, club, crewPost)), "removed_by_club");
  check("...nor cleared by its author", await code(() => clubs.removePostFromClub(F3, club, crewPost)), "removed_by_club");
  check("the post itself is untouched", (await q(`SELECT deleted_at FROM posts WHERE post_id = $1`, [crewPost]))[0].deleted_at, null);
  check("the author un-shares their own", [await code(() => clubs.removePostFromClub(P1, club, p1Post)), await feedIds(P1, club)], ["ok", [f2Post]]);
  check("...and may share it again", [await code(() => clubs.sharePostToClub(P1, club, p1Post)), (await feedIds(F2, club))[0]], ["ok", p1Post]);
  await clubs.updateClubMember(P1, club, F2, "remove");
  check("a removed member's posts leave with them", [await feedIds(P1, club), await visiblePostAuthor(P1, f2Post)], [[p1Post], null]);
  await q(`UPDATE club_members SET status = 'active' WHERE club_id = $1 AND user_id = $2`, [club, F2]);
  await q(`UPDATE posts SET deleted_at = now() WHERE post_id = $1`, [p1Post]);
  check("a deleted post leaves the club feed", await feedIds(F3, club), [f2Post]);

  console.log("\n— caps, reports, archive");
  await q(`UPDATE clubs SET member_cap = (SELECT COUNT(*) FROM club_members WHERE club_id = $1 AND status = 'active') WHERE club_id = $1`, [twin.club_id]);
  check("a full club refuses a join", await code(() => clubs.joinClub(F5, twin.club_id)), "club_full");
  check("a bad report reason is refused", await code(() => clubs.reportClub(F5, open.club_id, "boring", null)), "reason_invalid");
  await clubs.reportClub(F5, open.club_id, "spam", "  too many posts  ");
  await clubs.reportClub(F5, open.club_id, "harassment", null);
  check("one report per person per club", await q(`SELECT reason, details FROM club_reports WHERE club_id = $1`, [open.club_id]), [{ reason: "spam", details: "too many posts" }]);
  check("a community club hides its coordinates from non-members", await (async () => {
    await clubs.updateClub(P2, closed.club_id, { home_label: "Riverside Park", home_lat: 40.1, home_lng: -75.2 });
    const out = (await clubs.getClub(F6, { clubId: closed.club_id })).club;
    const inn = (await clubs.getClub(F4, { clubId: closed.club_id })).club;
    return [out.home_lat, out.home_label, inn.home_lat];
  })(), [null, "Riverside Park", 40.1]);
  check("an unlisted club isn't in browse", (await clubs.browseClubs(F5, { limit: 50, offset: 0 })).clubs.some((c) => c.club_id === closed.club_id), false);
  check("browse puts the official club first", (await clubs.browseClubs(F5, { q: "check official", limit: 50, offset: 0 })).clubs.map((c) => c.slug), [OFFICIAL_SLUG]);
  await clubs.archiveClub(P1, request.club_id);
  check("an archived club is gone for outsiders", await code(() => clubs.getClub(F5, { clubId: request.club_id })), "club_not_found");
  check("...and frees an owned slot", (await clubs.getLimits(P1)).owned, 1);

  console.log("\n— account deletion");
  // `open`: P1 is the only owner, F1 an admin. `closed`: P2 is the only owner, F4 a member.
  await clubs.releaseClubsOwnedBy(P1);
  check("the longest-standing admin takes over", (await role(open.club_id, F1)).role, "owner");
  await clubs.releaseClubsOwnedBy(P2);
  check("with no admin, the longest-standing member does", (await role(closed.club_id, F4)).role, "owner");
  const solo = (await clubs.createClub(P1, base("Just Me"))).club;
  await clubs.releaseClubsOwnedBy(P1);
  check("an empty club is archived", (await q(`SELECT archived_at IS NOT NULL AS a FROM clubs WHERE club_id = $1`, [solo.club_id]))[0].a, true);
  // The real deletion (`deleteUser`) clears these itself; they have no cascade.
  for (const t of ["in_app_notifications", "pending_notifications", "notification_log", "device_tokens"]) {
    await q(`DELETE FROM ${t} WHERE user_id = $1`, [P1]);
  }
  await q(`DELETE FROM hype_log WHERE sender_id = $1 OR target_id = $1`, [P1]);
  await q(`DELETE FROM users WHERE user_id = $1`, [P1]);
  check("the user's memberships go with the account", (await q(`SELECT COUNT(*)::int AS n FROM club_members WHERE user_id = $1`, [P1]))[0].n, 0);
  check("...and the club survives", (await q(`SELECT created_by FROM clubs WHERE club_id = $1`, [open.club_id]))[0].created_by, null);

  await cleanup();
  console.log(failures === 0 ? "clubs-check: all assertions passed" : `clubs-check: ${failures} FAILED`);
  process.exit(failures === 0 ? 0 : 1);
}

main().catch(async (err) => {
  console.error(err);
  await cleanup().catch(() => {});
  process.exit(1);
});
