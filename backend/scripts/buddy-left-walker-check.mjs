/**
 * Buddy Walks — a walker whose row ended `left` still belongs on the walk's
 * one post, and a solo post can be moved onto it afterwards.
 *
 * Production, Dec 5 2026: five people walked 1.7 miles together. Two phones
 * never got their Finish to the server; after the walk those phones showed
 * the lobby again, whose exit is Leave, so both rows ended `left` within a
 * minute of everyone else finishing. Every post rule read
 * `status IN ('active', 'finished')`, so the one-post-per-walk guard did not
 * know them and their photos went out as two solo cards beside the shared one.
 *
 * Covers, against a real migrated database:
 *   1. a `left` walker who stayed to the end is handed to the walk's post
 *      (409 → crew photo), is credited there, and their workout links
 *   2. a walker who left EARLY keeps their own post (the leave was deliberate)
 *   3. `moveOwnPostToWalk`: the solo post becomes that walker's slide (photo,
 *      caption, workout), its comments follow, the solo post leaves the feed
 *   4. the move is refused for a non-walker, a second slide, someone who
 *      removed themselves, and a post that already moved
 *   5. a solo post that is still a live story keeps its story
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/buddy-left-walker-check.mjs
 */
import fs from "node:fs";
import path from "node:path";
import { PostgresService } from "../dist/services/DbService.js";
import {
  createSession,
  finishParticipation,
  joinSession,
  leaveSession,
  startSession,
} from "../dist/services/buddySessionService.js";
import {
  addCrewPhoto,
  createPost,
  getFeedEntryForPost,
  moveOwnPostToWalk,
  resolveWalkMove,
} from "../dist/services/postService.js";

const db = PostgresService.getInstance();

const HOST = "buddy-left-host";
const PAL = "buddy-left-pal"; // finishes and posts the walk's card
const STAY = "buddy-left-stay"; // walked it all, row ends `left`
const QUIT = "buddy-left-quit"; // left twenty minutes in
const OUT = "buddy-left-out"; // a friend who was never on the walk
const ALL = [HOST, PAL, STAY, QUIT, OUT];
const TODAY = new Date().toISOString().slice(0, 10);

let failures = 0;
function check(label, actual, expected) {
  const ok = JSON.stringify(actual) === JSON.stringify(expected);
  if (!ok) failures++;
  console.log(
    `${ok ? "ok  " : "FAIL"}  ${label} → ${JSON.stringify(actual)} (expected ${JSON.stringify(expected)})`,
  );
}
async function thrown(fn) {
  try {
    await fn();
    return null;
  } catch (error) {
    return error;
  }
}

const MEDIA_DIR = path.join(process.cwd(), "uploads", "posts");
const made = [];
function mediaFor(userId) {
  fs.mkdirSync(MEDIA_DIR, { recursive: true });
  const name = `${userId}-left-${Date.now()}-${made.length}.jpg`;
  fs.writeFileSync(path.join(MEDIA_DIR, name), "x");
  made.push(name);
  return `/uploads/posts/${name}`;
}

