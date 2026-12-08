/**
 * Club Updates check (docs/specs/run-clubs.md § Updates): who may post a
 * message, an announcement or a poll, what a member sees (blocks, removed
 * members, their own reports), votes, replies, pins, deletes, reports and the
 * three pushes.
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/club-updates-check.mjs
 */
import { PostgresService } from "../dist/services/DbService.js";
import * as clubs from "../dist/services/clubService.js";
import * as updates from "../dist/services/clubUpdatesService.js";
import * as notify from "../dist/services/clubNotifications.js";
import { CLIENT_FEATURES } from "../dist/services/clientFeatures.js";
import { sweepOrphanedMedia } from "../dist/cron/storiesCron.js";
import fs from "fs";
import path from "path";

const db = PostgresService.getInstance();
const q = (sql, params) => db.query(sql, params);

// OWNER is a Plus member (a club needs one); the rest are free.
const IDS = ["owner", "admin", "m1", "m2", "m3", "out"].map((n) => `club-updates-check-${n}`);
const [OWNER, ADMIN, M1, M2, M3, OUT] = IDS;

let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures++;
  console.log(`${ok ? "ok  " : "FAIL"}  ${label} → ${JSON.stringify(actual)} (expected ${JSON.stringify(expected)})`);
}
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
  await q(`DELETE FROM clubs WHERE created_by = ANY($1::text[])
       OR club_id IN (SELECT club_id FROM club_members WHERE user_id = ANY($1::text[]))`, [IDS]);
  await q(`DELETE FROM user_blocks WHERE blocker_id = ANY($1::text[]) OR blocked_id = ANY($1::text[])`, [IDS]);
  for (const t of ["in_app_notifications", "pending_notifications", "notification_log", "device_tokens"]) {
    await q(`DELETE FROM ${t} WHERE user_id = ANY($1::text[])`, [IDS]);
  }
  await q(`DELETE FROM notification_settings WHERE user_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM plus_purchases WHERE user_id = ANY($1::text[])`, [IDS]);
  await q(`DELETE FROM users WHERE user_id = ANY($1::text[])`, [IDS]);
}

const pushes = async (userId) =>
  (await q(`SELECT type FROM in_app_notifications WHERE user_id = $1 AND type LIKE 'club\\_%' ORDER BY created_at, id`, [userId])).map((r) => r.type);
const device = (userId, features) =>
  q(`INSERT INTO device_tokens (user_id, device_token, environment, client_features) VALUES ($1, $2, 'sandbox', $3)`, [userId, `tok-${userId}`, features]);
const msg = (body, extra = {}) => updates.parseMessage({ body, ...extra }, false);
const post = async (userId, clubId, body, extra = {}, image = null) =>
  (await updates.createClubMessage(userId, clubId, updates.parseMessage({ body, ...extra }, image !== null), image)).message;
const list = async (viewer, clubId, limit = 20, before = null) => updates.listClubMessages(viewer, clubId, limit, before);
const bodies = async (viewer, clubId) => (await list(viewer, clubId)).items.map((m) => m.body);
const parseCode = (input, hasImage = false) => code(async () => updates.parseMessage(input, hasImage));

