// "Move to the walk's post": a walker's own solo photo post becomes their
// slide on the buddy walk's one shared post, after the fact.
//
// The one-post-per-walk guard (`buddyWalkPostForWorkout`) is what normally
// sends a walker's photo to the shared card. When it misses (a participant row
// it did not recognise, an old build, a walk that linked late), the photo goes
// out as a second, solo card and there was nothing the walker could do about
// it short of deleting the post and asking the camera window for mercy. This
// is the repair they can run themselves.

import { PostgresService } from "../DbService.js";
import type { CrewPhotoAuthor } from "./crewPosts.js";

const db = PostgresService.getInstance();

/**
 * Why a post can't be moved. `not_movable` covers everything about the post
 * itself (not the caller's, deleted, off the feed, an auto card, no photo, or
 * a post that already carries a crew of its own).
 */
export type WalkMoveRefusal =
  | "not_movable"
  | "no_walk"
  | "no_shared_post"
  | "already_added"
  | "removed"
  | "not_friends"
  | "unavailable";

export interface WalkMoveTarget {
  post_id: string;
  buddy_session_id: string;
  author: CrewPhotoAuthor;
}

export type WalkMoveResolution =
  | { ok: true; target: WalkMoveTarget }
  | { ok: false; reason: WalkMoveRefusal };

interface ResolvedRow {
  source_ok: boolean;
  session_id: string | null;
  target_post_id: string | null;
  author_id: string | null;
  author_first_name: string | null;
  author_username: string | null;
  my_status: string | null;
  my_slide: boolean;
  friends: boolean;
  blocked: boolean;
}

/**
 * Resolve where `postId` (the caller's own solo post) would move to.
 *
 * The walk is found from the participant row, never from anything the client
 * says: the caller must have WALKED a started session (a live report of at
 * least 0.2 mi, in any of `active`/`finished`/`left`: asking for the move is
 * deliberate, so a `left` row needs no "stayed to the end" test here) whose
 * clock lines up with the post, i.e. the post's workout overlaps the walk's
 * window, or, for a post with no workout, it was made between the walk's
 * start and three hours after its end.
 *
 * The target is the walk's EARLIEST live feed post by somebody else, the same
 * post `buddySessionPost` and the create-time guard answer with. Joining it
 * obeys `addCrewPhoto`'s credit rule: an accepted row is used, a `declined`
 * row stays off, and no row needs the author's accepted friendship and no
 * block either way (reported as `unavailable`, so a block is never revealed).
 */
