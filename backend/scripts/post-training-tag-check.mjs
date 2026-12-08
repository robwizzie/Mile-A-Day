/**
 * The training tag a post carries ("hiit" / "plan"): the small chip beside
 * the run line.
 *
 * It is one nullable column that has to appear in four separately written
 * reads, and a read that forgets it fails silently (no chip, no error), so it
 * is asserted rather than read:
 *
 *   1. a tag given at create is stored and returned
 *   2. it rides every post-shaped read: the profile grid, the single-post
 *      read and the unified feed
 *   3. a post created without one reads null everywhere
 *   4. a workout entry in the feed, when there is one, carries no tag
 *
 * Usage (same env as ci-smoke):
 *   DATABASE_URL=... node scripts/post-training-tag-check.mjs
 */
import { PostgresService } from "../dist/services/DbService.js";
import {
  createPost,
  getUserPosts,
  getFeedEntryForPost,
  getUnifiedFeed,
} from "../dist/services/postService.js";
import { uploadWorkouts } from "../dist/services/workoutService.js";

const db = PostgresService.getInstance();

const AUTHOR = "ptag-author";
const FRIEND = "ptag-friend";
const ALL = [AUTHOR, FRIEND];

const localDate = new Date().toISOString().slice(0, 10);
const nowIso = new Date().toISOString();

let failures = 0;
function check(label, actual, expected) {
  const ok = actual === expected;
  if (!ok) failures++;
  console.log(
    `${ok ? "ok  " : "FAIL"}  ${label} → ${actual} (expected ${expected})`,
  );
}

async function cleanup() {
  await db.query(
    `DELETE FROM in_app_notifications WHERE user_id = ANY($1::text[])`,
    [ALL],
  );
  await db.query(`DELETE FROM posts WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(`DELETE FROM workouts WHERE user_id = ANY($1::text[])`, [ALL]);
  await db.query(
    `DELETE FROM friendships WHERE user_id = ANY($1::text[])
       OR friend_id = ANY($1::text[])`,
    [ALL],
  );
  await db.query(
    `DELETE FROM notification_settings WHERE user_id = ANY($1::text[])`,
    [ALL],
  );
  await db.query(`DELETE FROM users WHERE user_id = ANY($1::text[])`, [ALL]);
}

async function seed() {
  await cleanup();
  for (const id of ALL) {
    await db.query(
      `INSERT INTO users (user_id, apple_sub, email, username, first_name)
       VALUES ($1, $2, $3, $4, $5) ON CONFLICT (user_id) DO NOTHING`,
      [id, `sub-${id}`, `${id}@example.com`, id, id],
    );
    await db.query(
      `INSERT INTO notification_settings (user_id) VALUES ($1)
       ON CONFLICT DO NOTHING`,
      [id],
    );
  }
  for (const [a, b] of [
    [AUTHOR, FRIEND],
    [FRIEND, AUTHOR],
  ]) {
    await db.query(
      `INSERT INTO friendships (user_id, friend_id, status)
       VALUES ($1, $2, 'accepted') ON CONFLICT (user_id, friend_id) DO NOTHING`,
      [a, b],
    );
  }
  const workout = (workoutId) => ({
    workoutId,
    distance: 2.1,
    localDate,
    date: nowIso,
    timezoneOffset: 0,
    workoutType: "running",
    deviceEndDate: nowIso,
    calories: 220,
    totalDuration: 1500,
    source: "healthkit",
    splits: [],
  });
  // w1 gets the tagged post; w2 stays a bare workout entry.
  await uploadWorkouts(AUTHOR, [workout("ptag-w1"), workout("ptag-w2")]);
  // Past the 10-minute camera hold, or the workout arm suppresses the card
  // and the last assertion passes vacuously.
  await db.query(
    `UPDATE workouts SET created_at = created_at - INTERVAL '2 hours'
     WHERE user_id = $1`,
    [AUTHOR],
  );
}

const post = (over = {}) => ({
  userId: AUTHOR,
  mediaUrl: "/uploads/posts/ptag-author-1.jpg",
  caption: null,
  workoutId: "ptag-w1",
  localDate,
  shareToFeed: true,
  shareToStory: false,
  statsSnapshot: null,
  isAuto: false,
  ...over,
});

async function main() {
  await seed();

  // ── 1. Stored and returned ────────────────────────────────────────────
  const tagged = await createPost(post({ trainingTag: "hiit" }));
  check("create returns the tag", tagged.training_tag, "hiit");

  // ── 2. Every post-shaped read ─────────────────────────────────────────
  const grid = await getUserPosts(AUTHOR, AUTHOR, 10, null, true);
  check(
    "profile grid carries it",
    grid.find((p) => p.post_id === tagged.post_id)?.training_tag,
    "hiit",
  );
  const single = await getFeedEntryForPost(FRIEND, tagged.post_id);
  check("single-post read carries it", single?.training_tag, "hiit");
  const feed = await getUnifiedFeed(FRIEND, 30, null);
  const entry = feed.find((r) => r.kind === "post" && r.id === tagged.post_id);
  check("unified feed carries it", entry?.training_tag, "hiit");

  // ── 3. No tag ⇒ null ──────────────────────────────────────────────────
  const plain = await createPost(
    post({ workoutId: null, mediaUrl: "/uploads/posts/ptag-author-2.jpg" }),
  );
  check("an untagged post returns null", plain.training_tag, null);
  const plainEntry = (await getUnifiedFeed(FRIEND, 30, null)).find(
    (r) => r.kind === "post" && r.id === plain.post_id,
  );
  check("...and reads null in the feed", plainEntry?.training_tag ?? null, null);

  // ── 4. Workout entries carry none ─────────────────────────────────────
  const bare = feed.find((r) => r.kind === "workout");
  if (bare) {
    check("a workout entry carries no tag", bare.training_tag ?? null, null);
  } else {
    console.log("ok    (no standalone workout entry — the day's post covers it)");
  }

  await cleanup();
  if (failures > 0) {
    console.error(`\n${failures} check(s) failed`);
    process.exit(1);
  }
  console.log("\npost training tag: all checks passed");
  process.exit(0);
}

main().catch(async (err) => {
  console.error(err);
  try {
    await cleanup();
  } catch {}
  process.exit(1);
});
