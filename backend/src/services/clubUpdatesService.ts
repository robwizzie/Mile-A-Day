// Club Updates (docs/specs/run-clubs.md § Updates): what a club says to
// itself. A row in `club_messages` is a message, an announcement or a poll;
// members reply and vote.
//
// Who may do what:
//   - read, reply, vote, report: every active member
//   - post a message:            owners and admins, and members while the
//                                club's `members_can_post` is on
//   - announce, run a poll, pin: owners and admins
//   - delete:                    the author; owners and admins (anyone's)
//
// Every read drops people the viewer is blocked with (either way), people the
// club removed or banned, and anything the viewer has reported. Nothing is
// hard-deleted, so a reported message can still be reviewed.

import type { PoolClient } from "pg";
import { PostgresService } from "./DbService.js";
import {
  ClubError,
  PERSON_COLUMNS,
  assertRole,
  bad,
  clubForMember,
  lockClub,
  notBlockedSql,
  parseText,
  tx,
  type ClubRole,
} from "./clubService.js";
import { REPORT_REASONS, type ReportReason } from "./moderationService.js";
import {
  notifyClubAnnouncement,
  notifyClubMessage,
  notifyClubReply,
} from "./clubNotifications.js";

const db = PostgresService.getInstance();

export const CLUB_MESSAGE_KINDS = ["message", "announcement", "poll"] as const;
export type ClubMessageKind = (typeof CLUB_MESSAGE_KINDS)[number];
export const CLUB_NOTICES = ["cancelled", "changed"] as const;
export type ClubNotice = (typeof CLUB_NOTICES)[number];

export const CLUB_MESSAGE_MAX = 1000;
export const CLUB_POLL_QUESTION_MAX = 300;
export const CLUB_POLL_MIN_OPTIONS = 2;
export const CLUB_POLL_MAX_OPTIONS = 6;
export const CLUB_POLL_OPTION_MAX = 60;
export const CLUB_POLL_MAX_DAYS = 60;
export const CLUB_REPLY_MAX = 500;

const STAFF: ClubRole[] = ["owner", "admin"];
const ANYONE: ClubRole[] = ["owner", "admin", "member"];
const UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const messageNotFound = () => new ClubError("message_not_found", 404);
const replyNotFound = () => new ClubError("reply_not_found", 404);

// ─── Input ─────────────────────────────────────────────────────────────

export interface ParsedMessage {
  kind: ClubMessageKind;
  notice: ClubNotice | null;
  body: string;
  pollOptions: string[];
  pollMulti: boolean;
  pollClosesAt: string | null;
}

/** A multipart form sends everything as text, JSON sends real types. */
const asBool = (v: unknown) => v === true || v === "true" || v === "1";

function parsePollOptions(input: unknown): string[] {
  let raw: unknown = input;
  if (typeof raw === "string") {
    try {
      raw = JSON.parse(raw);
    } catch {
      throw bad("poll_options_invalid");
    }
  }
  if (!Array.isArray(raw)) throw bad("poll_options_invalid");
  const options = raw.map((o) => parseText(o, CLUB_POLL_OPTION_MAX, "poll_option", false));
  if (options.some((o) => !o)) throw bad("poll_options_invalid");
  if (options.length < CLUB_POLL_MIN_OPTIONS) throw bad("poll_options_too_few");
  if (options.length > CLUB_POLL_MAX_OPTIONS) throw bad("poll_options_too_many");
  if (new Set(options.map((o) => o.toLowerCase())).size !== options.length) {
    throw bad("poll_options_duplicate");
  }
  return options;
}

function parseClosesAt(input: unknown): string | null {
  if (input === undefined || input === null || input === "") return null;
  if (typeof input !== "string") throw bad("poll_closes_invalid");
  const at = Date.parse(input);
  if (!Number.isFinite(at)) throw bad("poll_closes_invalid");
  const now = Date.now();
  if (at <= now || at > now + CLUB_POLL_MAX_DAYS * 86_400_000) {
    throw bad("poll_closes_invalid");
  }
  return new Date(at).toISOString();
}