export async function resolveWalkMove(
  userId: string,
  postId: string,
): Promise<WalkMoveResolution> {
  const rows = await db.query<ResolvedRow>(
    `WITH src AS (
			SELECT p.post_id, p.workout_id, p.created_at, p.buddy_session_id
			  FROM posts p
			 WHERE p.post_id = $1 AND p.user_id = $2::varchar
			   AND p.deleted_at IS NULL AND p.share_to_feed
			   AND NOT COALESCE(p.is_auto, false)
			   AND p.media_url IS NOT NULL AND p.media_url <> ''
			   AND p.coauthor_user_id IS NULL
			   AND NOT EXISTS (
			         SELECT 1 FROM post_coauthors own
			          WHERE own.post_id = p.post_id AND own.status = 'accepted')
		), walk AS (
			SELECT s.id
			  FROM src
			  JOIN buddy_session_participants bsp ON bsp.user_id = $2::varchar
			  JOIN buddy_sessions s ON s.id = bsp.session_id
			  LEFT JOIN workouts w
			    ON w.workout_id = src.workout_id AND w.user_id = $2::varchar
			 WHERE bsp.status IN ('active', 'finished', 'left')
			   AND bsp.last_progress_at IS NOT NULL
			   AND COALESCE(bsp.final_distance_miles, bsp.distance_miles, 0) >= 0.2
			   AND s.started_at IS NOT NULL
			   AND s.status IN ('active', 'completed')
			   AND (
			         bsp.workout_id = src.workout_id
			      OR (
			           w.workout_id IS NOT NULL
			           AND s.started_at <= w.device_end_date
			           AND COALESCE(s.ended_at, s.started_at + INTERVAL '6 hours')
			               >= (w.device_end_date
			                   - (COALESCE(w.total_duration, 0) || ' seconds')::interval)
			         )
			      OR (
			           w.workout_id IS NULL
			           AND src.created_at >= s.started_at
			           AND src.created_at <= COALESCE(s.ended_at, s.started_at + INTERVAL '6 hours')
			                                 + INTERVAL '3 hours'
			         )
			       )
			 ORDER BY (bsp.workout_id = src.workout_id) DESC NULLS LAST, s.started_at DESC
			 LIMIT 1
		), target AS (
			SELECT t.post_id, t.user_id
			  FROM walk
			  JOIN posts t
			    ON t.deleted_at IS NULL AND t.share_to_feed
			   AND t.post_id <> $1
			   AND (
			         t.buddy_session_id = walk.id
			      OR EXISTS (
			           SELECT 1 FROM post_coauthors pc
			            WHERE pc.post_id = t.post_id AND pc.buddy_session_id = walk.id)
			       )
			 ORDER BY t.created_at ASC
			 LIMIT 1
		)
		SELECT EXISTS (SELECT 1 FROM src) AS source_ok,
		       (SELECT id FROM walk) AS session_id,
		       target.post_id AS target_post_id,
		       u.user_id AS author_id, u.first_name AS author_first_name,
		       u.username AS author_username,
		       mine.status AS my_status,
		       COALESCE(mine.media_url IS NOT NULL AND mine.media_url <> '', false) AS my_slide,
		       EXISTS (SELECT 1 FROM friendships f
		                WHERE f.user_id = target.user_id AND f.friend_id = $2::varchar
		                  AND f.status = 'accepted') AS friends,
		       EXISTS (SELECT 1 FROM user_blocks b
		                WHERE (b.blocker_id = target.user_id AND b.blocked_id = $2::varchar)
		                   OR (b.blocker_id = $2::varchar AND b.blocked_id = target.user_id)) AS blocked
		  FROM (SELECT 1) one
		  LEFT JOIN target ON TRUE
		  LEFT JOIN users u ON u.user_id = target.user_id
		  LEFT JOIN post_coauthors mine
		    ON mine.post_id = target.post_id AND mine.user_id = $2::varchar`,
    [postId, userId],
  );
  const r = rows[0];
  if (!r || !r.source_ok) return { ok: false, reason: "not_movable" };
  if (!r.session_id) return { ok: false, reason: "no_walk" };
  if (!r.target_post_id || !r.author_id) {
    return { ok: false, reason: "no_shared_post" };
  }
  // Their own card is the walk's card: there is nothing to move it onto.
  if (r.author_id === userId) return { ok: false, reason: "no_shared_post" };
  if (r.blocked) return { ok: false, reason: "unavailable" };
  if (r.my_status === "declined") return { ok: false, reason: "removed" };
  if (r.my_status === "accepted" && r.my_slide) {
    return { ok: false, reason: "already_added" };
  }
  if (r.my_status !== "accepted" && !r.friends) {
    return { ok: false, reason: "not_friends" };
  }
  return {
    ok: true,
    target: {
      post_id: r.target_post_id,
      buddy_session_id: r.session_id,
      author: {
        user_id: r.author_id,
        first_name: r.author_first_name,
        username: r.author_username,
      },
    },
  };
}

/**
 * Do the move, in one transaction:
 *
 *  1. the caller's photo (both frames, the inset corner, the caption) becomes
 *     their slide on the walk's post, credited to their own leg of the walk
 *     (`post_coauthors.workout_id`), dated when the photo was first posted;
 *  2. their participant row is linked to that workout if nothing linked it,
 *     so their raw workout card doesn't come back beside the walk's post;
 *  3. comments left on the solo post follow the photo to the walk's post;
 *  4. the solo post leaves the feed. Soft-deleted, unless it is still a live
 *     story, in which case only `share_to_feed` is cleared: the story they
 *     chose to share keeps running until it expires.
 *
 * Not behind the posting window: no new photo is reaching the feed, the same
 * one is changing cards. Hypes on the solo post stay with it and are not
 * carried over.
 */