async function main() {
  await cleanup();
  for (const id of IDS) {
    await q(
      `INSERT INTO users (user_id, apple_sub, email, username, first_name) VALUES ($1, $2, $3, $4, $5)`,
      [id, `sub-${id}`, `${id}@example.com`, id.replaceAll("-", "_"), id.split("-").pop()],
    );
  }
  await q(
    `INSERT INTO plus_purchases (original_transaction_id, user_id, product_id, transaction_id, kind, ownership, environment, purchased_at)
     VALUES ($1, $2, 'mad_plus_lifetime', $1, 'lifetime', 'PURCHASED', 'Sandbox', now())`,
    [`club-updates-tx`, OWNER],
  );
  const club = (await clubs.createClub(OWNER, { name: "Updates Check Club", style: "in_person", activity: "run", join_policy: "open" })).club;
  const C = club.club_id;
  check("a new club lets members post", club.members_can_post, true);
  for (const id of [ADMIN, M1, M2, M3]) await clubs.joinClub(id, C);
  await clubs.updateClubMember(OWNER, C, ADMIN, "make_admin");

  console.log("\n— input");
  check("words or a picture are required", await parseCode({ body: "  " }), "body_required");
  check("a picture alone is enough", await parseCode({ body: "" }, true), "ok");
  check("an unknown kind is refused", await parseCode({ body: "x", kind: "shout" }), "kind_invalid");
  check("a notice needs an announcement", await parseCode({ body: "x", notice: "cancelled" }), "notice_invalid");
  check("an unknown notice is refused", await parseCode({ body: "x", kind: "announcement", notice: "moved" }), "notice_invalid");
  check("a poll needs a question", await parseCode({ kind: "poll", poll_options: ["a", "b"] }, true), "body_required");
  check("a poll needs two options", await parseCode({ body: "Where?", kind: "poll", poll_options: ["a"] }), "poll_options_too_few");
  check("...at most six", await parseCode({ body: "Where?", kind: "poll", poll_options: ["a", "b", "c", "d", "e", "f", "g"] }), "poll_options_too_many");
  check("...all different", await parseCode({ body: "Where?", kind: "poll", poll_options: ["Park", "park"] }), "poll_options_duplicate");
  check("...none empty", await parseCode({ body: "Where?", kind: "poll", poll_options: ["Park", " "] }), "poll_options_invalid");
  check("a multipart form's options arrive as text", updates.parseMessage({ body: "Where?", kind: "poll", poll_options: '["Park","Track"]', poll_multi: "true" }, false).pollOptions, ["Park", "Track"]);
  check("a poll can't close in the past", await parseCode({ body: "Where?", kind: "poll", poll_options: ["a", "b"], poll_closes_at: "2020-01-01T00:00:00Z" }), "poll_closes_invalid");
  check("a message over the limit is refused", await parseCode({ body: "x".repeat(updates.CLUB_MESSAGE_MAX + 1) }), "body_too_long");

  console.log("\n— who may post");
  const hello = await post(M1, C, "Anyone running Saturday?");
  check("a member posts a message", [hello.kind, hello.is_self, hello.author.role, hello.can_delete, hello.can_pin], ["message", true, "member", true, false]);
  check("a member can't announce", await code(() => updates.createClubMessage(M1, C, msg("Listen up", { kind: "announcement" }), null)), "staff_only");
  check("...or run a poll", await code(() => updates.createClubMessage(M1, C, msg("Where?", { kind: "poll", poll_options: ["a", "b"] }), null)), "staff_only");
  check("a stranger can't post", await code(() => updates.createClubMessage(OUT, C, msg("hi"), null)), "members_only");
  check("...or read", await code(() => list(OUT, C)), "members_only");
  await clubs.updateClub(OWNER, C, { members_can_post: false });
  check("posting can be closed to members", await code(() => updates.createClubMessage(M1, C, msg("hi again"), null)), "posting_closed");
  check("...the app is told", (await list(M1, C)).can_post, false);
  check("...staff still post", await code(() => updates.createClubMessage(ADMIN, C, msg("Admin here"), null)), "ok");
  check("...and members still reply", await code(() => updates.addClubReply(M1, C, hello.message_id, "Still here")), "ok");
  await clubs.updateClub(OWNER, C, { members_can_post: true });
  const flags = await list(ADMIN, C);
  check("an admin may post and announce", [flags.can_post, flags.can_announce], [true, true]);
  check("a member may post, not announce", [(await list(M1, C)).can_post, (await list(M1, C)).can_announce], [true, false]);

  console.log("\n— announcements and pictures");
  const cancelled = await post(OWNER, C, "Storm coming. See you Thursday.", { kind: "announcement", notice: "cancelled" });
  check("an announcement carries its notice", [cancelled.kind, cancelled.notice, cancelled.author.role], ["announcement", "cancelled", "owner"]);
  const flyer = await post(ADMIN, C, "", { kind: "announcement" }, { url: "/uploads/posts/club-updates-check-flyer.jpg", aspect: 0.75 });
  check("a picture needs no words", [flyer.body, flyer.image_url, flyer.image_aspect], ["", "/uploads/posts/club-updates-check-flyer.jpg", 0.75]);
  check("newest first", (await bodies(M2, C)).slice(0, 3), ["", "Storm coming. See you Thursday.", "Admin here"]);

  console.log("\n— polls");
  const closes = new Date(Date.now() + 3 * 86_400_000).toISOString();
  const poll = await post(OWNER, C, "Where do we meet Saturday?", { kind: "poll", poll_options: ["Riverside lot", "The track", "Coffee shop"], poll_closes_at: closes });
  const [lot, track, coffee] = poll.poll.options.map((o) => o.option_id);
  check("a poll lists its options in order", poll.poll.options.map((o) => o.label), ["Riverside lot", "The track", "Coffee shop"]);
  check("...open, with no votes", [poll.poll.closed, poll.poll.voters, poll.poll.multi], [false, 0, false]);
  const voted = (await updates.voteOnClubPoll(M1, C, poll.message_id, [track])).message.poll;
  check("a vote counts once", voted.options.map((o) => [o.votes, o.viewer_voted]), [[0, false], [1, true], [0, false]]);
  await updates.voteOnClubPoll(M2, C, poll.message_id, [track]);
  const moved = (await updates.voteOnClubPoll(M1, C, poll.message_id, [lot])).message.poll;
  check("changing your vote moves it", [moved.options.map((o) => o.votes), moved.voters], [[1, 1, 0], 2]);
  check("one choice only", await code(() => updates.voteOnClubPoll(M1, C, poll.message_id, [lot, track])), "poll_single_choice");
  check("an option from nowhere is refused", await code(() => updates.voteOnClubPoll(M1, C, poll.message_id, [poll.message_id])), "options_invalid");
  check("a stranger can't vote", await code(() => updates.voteOnClubPoll(OUT, C, poll.message_id, [lot])), "members_only");
  const cleared = (await updates.voteOnClubPoll(M1, C, poll.message_id, [])).message.poll;
  check("a vote can be taken back", [cleared.options.map((o) => o.votes), cleared.voters], [[0, 1, 0], 1]);
  check("a message isn't a poll", await code(() => updates.voteOnClubPoll(M1, C, hello.message_id, [])), "not_a_poll");
  const multi = await post(ADMIN, C, "Which days work?", { kind: "poll", poll_options: ["Sat", "Sun", "Mon"], poll_multi: true });
  const days = multi.poll.options.map((o) => o.option_id);
  const both = (await updates.voteOnClubPoll(M1, C, multi.message_id, [days[0], days[2]])).message.poll;
  check("a multi-choice poll takes several", [both.options.map((o) => o.votes), both.voters], [[1, 0, 1], 1]);
  await q(`UPDATE club_messages SET poll_closes_at = now() - interval '1 minute' WHERE message_id = $1`, [poll.message_id]);
  check("a closed poll takes no votes", await code(() => updates.voteOnClubPoll(M3, C, poll.message_id, [coffee])), "poll_closed");
  check("...and says so", (await updates.getClubMessage(M3, C, poll.message_id)).message.poll.closed, true);

  console.log("\n— replies");
  const reply = (await updates.addClubReply(M2, C, hello.message_id, "I'm in. 7am?")).reply;
  check("a member replies", [reply.content, reply.is_self, reply.author.role], ["I'm in. 7am?", true, "member"]);
  check("an empty reply is refused", await code(() => updates.addClubReply(M2, C, hello.message_id, "  ")), "reply_required");
  check("a stranger can't reply", await code(() => updates.addClubReply(OUT, C, hello.message_id, "hi")), "members_only");
  const thread = await updates.listClubReplies(M3, C, hello.message_id, 20, 0);
  check("replies read oldest first", thread.replies.map((r) => r.content), ["Still here", "I'm in. 7am?"]);
  check("the message counts them", thread.message.reply_count, 2);
  check("a member can't delete someone else's reply", await code(() => updates.deleteClubReply(M3, C, hello.message_id, reply.reply_id)), "not_allowed");
  check("staff can", await code(() => updates.deleteClubReply(ADMIN, C, hello.message_id, reply.reply_id)), "ok");
  check("...and it's gone", (await updates.listClubReplies(M3, C, hello.message_id, 20, 0)).replies.map((r) => r.content), ["Still here"]);

  console.log("\n— blocks, reports, removed members");
  const loud = await post(M3, C, "M3 was here");
  await updates.addClubReply(M3, C, hello.message_id, "M3 replying");
  await q(`INSERT INTO user_blocks (blocker_id, blocked_id) VALUES ($1, $2)`, [M2, M3]);
  check("a blocked member's message is hidden", (await bodies(M2, C)).includes("M3 was here"), false);
  check("...both ways", (await bodies(M3, C)).includes("Admin here") && !(await list(M3, C)).items.some((m) => m.author.user_id === M2), true);
  check("...and their replies, with the count", [(await updates.listClubReplies(M2, C, hello.message_id, 20, 0)).replies.map((r) => r.content), (await updates.getClubMessage(M2, C, hello.message_id)).message.reply_count], [["Still here"], 1]);
  check("...and can't be opened by id", await code(() => updates.getClubMessage(M2, C, loud.message_id)), "message_not_found");
  await q(`DELETE FROM user_blocks WHERE blocker_id = $1`, [M2]);
  check("you can't report your own message", await code(() => updates.reportClubMessage(M3, C, loud.message_id, null, "spam", null)), "own_content");
  check("an unknown reason is refused", await code(() => updates.reportClubMessage(M2, C, loud.message_id, null, "boring", null)), "reason_invalid");
  check("a member reports a message", await code(() => updates.reportClubMessage(M2, C, loud.message_id, null, "spam", "ad")), "ok");
  await updates.reportClubMessage(M1, C, loud.message_id, null, "harassment", null);
  check("one report per person", (await q(`SELECT COUNT(*)::int AS n FROM club_message_reports WHERE target_id = $1`, [loud.message_id]))[0].n, 2);
  check("the reporter stops seeing it", (await bodies(M2, C)).includes("M3 was here"), false);
  check("...others still do", (await bodies(OWNER, C)).includes("M3 was here"), true);
  const m3Reply = (await updates.listClubReplies(OWNER, C, hello.message_id, 20, 0)).replies.find((r) => r.content === "M3 replying");
  check("a reply can be reported", await code(() => updates.reportClubMessage(M2, C, hello.message_id, m3Reply.reply_id, "spam", null)), "ok");
  check("...and is filed as a reply", (await q(`SELECT target_type FROM club_message_reports WHERE target_id = $1`, [m3Reply.reply_id]))[0].target_type, "reply");
  await clubs.updateClubMember(OWNER, C, M3, "ban");
  check("a banned member's messages leave with them", (await bodies(OWNER, C)).includes("M3 was here"), false);
  check("...and their replies", (await updates.listClubReplies(OWNER, C, hello.message_id, 20, 0)).replies.map((r) => r.content), ["Still here"]);

  console.log("\n— pin, delete, pages");
  check("a member can't pin", await code(() => updates.pinClubMessage(M1, C, cancelled.message_id, true)), "not_allowed");
  await updates.pinClubMessage(ADMIN, C, cancelled.message_id, true);
  const pinnedPage = await list(M1, C, 2);
  check("the pinned message leads the first page", [pinnedPage.pinned?.message_id, pinnedPage.pinned?.pinned], [cancelled.message_id, true]);
  await updates.pinClubMessage(OWNER, C, flyer.message_id, true);
  check("one pin at a time", (await q(`SELECT COUNT(*)::int AS n FROM club_messages WHERE club_id = $1 AND pinned_at IS NOT NULL`, [C]))[0].n, 1);
  const all = [];
  let before = null;
  do {
    const page = await list(M1, C, 2, before);
    all.push(...page.items.map((m) => m.message_id));
    check("only the first page carries the pin", page.pinned !== null, before === null);
    before = page.next_before;
  } while (before);
  check("paging reaches every message once", [all.length, new Set(all).size], [6, 6]);
  check("a bad cursor is refused", await code(() => list(M1, C, 2, "yesterday")), "cursor_invalid");
  check("a member can't delete someone else's message", await code(() => updates.deleteClubMessage(M2, C, hello.message_id)), "not_allowed");
  check("the author can", await code(() => updates.deleteClubMessage(M1, C, hello.message_id)), "ok");
  check("...and it's gone", await code(() => updates.getClubMessage(M2, C, hello.message_id)), "message_not_found");
  await updates.deleteClubMessage(OWNER, C, flyer.message_id);
  const gone = (await q(`SELECT deleted_at IS NOT NULL AS d, removed_by, pinned_at FROM club_messages WHERE message_id = $1`, [flyer.message_id]))[0];
  check("staff removal is kept, marked, and unpinned", [gone.d, gone.removed_by, gone.pinned_at], [true, OWNER, null]);

  console.log("\n— the picture survives the nightly sweep");
  const file = path.join(process.cwd(), "uploads", "posts", "club-updates-check-flyer.jpg");
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.writeFileSync(file, "x");
  const old = new Date(Date.now() - 96 * 3600 * 1000);
  fs.utimesSync(file, old, old);
  await sweepOrphanedMedia();
  check("a message's picture is not an orphan", fs.existsSync(file), true);
  fs.unlinkSync(file);

  console.log("\n— pushes");
  await q(`DELETE FROM in_app_notifications WHERE user_id = ANY($1::text[])`, [IDS]);
  const both2 = [CLIENT_FEATURES.runClubsV1, CLIENT_FEATURES.clubUpdatesV1];
  await device(OWNER, both2);
  await device(ADMIN, both2);
  await device(M1, both2);
  await device(M2, [CLIENT_FEATURES.runClubsV1]);
  await post(OWNER, C, "New route this week.", { kind: "announcement", notice: "changed" });
  await notify.lastAnnouncementPush;
  check("an announcement reaches members", [await pushes(ADMIN), await pushes(M1)], [["club_announcement"], ["club_announcement"]]);
  check("...not its author", await pushes(OWNER), []);
  check("...not a build without Updates", await pushes(M2), []);
  const row = (await q(`SELECT body, data FROM in_app_notifications WHERE user_id = $1 AND type = 'club_announcement'`, [M1]))[0];
  check("...saying what changed", row.body, "Run changed: New route this week.");
  check("...and where to go", Object.keys(row.data).sort(), ["club_id", "message_id", "user_id"]);
  await clubs.setClubNotifications(M1, C, { muted: true });
  await post(ADMIN, C, "Pick a day", { kind: "poll", poll_options: ["Sat", "Sun"] });
  await notify.lastAnnouncementPush;
  check("a muted club stays quiet", await pushes(M1), ["club_announcement"]);
  check("a poll is announced too", (await q(`SELECT body FROM in_app_notifications WHERE user_id = $1 AND type = 'club_announcement'`, [OWNER]))[0].body, "New poll: Pick a day");
  await clubs.setClubNotifications(M1, C, { muted: false });
  const chatter = await post(M1, C, "Great run today");
  check("a member's message only reaches people who asked", [await pushes(ADMIN), (await pushes(OWNER)).includes("club_message")], [["club_announcement"], false]);
  await clubs.setClubNotifications(ADMIN, C, { post_alerts: true });
  await post(M1, C, "Same time next week?");
  check("...once they ask", (await pushes(ADMIN)).filter((t) => t === "club_message").length, 1);
  await updates.addClubReply(ADMIN, C, chatter.message_id, "Loved it");
  check("a reply reaches the author", (await pushes(M1)).filter((t) => t === "club_reply").length, 1);
  await updates.addClubReply(M1, C, chatter.message_id, "Me too");
  check("...never yourself", (await pushes(M1)).filter((t) => t === "club_reply").length, 1);

  await cleanup();
  console.log(failures === 0 ? "club-updates-check: all assertions passed" : `club-updates-check: ${failures} FAILED`);
  process.exit(failures === 0 ? 0 : 1);
}

main().catch(async (err) => {
  console.error(err);
  await cleanup().catch(() => {});
  process.exit(1);
});