/** `hasImage`: a picture is coming with it, so the words may be empty. */
export function parseMessage(input: unknown, hasImage: boolean): ParsedMessage {
  if (!input || typeof input !== "object") throw bad("invalid_body");
  const b = input as Record<string, unknown>;
  const kind = (b.kind ?? "message") as ClubMessageKind;
  if (!CLUB_MESSAGE_KINDS.includes(kind)) throw bad("kind_invalid");

  let notice: ClubNotice | null = null;
  if (b.notice !== undefined && b.notice !== null && b.notice !== "") {
    if (kind !== "announcement" || !CLUB_NOTICES.includes(b.notice as ClubNotice)) {
      throw bad("notice_invalid");
    }
    notice = b.notice as ClubNotice;
  }

  const isPoll = kind === "poll";
  const body = parseText(
    b.body,
    isPoll ? CLUB_POLL_QUESTION_MAX : CLUB_MESSAGE_MAX,
    "body",
    true,
  );
  // A poll needs its question; anything else needs words or a picture.
  if (!body && (isPoll || !hasImage)) throw bad("body_required");

  return {
    kind,
    notice,
    body,
    pollOptions: isPoll ? parsePollOptions(b.poll_options) : [],
    pollMulti: isPoll && asBool(b.poll_multi),
    pollClosesAt: isPoll ? parseClosesAt(b.poll_closes_at) : null,
  };
}

// ─── Reads ─────────────────────────────────────────────────────────────

/** `$1` viewer. Hidden: blocked either way, removed or banned by the club, reported by the viewer. */
const visibleAuthorSql = (userCol: string, clubCol: string, idCol: string) => `
		${notBlockedSql("$1", userCol)}
		AND NOT EXISTS (SELECT 1 FROM club_members gone
			WHERE gone.club_id = ${clubCol} AND gone.user_id = ${userCol}
			  AND gone.status IN ('removed', 'banned'))
		AND NOT EXISTS (SELECT 1 FROM club_message_reports rp
			WHERE rp.target_id = ${idCol} AND rp.reporter_id = $1)`;

const CURSOR_SQL = (col: string) => `(extract(epoch FROM ${col}) * 1000000)::bigint::text`;
const FROM_CURSOR_SQL = (param: string) =>
  `('epoch'::timestamptz + (${param}::bigint * interval '1 microsecond'))`;

const MESSAGE_SELECT = `
	SELECT m.message_id, m.club_id, m.kind, m.notice, m.body, m.image_url, m.image_aspect,
	       m.created_at, (m.pinned_at IS NOT NULL) AS pinned, m.poll_multi, m.poll_closes_at,
	       (m.poll_closes_at IS NOT NULL AND m.poll_closes_at <= now()) AS poll_closed,
	       ${CURSOR_SQL("m.created_at")} AS cursor,
	       ${PERSON_COLUMNS}, am.role AS author_role,
	       (SELECT COUNT(*)::int FROM club_message_replies r
	         WHERE r.message_id = m.message_id AND r.deleted_at IS NULL
	           AND ${visibleAuthorSql("r.user_id", "m.club_id", "r.reply_id")}) AS reply_count
	FROM club_messages m
	JOIN users u ON u.user_id = m.user_id
	LEFT JOIN club_members am
	  ON am.club_id = m.club_id AND am.user_id = m.user_id AND am.status = 'active'
	WHERE m.club_id = $2 AND m.deleted_at IS NULL
	  AND ${visibleAuthorSql("m.user_id", "m.club_id", "m.message_id")}`;

interface MessageRow {
  message_id: string;
  club_id: string;
  kind: string;
  notice: string | null;
  body: string;
  image_url: string | null;
  image_aspect: number | null;
  created_at: string;
  pinned: boolean;
  poll_multi: boolean;
  poll_closes_at: string | null;
  poll_closed: boolean;
  cursor: string;
  user_id: string;
  username: string | null;
  first_name: string | null;
  last_name: string | null;
  profile_image_url: string | null;
  author_role: string | null;
  reply_count: number;
}

interface OptionRow {
  message_id: string;
  option_id: string;
  label: string;
  votes: number;
  viewer_voted: boolean;
}

