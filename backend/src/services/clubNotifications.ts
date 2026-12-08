// Run Clubs pushes. Four types, all sent only to people whose build has Run
// Clubs (`run_clubs_v1`): no older build has a screen for them, and an inbox
// row that opens nothing is worse than no row.
//
// Every send is best-effort: a push failing must never fail the join, the
// invite or the share that caused it. Callers `await` these (so the inbox row
// exists when the request returns) and nothing here throws.

import { PostgresService } from "./DbService.js";
import { CLIENT_FEATURES, userSupports } from "./clientFeatures.js";
import { allowedRecipients } from "./notificationSettingsService.js";
import { sendPush, type NotificationType } from "./pushNotificationService.js";

const db = PostgresService.getInstance();

/** Staff told about one join request. A club has at most 5 owners, plus admins. */
const MAX_STAFF_RECIPIENTS = 20;
/** Members told about one new post. Post alerts are opt-in, so this is a backstop. */
const MAX_POST_RECIPIENTS = 200;

/** Members told about one announcement or poll. The official club has no member cap. */
const MAX_ANNOUNCEMENT_RECIPIENTS = 1000;

type ClubFeature = typeof CLIENT_FEATURES.runClubsV1 | typeof CLIENT_FEATURES.clubUpdatesV1;

async function nameOf(userId: string): Promise<string> {
  const rows = await db.query<{ first_name: string | null; username: string | null }>(
    `SELECT first_name, username FROM users WHERE user_id = $1`,
    [userId],
  );
  return rows[0]?.first_name?.trim() || rows[0]?.username?.trim() || "Someone";
}

async function clubName(clubId: string): Promise<string | null> {
  const rows = await db.query<{ name: string }>(
    `SELECT name FROM clubs WHERE club_id = $1 AND archived_at IS NULL`,
    [clubId],
  );
  return rows[0]?.name ?? null;
}

/** Send to each of `userIds` who has club pushes on and a build that knows them. */
async function send(
  userIds: string[],
  senderId: string,
  type: NotificationType,
  title: string,
  body: string,
  data: Record<string, string>,
  feature: ClubFeature = CLIENT_FEATURES.runClubsV1,
): Promise<number> {
  let sent = 0;
  for (const userId of await allowedRecipients(userIds, senderId, "club")) {
    if (!(await userSupports(userId, feature))) continue;
    await sendPush(
      userId,
      { title, body, type, data },
      { deviceFeature: { feature, supported: true } },
    );
    sent++;
  }
  return sent;
}

const safely = async (what: string, fn: () => Promise<number>): Promise<number> => {
  try {
    return await fn();
  } catch (err) {
    console.error(`[clubs] ${what} push failed:`, err);
    return 0;
  }
};

/** `$1` and the user column must not be blocked either way. */
const NOT_BLOCKED = (col: string) => `NOT EXISTS (
		SELECT 1 FROM user_blocks b
		WHERE (b.blocker_id = $1 AND b.blocked_id = ${col})
		   OR (b.blocker_id = ${col} AND b.blocked_id = $1))`;

/** Someone asked to join: tell the owners and admins who haven't muted the club. */
export const notifyJoinRequest = (clubId: string, requesterId: string) =>
  safely("join request", async () => {
    const name = await clubName(clubId);
    if (!name) return 0;
    const staff = await db.query<{ user_id: string }>(
      `SELECT m.user_id FROM club_members m
			 WHERE m.club_id = $2 AND m.status = 'active' AND m.role IN ('owner', 'admin')
			   AND NOT m.muted AND ${NOT_BLOCKED("m.user_id")}
			 ORDER BY (m.role = 'owner') DESC, m.joined_at ASC
			 LIMIT ${MAX_STAFF_RECIPIENTS}`,
      [requesterId, clubId],
    );
    return send(
      staff.map((s) => s.user_id),
      requesterId,
      "club_join_request",
      name,
      `${await nameOf(requesterId)} asked to join.`,
      { club_id: clubId, user_id: requesterId },
    );
  });

export const notifyInvite = (clubId: string, inviterId: string, targetId: string) =>
  safely("invite", async () => {
    const name = await clubName(clubId);
    if (!name) return 0;
    return send(
      [targetId],
      inviterId,
      "club_invite",
      name,
      `${await nameOf(inviterId)} invited you to join.`,
      { club_id: clubId, user_id: inviterId },
    );
  });

export const notifyApproved = (clubId: string, approverId: string, targetId: string) =>
  safely("approval", async () => {
    const name = await clubName(clubId);
    if (!name) return 0;
    return send([targetId], approverId, "club_request_approved", name, "You're in. Welcome to the club.", {
      club_id: clubId,
    });
  });

/**
 * Someone shared a post: tell the members who asked for post alerts. Opt-in
 * per club (`club_members.post_alerts`), because a club is mostly strangers
 * and the official club has no member cap.
 */