export async function moveOwnPostToWalk(
  userId: string,
  postId: string,
): Promise<WalkMoveResolution> {
  const resolved = await resolveWalkMove(userId, postId);
  if (!resolved.ok) return resolved;
  const { post_id: targetId, buddy_session_id: sessionId } = resolved.target;

  const client = await db.getClient();
  try {
    await client.query("BEGIN");
    // Re-read under a row lock: a double tap, or a delete racing the move,
    // must not put the photo on the card twice or resurrect a deleted post.
    const src = await client.query<{
      media_url: string;
      dual_media_url: string | null;
      dual_inset_corner: string | null;
      caption: string | null;
      workout_id: string | null;
      created_at: string;
      keeps_story: boolean;
    }>(
      `SELECT p.media_url, p.dual_media_url, p.dual_inset_corner, p.caption,
			        p.workout_id, p.created_at,
			        (p.share_to_story AND p.story_expires_at > NOW()
			          AND NOT EXISTS (
			                SELECT 1 FROM posts o
			                 WHERE o.workout_id = p.workout_id AND o.post_id <> p.post_id
			                   AND o.deleted_at IS NULL
			                   AND o.share_to_story AND NOT o.share_to_feed)) AS keeps_story
			   FROM posts p
			  WHERE p.post_id = $1 AND p.user_id = $2
			    AND p.deleted_at IS NULL AND p.share_to_feed
			  FOR UPDATE`,
      [postId, userId],
    );
    const source = src.rows[0];
    const targetLive = await client.query(
      `SELECT 1 FROM posts WHERE post_id = $1 AND deleted_at IS NULL AND share_to_feed
			  FOR SHARE`,
      [targetId],
    );
    if (!source || targetLive.rows.length === 0) {
      await client.query("ROLLBACK");
      return { ok: false, reason: source ? "no_shared_post" : "not_movable" };
    }

    const slide = await client.query(
      `INSERT INTO post_coauthors
			   (post_id, user_id, status, buddy_session_id, workout_id, media_url,
			    photo_added_at, caption, dual_media_url, dual_inset_corner)
			 VALUES ($1, $2, 'accepted', $3, $4, $5, $6::timestamptz, $7, $8, $9)
			 ON CONFLICT (post_id, user_id) DO UPDATE
			   SET media_url = EXCLUDED.media_url,
			       photo_added_at = EXCLUDED.photo_added_at,
			       caption = EXCLUDED.caption,
			       dual_media_url = EXCLUDED.dual_media_url,
			       dual_inset_corner = EXCLUDED.dual_inset_corner,
			       workout_id = COALESCE(post_coauthors.workout_id, EXCLUDED.workout_id),
			       buddy_session_id = COALESCE(post_coauthors.buddy_session_id, EXCLUDED.buddy_session_id)
			 WHERE post_coauthors.status = 'accepted'
			   AND (post_coauthors.media_url IS NULL OR post_coauthors.media_url = '')
			 RETURNING post_id`,
      [
        targetId,
        userId,
        sessionId,
        source.workout_id,
        source.media_url,
        source.created_at,
        source.caption,
        source.dual_media_url,
        source.dual_inset_corner,
      ],
    );
    if (slide.rows.length === 0) {
      await client.query("ROLLBACK");
      return { ok: false, reason: "already_added" };
    }

    if (source.workout_id) {
      await client.query(
        `UPDATE buddy_session_participants bsp
				    SET workout_id = w.workout_id,
				        final_distance_miles = COALESCE(bsp.final_distance_miles, w.distance)
				   FROM workouts w
				  WHERE bsp.session_id = $1 AND bsp.user_id = $2
				    AND bsp.workout_id IS NULL
				    AND w.workout_id = $3::varchar AND w.user_id = $2
				    AND w.deleted_at IS NULL AND w.exclusion_reason IS NULL`,
        [sessionId, userId, source.workout_id],
      );
    }

    await client.query(
      `UPDATE post_comments SET post_id = $2 WHERE post_id = $1`,
      [postId, targetId],
    );

    if (source.keeps_story) {
      await client.query(
        `UPDATE posts SET share_to_feed = FALSE, pinned_at = NULL WHERE post_id = $1`,
        [postId],
      );
    } else {
      await client.query(
        `UPDATE posts SET deleted_at = NOW() WHERE post_id = $1`,
        [postId],
      );
    }
    await client.query("COMMIT");
  } catch (e) {
    try {
      await client.query("ROLLBACK");
    } catch {
      /* connection-level failure; released below */
    }
    throw e;
  } finally {
    client.release();
  }
  return resolved;
}