async function serveMessages(viewerId: string, viewerRole: string | null, rows: MessageRow[]) {
  const pollIds = rows.filter((r) => r.kind === "poll").map((r) => r.message_id);
  const options = pollIds.length
    ? await db.query<OptionRow>(
        `SELECT o.message_id, o.option_id, o.label,
				        (SELECT COUNT(*)::int FROM club_poll_votes v WHERE v.option_id = o.option_id) AS votes,
				        EXISTS (SELECT 1 FROM club_poll_votes v
				                 WHERE v.option_id = o.option_id AND v.user_id = $1) AS viewer_voted
				 FROM club_poll_options o
				 WHERE o.message_id = ANY($2::uuid[])
				 ORDER BY o.message_id, o.position`,
        [viewerId, pollIds],
      )
    : [];
  const voters = pollIds.length
    ? await db.query<{ message_id: string; n: number }>(
        `SELECT message_id, COUNT(DISTINCT user_id)::int AS n FROM club_poll_votes
				 WHERE message_id = ANY($1::uuid[]) GROUP BY message_id`,
        [pollIds],
      )
    : [];
  const votersBy = new Map(voters.map((v) => [v.message_id, v.n]));
  const isStaff = viewerRole === "owner" || viewerRole === "admin";

  return rows.map((r) => {
    const isSelf = r.user_id === viewerId;
    return {
      message_id: r.message_id,
      club_id: r.club_id,
      kind: r.kind,
      notice: r.notice,
      body: r.body,
      image_url: r.image_url,
      image_aspect: r.image_aspect,
      created_at: r.created_at,
      pinned: r.pinned,
      author: {
        user_id: r.user_id,
        username: r.username,
        first_name: r.first_name,
        last_name: r.last_name,
        profile_image_url: r.profile_image_url,
        role: r.author_role,
      },
      is_self: isSelf,
      can_delete: isSelf || isStaff,
      can_pin: isStaff,
      reply_count: r.reply_count,
      poll:
        r.kind === "poll"
          ? {
              multi: r.poll_multi,
              closes_at: r.poll_closes_at,
              closed: r.poll_closed,
              voters: votersBy.get(r.message_id) ?? 0,
              options: options
                .filter((o) => o.message_id === r.message_id)
                .map((o) => ({
                  option_id: o.option_id,
                  label: o.label,
                  votes: o.votes,
                  viewer_voted: o.viewer_voted,
                })),
            }
          : null,
    };
  });
}
export type ServedClubMessage = Awaited<ReturnType<typeof serveMessages>>[number];

/**
 * A page of the club's updates, newest first. The pinned message rides the
 * first page on its own, so it can sit at the top however old it is.
 */
export async function listClubMessages(
  viewerId: string,
  clubId: string,
  limit: number,
  before: string | null,
) {
  const club = await clubForMember(viewerId, clubId);
  const role = club.viewer_role ?? null;
  if (before !== null && !/^\d{1,19}$/.test(before)) throw bad("cursor_invalid");
  const rows = await db.query<MessageRow>(
    `${MESSAGE_SELECT}
		   AND ($3::text IS NULL OR m.created_at < ${FROM_CURSOR_SQL("$3")})
		 ORDER BY m.created_at DESC, m.message_id DESC
		 LIMIT $4`,
    [viewerId, clubId, before, limit + 1],
  );
  const page = rows.slice(0, limit);
  const pinned =
    before === null
      ? await db.query<MessageRow>(
          `${MESSAGE_SELECT} AND m.pinned_at IS NOT NULL
				 ORDER BY m.pinned_at DESC LIMIT 1`,
          [viewerId, clubId],
        )
      : [];
  const served = await serveMessages(viewerId, role, [...pinned, ...page]);
  return {
    pinned: pinned.length ? served[0] : null,
    items: served.slice(pinned.length),
    next_before: rows.length > limit ? page[page.length - 1].cursor : null,
    can_post: role !== "member" || club.members_can_post !== false,
    can_announce: role === "owner" || role === "admin",
  };
}

async function messageFor(viewerId: string, clubId: string, messageId: string) {
  if (typeof messageId !== "string" || !UUID_RE.test(messageId)) throw messageNotFound();
  const club = await clubForMember(viewerId, clubId);
  const rows = await db.query<MessageRow>(
    `${MESSAGE_SELECT} AND m.message_id = $3`,
    [viewerId, clubId, messageId],
  );
  if (!rows[0]) throw messageNotFound();
  return (await serveMessages(viewerId, club.viewer_role ?? null, rows))[0];
}