export const notifyClubPost = (clubId: string, authorId: string, postId: string) =>
  safely("post", async () => {
    const name = await clubName(clubId);
    if (!name) return 0;
    const members = await db.query<{ user_id: string }>(
      `SELECT m.user_id FROM club_members m
			 WHERE m.club_id = $2 AND m.status = 'active' AND m.post_alerts AND NOT m.muted
			   AND m.user_id <> $1 AND ${NOT_BLOCKED("m.user_id")}
			 ORDER BY m.joined_at ASC
			 LIMIT ${MAX_POST_RECIPIENTS}`,
      [authorId, clubId],
    );
    return send(
      members.map((m) => m.user_id),
      authorId,
      "club_post",
      name,
      `${await nameOf(authorId)} posted in the club.`,
      { club_id: clubId, post_id: postId, user_id: authorId },
    );
  });

// ─── Club Updates ──────────────────────────────────────────────────────

const snippet = (text: string, max = 110) => {
  const line = text.replace(/\s+/g, " ").trim();
  return line.length > max ? `${line.slice(0, max - 1).trimEnd()}…` : line;
};

/** The last announcement send, so a check can wait for it. */
export let lastAnnouncementPush: Promise<number> = Promise.resolve(0);

/**
 * An owner or admin announced something or opened a poll: tell every member
 * who hasn't muted the club. NOT awaited by the request (a big club is a lot
 * of sends); `lastAnnouncementPush` is the handle.
 */
export function notifyClubAnnouncement(
  clubId: string,
  authorId: string,
  messageId: string,
  message: { kind: string; notice: string | null; body: string },
): Promise<number> {
  lastAnnouncementPush = safely("announcement", async () => {
    const name = await clubName(clubId);
    if (!name) return 0;
    const members = await db.query<{ user_id: string }>(
      `SELECT m.user_id FROM club_members m
			 WHERE m.club_id = $2 AND m.status = 'active' AND NOT m.muted
			   AND m.user_id <> $1 AND ${NOT_BLOCKED("m.user_id")}
			 ORDER BY m.joined_at ASC
			 LIMIT ${MAX_ANNOUNCEMENT_RECIPIENTS}`,
      [authorId, clubId],
    );
    const words = snippet(message.body);
    const author = await nameOf(authorId);
    let body: string;
    if (message.kind === "poll") body = `New poll: ${words}`;
    else if (message.notice === "cancelled") body = words ? `Run cancelled: ${words}` : "Run cancelled.";
    else if (message.notice === "changed") body = words ? `Run changed: ${words}` : "Run changed.";
    else body = words ? `${author}: ${words}` : `${author} posted a photo.`;
    return send(
      members.map((m) => m.user_id),
      authorId,
      "club_announcement",
      name,
      body,
      { club_id: clubId, message_id: messageId, user_id: authorId },
      CLIENT_FEATURES.clubUpdatesV1,
    );
  });
  return lastAnnouncementPush;
}

/** A member's message: only to members who asked for post alerts. */
export const notifyClubMessage = (
  clubId: string,
  authorId: string,
  messageId: string,
  text: string,
) =>
  safely("message", async () => {
    const name = await clubName(clubId);
    if (!name) return 0;
    const members = await db.query<{ user_id: string }>(
      `SELECT m.user_id FROM club_members m
			 WHERE m.club_id = $2 AND m.status = 'active' AND m.post_alerts AND NOT m.muted
			   AND m.user_id <> $1 AND ${NOT_BLOCKED("m.user_id")}
			 ORDER BY m.joined_at ASC
			 LIMIT ${MAX_POST_RECIPIENTS}`,
      [authorId, clubId],
    );
    const words = snippet(text);
    const author = await nameOf(authorId);
    return send(
      members.map((m) => m.user_id),
      authorId,
      "club_message",
      name,
      words ? `${author}: ${words}` : `${author} posted a photo.`,
      { club_id: clubId, message_id: messageId, user_id: authorId },
      CLIENT_FEATURES.clubUpdatesV1,
    );
  });

/** Someone replied to your message. Not sent once you've left or muted the club. */
export const notifyClubReply = (
  clubId: string,
  replierId: string,
  authorId: string,
  messageId: string,
  text: string,
) =>
  safely("reply", async () => {
    if (replierId === authorId) return 0;
    const name = await clubName(clubId);
    if (!name) return 0;
    const author = await db.query<{ user_id: string }>(
      `SELECT m.user_id FROM club_members m
			 WHERE m.club_id = $2 AND m.user_id = $3 AND m.status = 'active' AND NOT m.muted
			   AND ${NOT_BLOCKED("m.user_id")}`,
      [replierId, clubId, authorId],
    );
    return send(
      author.map((a) => a.user_id),
      replierId,
      "club_reply",
      name,
      `${await nameOf(replierId)} replied: ${snippet(text)}`,
      { club_id: clubId, message_id: messageId, user_id: replierId },
      CLIENT_FEATURES.clubUpdatesV1,
    );
  });