async function cleanup() {
  // Let fire-and-forget pushes land before the users they reference go.
  await new Promise((resolve) => setTimeout(resolve, 1500));
  await db.query(`DELETE FROM in_app_notifications WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(
    `DELETE FROM post_comments WHERE user_id = ANY($1::text[])
        OR post_id IN (SELECT post_id FROM posts WHERE user_id = ANY($1::text[]))`,
    [ALL],
  );
  await db.query(
    `DELETE FROM post_coauthors WHERE user_id = ANY($1::text[])
        OR post_id IN (SELECT post_id FROM posts WHERE user_id = ANY($1::text[]))`,
    [ALL],
  );
  await db.query(`DELETE FROM posts WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM workouts WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM buddy_session_events WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM buddy_session_participants WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM buddy_sessions WHERE host_user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM friendships WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM notification_settings WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM users WHERE user_id = ANY($1::text[])`, [ALL]);
  for (const name of made.splice(0)) {
    try { fs.unlinkSync(path.join(MEDIA_DIR, name)); } catch { /* gone */ }
  }
}

async function seed() {
  await cleanup();
  for (const id of ALL) {
    await db.query(
      `INSERT INTO users (user_id, apple_sub, email, username, first_name, last_name, goal_miles, terms_accepted_at)
       VALUES ($1, $2, $3, $4, $5, 'Left', 1, NOW())
       ON CONFLICT (user_id) DO NOTHING`,
      [id, `sub-${id}`, `${id}@example.com`, id, id],
    );
    await db.query(
      `INSERT INTO notification_settings (user_id, share_route_maps, route_privacy_meters)
       VALUES ($1, NULL, 0)
       ON CONFLICT (user_id) DO UPDATE SET route_privacy_meters = 0`,
      [id],
    );
  }
  for (const a of ALL) {
    for (const b of ALL) {
      if (a === b) continue;
      await db.query(
        `INSERT INTO friendships (user_id, friend_id, status) VALUES ($1, $2, 'accepted')
         ON CONFLICT (user_id, friend_id) DO NOTHING`,
        [a, b],
      );
    }
  }
  await db.query(
    `UPDATE users SET buddy_enrolled_at = NOW() WHERE user_id = ANY($1::text[])`,
    [ALL],
  );
}

/** A counted workout covering the last `minutes` minutes. */
async function syncedWalk(userId, workoutId, miles, minutes = 50) {
  await db.query(
    `INSERT INTO workouts (workout_id, user_id, workout_type, distance, total_duration,
        calories, date, local_date, device_end_date, source, feed_role, timezone_offset)
     VALUES ($1, $2, 'walking', $3, $4, 0, $5::date, $5::date, NOW(), 'healthkit', 'daily_mile', 0)`,
    [workoutId, userId, miles, minutes * 60, TODAY],
  );
}

const photoPost = (userId, workoutId, extra = {}) =>
  createPost({
    userId,
    mediaUrl: mediaFor(userId),
    caption: `${userId} caption`,
    workoutId,
    statsSnapshot: { distance: 1.5 },
    localDate: TODAY,
    shareToFeed: true,
    shareToStory: false,
    isAuto: false,
    includeRoute: true,
    ...extra,
  });

const participant = async (sessionId, userId) =>
  (
    await db.query(
      `SELECT status, workout_id FROM buddy_session_participants
        WHERE session_id = $1 AND user_id = $2`,
      [sessionId, userId],
    )
  )[0];

async function main() {
  await seed();

  // ── The walk: four people, started an hour ago ─────────────────────────
  const created = await createSession(HOST, {
    mode: "together",
    activityType: "walking",
    inviteUserIds: [PAL, STAY, QUIT],
  });
  for (const id of [PAL, STAY, QUIT]) await joinSession(id, { sessionId: created.id });
  await startSession(created.id, HOST);
  await db.query(
    `UPDATE buddy_sessions SET started_at = NOW() - INTERVAL '60 minutes' WHERE id = $1`,
    [created.id],
  );
  await db.query(
    `UPDATE buddy_session_participants
        SET status = 'active', distance_miles = 1.5, duration_seconds = 3000,
            last_progress_at = NOW()
      WHERE session_id = $1`,
    [created.id],
  );
  // QUIT stopped reporting forty minutes ago and left; STAY walks to the end
  // and then leaves (the lobby's exit on a phone whose Finish never landed).
  await db.query(
    `UPDATE buddy_session_participants
        SET distance_miles = 0.5, last_progress_at = NOW() - INTERVAL '40 minutes'
      WHERE session_id = $1 AND user_id = $2`,
    [created.id, QUIT],
  );
  await leaveSession(created.id, QUIT);
  for (const id of ALL.filter((u) => u !== OUT)) {
    await syncedWalk(id, `${id}-w1`, id === QUIT ? 0.5 : 1.5, id === QUIT ? 20 : 50);
  }
  // QUIT's leg ended forty minutes ago.
  await db.query(
    `UPDATE workouts SET device_end_date = NOW() - INTERVAL '40 minutes' WHERE workout_id = $1`,
    [`${QUIT}-w1`],
  );
  await finishParticipation(created.id, HOST);
  await finishParticipation(created.id, PAL);
  await leaveSession(created.id, STAY);
  const [sess] = await db.query(`SELECT status FROM buddy_sessions WHERE id = $1`, [created.id]);
  check("the walk closes once the last walker leaves", sess.status, "completed");
  check("a walker who left at the end is `left`", (await participant(created.id, STAY)).status, "left");
  check("...and their synced workout links anyway", (await participant(created.id, STAY)).workout_id, `${STAY}-w1`);
  check("a walker who left early is not linked", (await participant(created.id, QUIT)).workout_id, null);

  // ── PAL posts the walk's card, crediting only HOST ─────────────────────
  const palPost = await photoPost(PAL, `${PAL}-w1`, {
    coauthorUserIds: [HOST],
    buddySessionId: created.id,
  });

  // ── 1. STAY's photo is handed to the walk's post ───────────────────────
  const refused = await thrown(() => photoPost(STAY, `${STAY}-w1`));
  check("a left-at-the-end walker's post is refused as the walk's 2nd card", refused?.message, "buddy_walk_already_posted");
  check("...pointing at the walk's post", refused?.postId, palPost.post_id);
  check("...which their photo can join", refused?.photoBlock ?? null, null);
  check("...and addCrewPhoto credits them", await addCrewPhoto(palPost.post_id, STAY, mediaFor(STAY), "stay"), true);

  // ── 2. QUIT left early: their post is their own ────────────────────────
  const quitMedia = mediaFor(QUIT);
  const quitPost = await createPost({
    userId: QUIT,
    mediaUrl: quitMedia,
    caption: "my own leg",
    workoutId: `${QUIT}-w1`,
    statsSnapshot: { distance: 0.5 },
    localDate: TODAY,
    shareToFeed: true,
    shareToStory: false,
    isAuto: false,
    includeRoute: true,
  });
  check("a walker who left early still gets their own post", typeof quitPost?.post_id, "string");
  check("...not stamped with the walk", quitPost.buddy_session_id ?? null, null);

  // ── 3. ...and can move it onto the walk's post afterwards ──────────────
  await db.query(
    `INSERT INTO post_comments (post_id, user_id, content) VALUES ($1, $2, 'nice one')`,
    [quitPost.post_id, HOST],
  );
  const option = await resolveWalkMove(QUIT, quitPost.post_id);
  check("the move resolves to the walk's post", option.ok && option.target.post_id, palPost.post_id);
  check("...and names its author", option.ok && option.target.author.user_id, PAL);
  check("someone else can't move it", (await resolveWalkMove(HOST, quitPost.post_id)).reason, "not_movable");
  const moved = await moveOwnPostToWalk(QUIT, quitPost.post_id);
  check("the move succeeds", moved.ok, true);
  const [slide] = await db.query(
    `SELECT status, media_url, caption, workout_id, buddy_session_id FROM post_coauthors
      WHERE post_id = $1 AND user_id = $2`,
    [palPost.post_id, QUIT],
  );
  check("their photo is their slide on the walk's post", slide?.media_url, quitMedia);
  check("...with their caption", slide?.caption, "my own leg");
  check("...their own leg", slide?.workout_id, `${QUIT}-w1`);
  check("...and the walk", slide?.buddy_session_id, created.id);
  const [gone] = await db.query(`SELECT deleted_at IS NOT NULL AS gone FROM posts WHERE post_id = $1`, [quitPost.post_id]);
  check("the solo post is gone", gone.gone, true);
  const [comments] = await db.query(`SELECT COUNT(*)::int AS n FROM post_comments WHERE post_id = $1`, [palPost.post_id]);
  check("its comment followed the photo", comments.n, 1);
  check("their participant row links to that workout", (await participant(created.id, QUIT)).workout_id, `${QUIT}-w1`);
  const entry = await getFeedEntryForPost(HOST, palPost.post_id);
  check(
    "the card serves both of those slides",
    (entry?.coauthors ?? []).filter((c) => c.media_url).map((c) => c.user_id).sort(),
    [QUIT, STAY].sort(),
  );

  // ── 4. Refusals ────────────────────────────────────────────────────────
  check("a moved post can't move twice", (await moveOwnPostToWalk(QUIT, quitPost.post_id)).reason, "not_movable");
  const soloRow = async (userId, workoutId, story = false) =>
    (
      await db.query(
        `INSERT INTO posts (user_id, media_url, caption, workout_id, local_date, share_to_feed,
                            share_to_story, story_expires_at, is_auto, include_route)
         VALUES ($1, $2, 'solo', $3, $4::date, TRUE, $5,
                 CASE WHEN $5 THEN NOW() + INTERVAL '20 hours' END, FALSE, TRUE)
         RETURNING post_id`,
        [userId, mediaFor(userId), workoutId, TODAY, story],
      )
    )[0].post_id;
  const staySolo = await soloRow(STAY, null);
  check("someone with a slide already can't add a second", (await resolveWalkMove(STAY, staySolo)).reason, "already_added");
  await syncedWalk(OUT, `${OUT}-w1`, 1.5);
  const outSolo = await soloRow(OUT, `${OUT}-w1`);
  check("a friend who wasn't on the walk has no walk to move to", (await resolveWalkMove(OUT, outSolo)).reason, "no_walk");
  check("...and the move itself refuses", (await moveOwnPostToWalk(OUT, outSolo)).reason, "no_walk");
  check("the walk's own post can't be moved", (await resolveWalkMove(PAL, palPost.post_id)).reason, "not_movable");

  // ── 5. HOST's solo story post: the slide lands, the story survives ─────
  const hostSolo = await soloRow(HOST, `${HOST}-w1`, true);
  await db.query(
    `UPDATE post_coauthors SET status = 'declined' WHERE post_id = $1 AND user_id = $2`,
    [palPost.post_id, HOST],
  );
  check("someone who removed themselves stays off", (await resolveWalkMove(HOST, hostSolo)).reason, "removed");
  await db.query(
    `UPDATE post_coauthors SET status = 'accepted' WHERE post_id = $1 AND user_id = $2`,
    [palPost.post_id, HOST],
  );
  check("a credited walker's solo post moves", (await moveOwnPostToWalk(HOST, hostSolo)).ok, true);
  const [kept] = await db.query(
    `SELECT deleted_at IS NULL AS live, share_to_feed, share_to_story FROM posts WHERE post_id = $1`,
    [hostSolo],
  );
  check("a live story keeps running, off the feed", kept, { live: true, share_to_feed: false, share_to_story: true });

  await cleanup();
  console.log(
    failures === 0
      ? "buddy-left-walker-check: all assertions passed"
      : `buddy-left-walker-check: ${failures} FAILED`,
  );
  process.exit(failures === 0 ? 0 : 1);
}

main().catch(async (err) => {
  console.error(err);
  await cleanup().catch(() => {});
  process.exit(1);
});