export async function getClubMessage(viewerId: string, clubId: string, messageId: string) {
  return { message: await messageFor(viewerId, clubId, messageId) };
}

// ─── Writes ────────────────────────────────────────────────────────────

/** The live message, locked. `message_not_found` for anything else. */
async function lockMessage(c: PoolClient, clubId: string, messageId: string) {
  if (typeof messageId !== "string" || !UUID_RE.test(messageId)) throw messageNotFound();
  const r = await c.query<{
    user_id: string;
    kind: string;
    poll_multi: boolean;
    poll_closed: boolean;
  }>(
    `SELECT user_id, kind, poll_multi,
		        (poll_closes_at IS NOT NULL AND poll_closes_at <= now()) AS poll_closed
		 FROM club_messages
		 WHERE message_id = $1 AND club_id = $2 AND deleted_at IS NULL
		 FOR UPDATE`,
    [messageId, clubId],
  );
  if (!r.rows[0]) throw messageNotFound();
  return r.rows[0];
}

/** Refuses before anything is written or uploaded. */
async function assertMayPost(
  c: PoolClient,
  clubId: string,
  userId: string,
  kind: ClubMessageKind,
) {
  const club = await lockClub(c, clubId);
  const me = await assertRole(c, clubId, userId, ANYONE);
  if (me.role !== "member") return;
  if (kind !== "message") throw new ClubError("staff_only", 403);
  if (club.members_can_post === false) throw new ClubError("posting_closed", 403);
}

export async function assertCanPostMessage(
  userId: string,
  clubId: string,
  kind: ClubMessageKind,
) {
  await tx((c) => assertMayPost(c, clubId, userId, kind));
}

export interface MessageImage {
  /** A bare `/uploads/posts/…` path. */
  url: string;
  aspect: number;
}

export async function createClubMessage(
  userId: string,
  clubId: string,
  parsed: ParsedMessage,
  image: MessageImage | null,
) {
  const messageId = await tx(async (c) => {
    await assertMayPost(c, clubId, userId, parsed.kind);
    const r = await c.query<{ message_id: string }>(
      `INSERT INTO club_messages (club_id, user_id, kind, notice, body, image_url,
			   image_aspect, poll_multi, poll_closes_at)
			 VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
			 RETURNING message_id`,
      [
        clubId,
        userId,
        parsed.kind,
        parsed.notice,
        parsed.body,
        image?.url ?? null,
        image?.aspect ?? null,
        parsed.pollMulti,
        parsed.pollClosesAt,
      ],
    );
    const id = r.rows[0].message_id;
    for (const [position, label] of parsed.pollOptions.entries()) {
      await c.query(
        `INSERT INTO club_poll_options (message_id, position, label) VALUES ($1, $2, $3)`,
        [id, position, label],
      );
    }
    return id;
  });
  // After the transaction, and never able to fail the post.
  if (parsed.kind === "message") {
    await notifyClubMessage(clubId, userId, messageId, parsed.body);
  } else {
    notifyClubAnnouncement(clubId, userId, messageId, parsed);
  }
  return { message: await messageFor(userId, clubId, messageId) };
}

/** The author deletes their own; an owner or admin takes down anyone's. */
export async function deleteClubMessage(userId: string, clubId: string, messageId: string) {
  await tx(async (c) => {
    await lockClub(c, clubId);
    const me = await assertRole(c, clubId, userId, ANYONE);
    const message = await lockMessage(c, clubId, messageId);
    const mine = message.user_id === userId;
    if (!mine && me.role === "member") throw new ClubError("not_allowed", 403);
    await c.query(
      `UPDATE club_messages SET deleted_at = now(), pinned_at = NULL, removed_by = $2
			 WHERE message_id = $1`,
      [messageId, mine ? null : userId],
    );
  });
}

/** One pinned message per club: pinning one lets go of the last. */
export async function pinClubMessage(
  userId: string,
  clubId: string,
  messageId: string,
  pinned: unknown,
) {
  if (typeof pinned !== "boolean") throw bad("pinned_invalid");
  await tx(async (c) => {
    await lockClub(c, clubId);
    await assertRole(c, clubId, userId, STAFF);
    await lockMessage(c, clubId, messageId);
    await c.query(
      `UPDATE club_messages SET pinned_at = NULL
			 WHERE club_id = $1 AND pinned_at IS NOT NULL`,
      [clubId],
    );
    if (pinned) {
      await c.query(`UPDATE club_messages SET pinned_at = now() WHERE message_id = $1`, [
        messageId,
      ]);
    }
  });
  return { message: await messageFor(userId, clubId, messageId) };
}

/** Replaces the member's vote. An empty list takes it back. */
export async function voteOnClubPoll(
  userId: string,
  clubId: string,
  messageId: string,
  optionIds: unknown,
) {
  if (
    !Array.isArray(optionIds) ||
    optionIds.some((o) => typeof o !== "string" || !UUID_RE.test(o)) ||
    new Set(optionIds).size !== optionIds.length
  ) {
    throw bad("options_invalid");
  }
  await tx(async (c) => {
    await lockClub(c, clubId);
    await assertRole(c, clubId, userId, ANYONE);
    const message = await lockMessage(c, clubId, messageId);
    if (message.kind !== "poll") throw bad("not_a_poll");
    if (message.poll_closed) throw new ClubError("poll_closed", 409);
    if (!message.poll_multi && optionIds.length > 1) throw bad("poll_single_choice");
    if (optionIds.length) {
      const known = await c.query<{ n: number }>(
        `SELECT COUNT(*)::int AS n FROM club_poll_options
				 WHERE message_id = $1 AND option_id = ANY($2::uuid[])`,
        [messageId, optionIds],
      );
      if (known.rows[0].n !== optionIds.length) throw bad("options_invalid");
    }
    await c.query(`DELETE FROM club_poll_votes WHERE message_id = $1 AND user_id = $2`, [
      messageId,
      userId,
    ]);
    for (const optionId of optionIds) {
      await c.query(
        `INSERT INTO club_poll_votes (option_id, user_id, message_id) VALUES ($1, $2, $3)`,
        [optionId, userId, messageId],
      );
    }
  });
  return { message: await messageFor(userId, clubId, messageId) };
}

// ─── Replies ───────────────────────────────────────────────────────────

const REPLY_SELECT = `
	SELECT r.reply_id, r.message_id, r.content, r.created_at,
	       ${PERSON_COLUMNS}, am.role AS author_role, m.user_id AS message_author
	FROM club_message_replies r
	JOIN club_messages m ON m.message_id = r.message_id
	JOIN users u ON u.user_id = r.user_id
	LEFT JOIN club_members am
	  ON am.club_id = m.club_id AND am.user_id = r.user_id AND am.status = 'active'
	WHERE m.club_id = $2 AND r.message_id = $3 AND r.deleted_at IS NULL
	  AND ${visibleAuthorSql("r.user_id", "m.club_id", "r.reply_id")}`;

interface ReplyRow {
  reply_id: string;
  message_id: string;
  content: string;
  created_at: string;
  user_id: string;
  username: string | null;
  first_name: string | null;
  last_name: string | null;
  profile_image_url: string | null;
  author_role: string | null;
}

const serveReply = (viewerId: string, viewerRole: string | null, r: ReplyRow) => ({
  reply_id: r.reply_id,
  message_id: r.message_id,
  content: r.content,
  created_at: r.created_at,
  author: {
    user_id: r.user_id,
    username: r.username,
    first_name: r.first_name,
    last_name: r.last_name,
    profile_image_url: r.profile_image_url,
    role: r.author_role,
  },
  is_self: r.user_id === viewerId,
  can_delete: r.user_id === viewerId || viewerRole === "owner" || viewerRole === "admin",
});

/** Oldest first, like a conversation. */
export async function listClubReplies(
  viewerId: string,
  clubId: string,
  messageId: string,
  limit: number,
  offset: number,
) {
  const message = await messageFor(viewerId, clubId, messageId);
  const club = await clubForMember(viewerId, clubId);
  const rows = await db.query<ReplyRow>(
    `${REPLY_SELECT}
		 ORDER BY r.created_at ASC, r.reply_id ASC
		 LIMIT $4 OFFSET $5`,
    [viewerId, clubId, messageId, limit + 1, offset],
  );
  return {
    message,
    replies: rows.slice(0, limit).map((r) => serveReply(viewerId, club.viewer_role ?? null, r)),
    has_more: rows.length > limit,
  };
}

export async function addClubReply(
  userId: string,
  clubId: string,
  messageId: string,
  content: unknown,
) {
  const text = parseText(content, CLUB_REPLY_MAX, "reply", true);
  if (!text) throw bad("reply_required");
  // The viewer must be able to see what they are replying to.
  await messageFor(userId, clubId, messageId);
  const { replyId, authorId, role } = await tx(async (c) => {
    await lockClub(c, clubId);
    const me = await assertRole(c, clubId, userId, ANYONE);
    const message = await lockMessage(c, clubId, messageId);
    const r = await c.query<{ reply_id: string }>(
      `INSERT INTO club_message_replies (message_id, user_id, content)
			 VALUES ($1, $2, $3) RETURNING reply_id`,
      [messageId, userId, text],
    );
    return { replyId: r.rows[0].reply_id, authorId: message.user_id, role: me.role };
  });
  await notifyClubReply(clubId, userId, authorId, messageId, text);
  const rows = await db.query<ReplyRow>(`${REPLY_SELECT} AND r.reply_id = $4`, [
    userId,
    clubId,
    messageId,
    replyId,
  ]);
  return { reply: serveReply(userId, role, rows[0]) };
}

export async function deleteClubReply(
  userId: string,
  clubId: string,
  messageId: string,
  replyId: string,
) {
  if (typeof replyId !== "string" || !UUID_RE.test(replyId)) throw replyNotFound();
  await tx(async (c) => {
    await lockClub(c, clubId);
    const me = await assertRole(c, clubId, userId, ANYONE);
    await lockMessage(c, clubId, messageId);
    const r = await c.query<{ user_id: string }>(
      `SELECT user_id FROM club_message_replies
			 WHERE reply_id = $1 AND message_id = $2 AND deleted_at IS NULL FOR UPDATE`,
      [replyId, messageId],
    );
    if (!r.rows[0]) throw replyNotFound();
    const mine = r.rows[0].user_id === userId;
    if (!mine && me.role === "member") throw new ClubError("not_allowed", 403);
    await c.query(
      `UPDATE club_message_replies SET deleted_at = now(), removed_by = $2 WHERE reply_id = $1`,
      [replyId, mine ? null : userId],
    );
  });
}

// ─── Reports ───────────────────────────────────────────────────────────

/**
 * Report a message, or one reply to it. The reporter stops seeing it at once
 * (every read drops what the viewer reported); the club's staff and our own
 * review decide the rest.
 */
export async function reportClubMessage(
  reporterId: string,
  clubId: string,
  messageId: string,
  replyId: string | null,
  reason: unknown,
  details: unknown,
) {
  if (!REPORT_REASONS.includes(reason as ReportReason)) throw bad("reason_invalid");
  const text = typeof details === "string" ? details.trim().slice(0, 1000) : null;
  if (replyId !== null && (typeof replyId !== "string" || !UUID_RE.test(replyId))) {
    throw replyNotFound();
  }
  await tx(async (c) => {
    await lockClub(c, clubId);
    await assertRole(c, clubId, reporterId, ANYONE);
    const message = await lockMessage(c, clubId, messageId);
    let authorId = message.user_id;
    if (replyId) {
      const r = await c.query<{ user_id: string }>(
        `SELECT user_id FROM club_message_replies
				 WHERE reply_id = $1 AND message_id = $2 AND deleted_at IS NULL`,
        [replyId, messageId],
      );
      if (!r.rows[0]) throw replyNotFound();
      authorId = r.rows[0].user_id;
    }
    if (authorId === reporterId) throw bad("own_content");
    await c.query(
      `INSERT INTO club_message_reports (message_id, target_type, target_id, reporter_id, reason, details)
			 VALUES ($1, $2, $3, $4, $5, $6)
			 ON CONFLICT (target_id, reporter_id) DO NOTHING`,
      [messageId, replyId ? "reply" : "message", replyId ?? messageId, reporterId, reason, text || null],
    );
  });
}
