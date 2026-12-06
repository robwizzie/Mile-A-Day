// Run Clubs, phase 1 (docs/specs/run-clubs.md): clubs, membership, roles,
// the member-scoped leaderboard, stats and reports.
//
// Rules that hold through every door in this file:
//   - Ownership is the `owner` ROLE. A club has 1…MAX_OWNERS active owners.
//   - Nothing is hard-deleted: clubs are archived, memberships change status.
//   - Member rows read by someone else use FRIEND_SAFE_USER_COLUMNS.
//   - Blocks hold in both directions on every list of people.
//   - A member who set workouts to 'private' is left out of the leaderboard,
//     roll call and totals (they are still listed as a member).

import type { PoolClient } from "pg";
import { PostgresService } from "./DbService.js";
import { isPlusActive } from "./plusService.js";
import { containsBlockedTerm, graphemeCount } from "./nameModeration.js";
import { FRIEND_SAFE_USER_COLUMNS } from "./friendshipService.js";
import {
  REPORT_REASONS,
  type ReportReason,
  getBlockedIds,
} from "./moderationService.js";
import {
  getLeaderboard,
  periodStartDate,
  type LeaderboardMetric,
  type LeaderboardPage,
  type LeaderboardPeriod,
} from "./leaderboardService.js";
import {
  STREAK_QUALIFYING_MILES,
  STREAK_QUALIFYING_STEPS,
  stepGoalMetSql,
  userTodaySql,
  effectiveStreakSql,
} from "./streakFeatureCore.js";
import { countedWorkoutSql } from "./mileTime.js";
import { OWNER_NOT_PRIVATE_SQL } from "./visibilityService.js";
import {
  clubPostLiveSql,
  getClubFeed,
  type FeedEntryRow,
} from "./postService.js";
import {
  notifyApproved,
  notifyClubPost,
  notifyInvite,
  notifyJoinRequest,
} from "./clubNotifications.js";
import { deviceMeasuredWorkoutSql } from "./workoutService.js";
import { MIN_PLAUSIBLE_MILE_SECONDS } from "./mileTime.js";

const db = PostgresService.getInstance();

// ─── Limits ────────────────────────────────────────────────────────────

export const CLUB_MAX_OWNERS = 5;
/** Clubs one person may own. Official and partner clubs don't count. */
export const CLUB_MAX_OWNED = 2;
/** Clubs a free member may be in. Official and partner clubs don't count. */
export const CLUB_FREE_JOIN_LIMIT = 1;
export const CLUB_PLUS_JOIN_LIMIT = 5;
export const CLUB_COMMUNITY_MEMBER_CAP = 250;

export const CLUB_STYLES = ["in_person", "virtual", "anytime"] as const;
export const CLUB_ACTIVITIES = ["run", "walk", "both"] as const;
export const CLUB_JOIN_POLICIES = ["open", "request", "invite_only"] as const;
export const CLUB_VISIBILITIES = ["public", "unlisted"] as const;
/** A fixed list, so tags never need moderating. */
export const CLUB_TAGS = [
  "beginners",
  "walkers",
  "runners",
  "early_birds",
  "night_owls",
  "trail",
  "parents",
  "students",
  "over_50",
  "women",
  "dog_walkers",
  "speed",
  "distance",
  "social",
] as const;
const MAX_TAGS = 5;
const NAME_MAX = 40;
const NAME_MIN = 3;
const DESCRIPTION_MAX = 500;
const HOME_LABEL_MAX = 80;

export type ClubRole = "owner" | "admin" | "member";
export type ClubMemberStatus =
  | "active"
  | "pending"
  | "invited"
  | "left"
  | "removed"
  | "banned";

export const CLUB_MEMBER_ACTIONS = [
  "approve",
  "decline",
  "remove",
  "ban",
  "unban",
  "make_admin",
  "remove_admin",
  "make_owner",
  "remove_owner",
  "step_down",
] as const;
export type ClubMemberAction = (typeof CLUB_MEMBER_ACTIONS)[number];

/** A refusal the controller turns into `{ error: code, ...extra }`. */
export class ClubError extends Error {
  constructor(
    public code: string,
    public status: number,
    public extra: Record<string, unknown> = {},
  ) {
    super(code);
  }
}

const notFound = () => new ClubError("club_not_found", 404);

// ─── Rows ──────────────────────────────────────────────────────────────

export interface ClubRow {
  club_id: string;
  slug: string;
  name: string;
  description: string;
  avatar_url: string | null;
  banner_url: string | null;
  tags: string[];
  style: string;
  activity: string;
  join_policy: string;
  visibility: string;
  members_can_invite: boolean;
  members_can_post: boolean;
  home_label: string | null;
  home_lat: number | null;
  home_lng: number | null;
  timezone: string | null;
  created_by: string | null;
  is_partner: boolean;
  is_official: boolean;
  member_cap: number | null;
  created_at: string;
  archived_at: string | null;
  member_count?: number;
  viewer_status?: ClubMemberStatus | null;
  viewer_role?: ClubRole | null;
  viewer_muted?: boolean | null;
  viewer_post_alerts?: boolean | null;
}

export interface MemberRow {
  club_id: string;
  user_id: string;
  role: ClubRole;
  status: ClubMemberStatus;
}

const MEMBER_COUNT_SQL = `(SELECT COUNT(*)::int FROM club_members mc
	WHERE mc.club_id = c.club_id AND mc.status = 'active')`;

/** `$1` is the viewer. Adds the count and the viewer's own membership. */
const CLUB_SELECT_SQL = `SELECT c.*, ${MEMBER_COUNT_SQL} AS member_count,
		vm.status AS viewer_status, vm.role AS viewer_role, vm.muted AS viewer_muted,
		vm.post_alerts AS viewer_post_alerts
	FROM clubs c
	LEFT JOIN club_members vm ON vm.club_id = c.club_id AND vm.user_id = $1`;

export const clubShareUrl = (slug: string) => `https://mileaday.run/c/${slug}`;

function serveClub(row: ClubRow) {
  const isMember = row.viewer_status === "active";
  // A community club's meeting area is for members; a partner or official
  // club's is public (a shop wants to be found).
  const showPlace = isMember || row.is_partner || row.is_official;
  return {
    club_id: row.club_id,
    slug: row.slug,
    share_url: clubShareUrl(row.slug),
    name: row.name,
    description: row.description,
    avatar_url: row.avatar_url,
    banner_url: row.banner_url,
    tags: row.tags ?? [],
    style: row.style,
    activity: row.activity,
    join_policy: row.join_policy,
    visibility: row.visibility,
    members_can_invite: row.members_can_invite,
    members_can_post: row.members_can_post !== false,
    home_label: row.home_label,
    home_lat: showPlace ? row.home_lat : null,
    home_lng: showPlace ? row.home_lng : null,
    timezone: row.timezone,
    is_partner: row.is_partner,
    is_official: row.is_official,
    member_cap: row.member_cap,
    member_count: row.member_count ?? 0,
    created_at: row.created_at,
    archived: row.archived_at !== null,
    viewer:
      row.viewer_status && !["left", "removed"].includes(row.viewer_status)
        ? {
            status: row.viewer_status,
            role: row.viewer_status === "active" ? row.viewer_role : null,
            muted: row.viewer_muted === true,
            post_alerts: row.viewer_post_alerts === true,
          }
        : null,
  };
}
export type ServedClub = ReturnType<typeof serveClub>;

// ─── Transactions ──────────────────────────────────────────────────────

/** Run `fn` in one transaction on a checked-out client. */
export async function tx<T>(fn: (c: PoolClient) => Promise<T>): Promise<T> {
  const client = await db.getClient();
  const onError = () => {};
  client.on("error", onError);
  try {
    await client.query("BEGIN");
    const out = await fn(client);
    await client.query("COMMIT");
    return out;
  } catch (e) {
    await client.query("ROLLBACK").catch(() => {});
    throw e;
  } finally {
    client.removeListener("error", onError);
    client.release();
  }
}

/** Serialises one person's joins, so two at once can't both pass the limit. */
const lockUser = (c: PoolClient, userId: string) =>
  c.query(`SELECT pg_advisory_xact_lock(hashtext('club_user:' || $1::text))`, [
    userId,
  ]);

export async function lockClub(c: PoolClient, clubId: string): Promise<ClubRow> {
  const r = await c.query<ClubRow>(
    `SELECT * FROM clubs WHERE club_id = $1 FOR UPDATE`,
    [clubId],
  );
  if (!r.rows[0] || r.rows[0].archived_at) throw notFound();
  return r.rows[0];
}

async function memberRow(
  c: PoolClient,
  clubId: string,
  userId: string,
): Promise<MemberRow | null> {
  const r = await c.query<MemberRow>(
    `SELECT club_id, user_id, role, status FROM club_members
		 WHERE club_id = $1 AND user_id = $2`,
    [clubId, userId],
  );
  return r.rows[0] ?? null;
}

async function countOf(c: PoolClient, sql: string, params: unknown[]) {
  const r = await c.query<{ n: number }>(sql, params);
  return r.rows[0]?.n ?? 0;
}

/** Clubs that count toward a person's join limit. */
const joinedCount = (c: PoolClient, userId: string) =>
  countOf(
    c,
    `SELECT COUNT(*)::int AS n FROM club_members m
		 JOIN clubs cl ON cl.club_id = m.club_id
		 WHERE m.user_id = $1 AND m.status = 'active' AND cl.archived_at IS NULL
		   AND NOT cl.is_official AND NOT cl.is_partner`,
    [userId],
  );

/** Clubs that count toward a person's owned limit. */
const ownedCount = (c: PoolClient, userId: string) =>
  countOf(
    c,
    `SELECT COUNT(*)::int AS n FROM club_members m
		 JOIN clubs cl ON cl.club_id = m.club_id
		 WHERE m.user_id = $1 AND m.status = 'active' AND m.role = 'owner'
		   AND cl.archived_at IS NULL AND NOT cl.is_official AND NOT cl.is_partner`,
    [userId],
  );

const activeCount = (c: PoolClient, clubId: string) =>
  countOf(
    c,
    `SELECT COUNT(*)::int AS n FROM club_members
		 WHERE club_id = $1 AND status = 'active'`,
    [clubId],
  );

const ownerCount = (c: PoolClient, clubId: string) =>
  countOf(
    c,
    `SELECT COUNT(*)::int AS n FROM club_members
		 WHERE club_id = $1 AND status = 'active' AND role = 'owner'`,
    [clubId],
  );

const exempt = (club: ClubRow) => club.is_official || club.is_partner;

/** Throws unless `userId` has room for one more club. */
async function assertJoinRoom(
  c: PoolClient,
  club: ClubRow,
  userId: string,
  code: "join_limit" | "member_at_limit",
) {
  if (exempt(club)) return;
  const plus = await isPlusActive(userId);
  const limit = plus ? CLUB_PLUS_JOIN_LIMIT : CLUB_FREE_JOIN_LIMIT;
  const joined = await joinedCount(c, userId);
  if (joined >= limit) {
    throw new ClubError(code, code === "join_limit" ? 403 : 409, {
      limit,
      joined,
      plus_required: !plus,
    });
  }
}

async function assertNotFull(c: PoolClient, club: ClubRow) {
  if (club.member_cap === null) return;
  if ((await activeCount(c, club.club_id)) >= club.member_cap) {
    throw new ClubError("club_full", 409, { member_cap: club.member_cap });
  }
}

/** Make `userId` an active member (insert, or revive an old row). */
async function activate(
  c: PoolClient,
  clubId: string,
  userId: string,
  role: ClubRole = "member",
) {
  await c.query(
    `INSERT INTO club_members (club_id, user_id, role, status, joined_at)
		 VALUES ($1, $2, $3, 'active', now())
		 ON CONFLICT (club_id, user_id) DO UPDATE
		   SET role = EXCLUDED.role, status = 'active', joined_at = now(),
		       updated_at = now()`,
    [clubId, userId, role],
  );
}

async function setMember(
  c: PoolClient,
  clubId: string,
  userId: string,
  status: ClubMemberStatus,
  role: ClubRole,
) {
  await c.query(
    `UPDATE club_members SET status = $3, role = $4, updated_at = now()
		 WHERE club_id = $1 AND user_id = $2`,
    [clubId, userId, status, role],
  );
}

// ─── Input ─────────────────────────────────────────────────────────────

const CONTROL = /[\p{Cc}\u2028\u2029]/u;
const CONTROL_BUT_NEWLINE = /[^\P{Cc}\n]|[\u2028\u2029]/u;
// Person-name characters plus the punctuation club names use ("Tom & Co.").
const NAME_CHAR =
  /^(?:[\p{L}\p{M}\p{N} \-'.!&,:+#\/()]|\p{Extended_Pictographic}|\p{Regional_Indicator}|\p{Emoji_Modifier}|[\u200D\uFE0E\uFE0F\u20E3])$/u;

const fold = (s: string) => s.toLowerCase().replace(/[^a-z0-9]/g, "");
/** Names only we may use, so nobody passes as the official club. */
const RESERVED_NAME_PARTS = ["mileaday", "madrunclub", "official"];

export const bad = (code: string) => new ClubError(code, 400);

function parseName(input: unknown, official: boolean): string {
  if (typeof input !== "string") throw bad("name_required");
  if (CONTROL.test(input)) throw bad("name_characters");
  const name = input
    .normalize("NFC")
    .replace(/[\u2018\u2019\u02BC]/g, "'")
    .replace(/\s+/g, " ")
    .trim();
  if (graphemeCount(name) < NAME_MIN) throw bad("name_too_short");
  if (graphemeCount(name) > NAME_MAX) throw bad("name_too_long");
  for (const ch of name) if (!NAME_CHAR.test(ch)) throw bad("name_characters");
  if (containsBlockedTerm(name)) throw bad("name_not_allowed");
  if (!official && RESERVED_NAME_PARTS.some((p) => fold(name).includes(p))) {
    throw bad("name_not_allowed");
  }
  return name;
}

export function parseText(
  input: unknown,
  max: number,
  field: string,
  multiline: boolean,
): string {
  if (input === undefined || input === null) return "";
  if (typeof input !== "string") throw bad(`${field}_invalid`);
  if ((multiline ? CONTROL_BUT_NEWLINE : CONTROL).test(input)) {
    throw bad(`${field}_characters`);
  }
  const text = input.normalize("NFC").trim();
  if (text.length > max) throw bad(`${field}_too_long`);
  if (containsBlockedTerm(text)) throw bad(`${field}_not_allowed`);
  return text;
}

function parseEnum<T extends string>(
  input: unknown,
  allowed: readonly T[],
  field: string,
): T {
  if (typeof input !== "string" || !allowed.includes(input as T)) {
    throw bad(`${field}_invalid`);
  }
  return input as T;
}

function parseTags(input: unknown): string[] {
  if (input === undefined || input === null) return [];
  if (!Array.isArray(input)) throw bad("tags_invalid");
  const tags = [...new Set(input)];
  if (tags.length > MAX_TAGS) throw bad("tags_too_many");
  for (const t of tags) {
    if (!CLUB_TAGS.includes(t as (typeof CLUB_TAGS)[number])) {
      throw bad("tags_invalid");
    }
  }
  return tags as string[];
}

function parseTimezone(input: unknown): string | null {
  if (input === undefined || input === null || input === "") return null;
  if (typeof input !== "string" || input.length > 64) throw bad("timezone_invalid");
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: input });
  } catch {
    throw bad("timezone_invalid");
  }
  return input;
}

function parseCoord(input: unknown, max: number): number | null {
  if (input === undefined || input === null) return null;
  const n = Number(input);
  if (typeof input !== "number" || !Number.isFinite(n) || Math.abs(n) > max) {
    throw bad("home_invalid");
  }
  return n;
}

/** The settable fields. Only the keys present in `body` are returned. */
function parseFields(body: any, official: boolean) {
  const out: Record<string, unknown> = {};
  if (!body || typeof body !== "object") throw bad("invalid_body");
  if ("name" in body) out.name = parseName(body.name, official);
  if ("description" in body) {
    out.description = parseText(body.description, DESCRIPTION_MAX, "description", true);
  }
  if ("style" in body) out.style = parseEnum(body.style, CLUB_STYLES, "style");
  if ("activity" in body) {
    out.activity = parseEnum(body.activity, CLUB_ACTIVITIES, "activity");
  }
  if ("join_policy" in body) {
    out.join_policy = parseEnum(body.join_policy, CLUB_JOIN_POLICIES, "join_policy");
  }
  if ("visibility" in body) {
    out.visibility = parseEnum(body.visibility, CLUB_VISIBILITIES, "visibility");
  }
  if ("tags" in body) out.tags = parseTags(body.tags);
  if ("members_can_invite" in body) {
    if (typeof body.members_can_invite !== "boolean") {
      throw bad("members_can_invite_invalid");
    }
    out.members_can_invite = body.members_can_invite;
  }
  if ("members_can_post" in body) {
    if (typeof body.members_can_post !== "boolean") {
      throw bad("members_can_post_invalid");
    }
    out.members_can_post = body.members_can_post;
  }
  if ("home_label" in body) {
    out.home_label = parseText(body.home_label, HOME_LABEL_MAX, "home_label", false) || null;
  }
  if ("home_lat" in body || "home_lng" in body) {
    const lat = parseCoord(body.home_lat, 90);
    const lng = parseCoord(body.home_lng, 180);
    if ((lat === null) !== (lng === null)) throw bad("home_invalid");
    out.home_lat = lat;
    out.home_lng = lng;
  }
  if ("timezone" in body) out.timezone = parseTimezone(body.timezone);
  return out;
}

const RESERVED_SLUGS = new Set([
  "mine",
  "browse",
  "by-slug",
  "new",
  "create",
  "admin",
  "official",
  "mad-run-club",
  "mile-a-day",
]);

function slugBase(name: string): string {
  const s = name
    .normalize("NFKD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/&/g, " and ")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 40)
    .replace(/-+$/g, "");
  return s.length >= 3 ? s : "club";
}

async function freeSlug(c: PoolClient, name: string): Promise<string> {
  const base = slugBase(name);
  for (let i = 1; i < 50; i++) {
    const slug = i === 1 ? base : `${base}-${i}`;
    if (RESERVED_SLUGS.has(slug)) continue;
    const taken = await c.query(`SELECT 1 FROM clubs WHERE slug = $1`, [slug]);
    if (!taken.rows.length) return slug;
  }
  return `${base}-${Date.now().toString(36)}`;
}

// ─── Reads ─────────────────────────────────────────────────────────────

async function clubFor(
  viewerId: string,
  by: "club_id" | "slug",
  value: string,
): Promise<ClubRow> {
  const rows = await db.query<ClubRow>(
    `${CLUB_SELECT_SQL} WHERE c.${by} = $2`,
    [viewerId, value],
  );
  const row = rows[0];
  // An archived club is gone for everyone but the people who were in it.
  if (!row || (row.archived_at && row.viewer_status !== "active")) {
    throw notFound();
  }
  return row;
}

/** The club, for a viewer who must be an active member. */
export async function clubForMember(viewerId: string, clubId: string): Promise<ClubRow> {
  const row = await clubFor(viewerId, "club_id", clubId);
  if (row.viewer_status !== "active") throw new ClubError("members_only", 403);
  return row;
}

export const PERSON_COLUMNS = `u.user_id, u.username, u.first_name, u.last_name, u.profile_image_url`;

/** `viewerParam` and `u` must not be blocked in either direction. */
export const notBlockedSql = (viewerParam: string, userCol: string) => `NOT EXISTS (
		SELECT 1 FROM user_blocks b
		WHERE (b.blocker_id = ${viewerParam} AND b.blocked_id = ${userCol})
		   OR (b.blocker_id = ${userCol} AND b.blocked_id = ${viewerParam}))`;

async function ownersOf(viewerId: string, clubId: string) {
  return db.query(
    `SELECT ${PERSON_COLUMNS}
		 FROM club_members m JOIN users u ON u.user_id = m.user_id
		 WHERE m.club_id = $2 AND m.status = 'active' AND m.role = 'owner'
		   AND ${notBlockedSql("$1", "m.user_id")}
		 ORDER BY m.joined_at ASC`,
    [viewerId, clubId],
  );
}

export async function getClub(
  viewerId: string,
  ref: { clubId: string } | { slug: string },
) {
  const row =
    "clubId" in ref
      ? await clubFor(viewerId, "club_id", ref.clubId)
      : await clubFor(viewerId, "slug", ref.slug.toLowerCase());
  return { club: serveClub(row), owners: await ownersOf(viewerId, row.club_id) };
}

export async function getLimits(userId: string) {
  const plus = await isPlusActive(userId);
  const counts = await tx(async (c) => ({
    joined: await joinedCount(c, userId),
    owned: await ownedCount(c, userId),
  }));
  return {
    is_plus: plus,
    joined: counts.joined,
    join_limit: plus ? CLUB_PLUS_JOIN_LIMIT : CLUB_FREE_JOIN_LIMIT,
    owned: counts.owned,
    owned_limit: CLUB_MAX_OWNED,
    can_create: plus,
  };
}

/** The viewer's clubs: active first, then invites and open requests. */
export async function listMyClubs(viewerId: string) {
  const rows = await db.query<ClubRow>(
    `${CLUB_SELECT_SQL}
		 WHERE vm.status IN ('active', 'invited', 'pending') AND c.archived_at IS NULL
		 ORDER BY (vm.status = 'active') DESC, c.is_official DESC, vm.joined_at ASC NULLS LAST,
		          vm.created_at ASC`,
    [viewerId],
  );
  return { clubs: rows.map(serveClub), limits: await getLimits(viewerId) };
}

export interface BrowseArgs {
  q?: string;
  style?: string;
  activity?: string;
  tag?: string;
  limit: number;
  offset: number;
}

const likeEscape = (s: string) => s.replace(/[\\%_]/g, (m) => `\\${m}`);

export async function browseClubs(viewerId: string, args: BrowseArgs) {
  const params: unknown[] = [viewerId];
  const wheres = [`c.visibility = 'public'`, `c.archived_at IS NULL`];
  // A club that banned the viewer doesn't show up for them.
  wheres.push(`COALESCE(vm.status, '') <> 'banned'`);
  if (args.q && args.q.trim()) {
    params.push(`%${likeEscape(args.q.trim().slice(0, NAME_MAX))}%`);
    wheres.push(`c.name ILIKE $${params.length}`);
  }
  if (args.style) {
    params.push(parseEnum(args.style, CLUB_STYLES, "style"));
    wheres.push(`c.style = $${params.length}`);
  }
  if (args.activity) {
    params.push(parseEnum(args.activity, CLUB_ACTIVITIES, "activity"));
    wheres.push(`c.activity = $${params.length}`);
  }
  if (args.tag) {
    params.push(parseEnum(args.tag, CLUB_TAGS, "tag"));
    wheres.push(`$${params.length} = ANY(c.tags)`);
  }
  params.push(args.limit + 1, args.offset);
  const rows = await db.query<ClubRow>(
    `${CLUB_SELECT_SQL}
		 WHERE ${wheres.join(" AND ")}
		 ORDER BY c.is_official DESC, c.is_partner DESC, member_count DESC,
		          c.created_at ASC, c.club_id ASC
		 LIMIT $${params.length - 1} OFFSET $${params.length}`,
    params,
  );
  return {
    clubs: rows.slice(0, args.limit).map(serveClub),
    has_more: rows.length > args.limit,
  };
}

// ─── Create, edit, archive ─────────────────────────────────────────────

export async function createClub(userId: string, body: unknown) {
  if (!(await isPlusActive(userId))) throw new ClubError("plus_required", 403);
  const f = parseFields(body, false);
  for (const key of ["name", "style", "activity", "join_policy"]) {
    if (!(key in f)) throw bad(`${key}_required`);
  }
  const clubId = await tx(async (c) => {
    await lockUser(c, userId);
    if ((await ownedCount(c, userId)) >= CLUB_MAX_OWNED) {
      throw new ClubError("owned_limit", 409, { limit: CLUB_MAX_OWNED });
    }
    if ((await joinedCount(c, userId)) >= CLUB_PLUS_JOIN_LIMIT) {
      throw new ClubError("join_limit", 403, {
        limit: CLUB_PLUS_JOIN_LIMIT,
        joined: CLUB_PLUS_JOIN_LIMIT,
        plus_required: false,
      });
    }
    const slug = await freeSlug(c, f.name as string);
    const r = await c.query<{ club_id: string }>(
      `INSERT INTO clubs (slug, name, description, style, activity, join_policy,
			   visibility, tags, members_can_invite, home_label, home_lat, home_lng,
			   timezone, created_by, member_cap)
			 VALUES ($1, $2, $3, $4, $5, $6, $7, $8::text[], $9, $10, $11, $12, $13, $14, $15)
			 RETURNING club_id`,
      [
        slug,
        f.name,
        f.description ?? "",
        f.style,
        f.activity,
        f.join_policy,
        f.visibility ?? "public",
        f.tags ?? [],
        f.members_can_invite ?? false,
        f.home_label ?? null,
        f.home_lat ?? null,
        f.home_lng ?? null,
        f.timezone ?? null,
        userId,
        CLUB_COMMUNITY_MEMBER_CAP,
      ],
    );
    if (f.members_can_post === false) {
      await c.query(`UPDATE clubs SET members_can_post = FALSE WHERE club_id = $1`, [
        r.rows[0].club_id,
      ]);
    }
    await activate(c, r.rows[0].club_id, userId, "owner");
    return r.rows[0].club_id;
  });
  return getClub(userId, { clubId });
}

const UPDATABLE = [
  "name",
  "description",
  "style",
  "activity",
  "join_policy",
  "visibility",
  "tags",
  "members_can_invite",
  "members_can_post",
  "home_label",
  "home_lat",
  "home_lng",
  "timezone",
] as const;

export async function updateClub(userId: string, clubId: string, body: unknown) {
  await tx(async (c) => {
    const club = await lockClub(c, clubId);
    await assertRole(c, clubId, userId, ["owner"]);
    const f = parseFields(body, club.is_official);
    const sets: string[] = [];
    const params: unknown[] = [clubId];
    for (const key of UPDATABLE) {
      if (!(key in f)) continue;
      params.push(f[key]);
      sets.push(`${key} = $${params.length}${key === "tags" ? "::text[]" : ""}`);
    }
    if (!sets.length) return;
    await c.query(
      `UPDATE clubs SET ${sets.join(", ")}, updated_at = now() WHERE club_id = $1`,
      params,
    );
  });
  return getClub(userId, { clubId });
}

/** Written only by the upload route. `null` clears it. */
export async function setClubAvatar(
  userId: string,
  clubId: string,
  avatarUrl: string | null,
): Promise<string | null> {
  return tx(async (c) => {
    const club = await lockClub(c, clubId);
    await assertRole(c, clubId, userId, ["owner"]);
    await c.query(
      `UPDATE clubs SET avatar_url = $2, updated_at = now() WHERE club_id = $1`,
      [clubId, avatarUrl],
    );
    return club.avatar_url;
  });
}

export async function assertClubOwner(userId: string, clubId: string) {
  await tx(async (c) => {
    await lockClub(c, clubId);
    await assertRole(c, clubId, userId, ["owner"]);
  });
}

export async function archiveClub(userId: string, clubId: string) {
  await tx(async (c) => {
    const club = await lockClub(c, clubId);
    await assertRole(c, clubId, userId, ["owner"]);
    if (club.is_official) throw new ClubError("official_club", 403);
    await c.query(
      `UPDATE clubs SET archived_at = now(), updated_at = now() WHERE club_id = $1`,
      [clubId],
    );
  });
}

// ─── Membership ────────────────────────────────────────────────────────

export async function assertRole(
  c: PoolClient,
  clubId: string,
  userId: string,
  roles: ClubRole[],
): Promise<MemberRow> {
  const m = await memberRow(c, clubId, userId);
  if (!m || m.status !== "active") throw new ClubError("members_only", 403);
  if (!roles.includes(m.role)) throw new ClubError("not_allowed", 403);
  return m;
}

export async function joinClub(
  userId: string,
  clubId: string,
): Promise<{ status: "active" | "pending" }> {
  const out = await joinClubTx(userId, clubId);
  if (out.asked) await notifyJoinRequest(clubId, userId);
  return { status: out.status };
}

/** `asked`: this call is what put the request in (a repeat call isn't). */
function joinClubTx(
  userId: string,
  clubId: string,
): Promise<{ status: "active" | "pending"; asked?: boolean }> {
  return tx(async (c) => {
    await lockUser(c, userId);
    const club = await lockClub(c, clubId);
    const m = await memberRow(c, clubId, userId);
    if (m?.status === "active") return { status: "active" as const };
    if (m?.status === "banned") throw new ClubError("banned", 403);

    const invited = m?.status === "invited";
    if (!invited && club.join_policy === "invite_only") {
      throw new ClubError("invite_only", 403);
    }
    await assertJoinRoom(c, club, userId, "join_limit");
    if (!invited && club.join_policy === "request") {
      await c.query(
        `INSERT INTO club_members (club_id, user_id, role, status)
				 VALUES ($1, $2, 'member', 'pending')
				 ON CONFLICT (club_id, user_id) DO UPDATE
				   SET status = 'pending', role = 'member', updated_at = now()`,
        [clubId, userId],
      );
      return { status: "pending" as const, asked: m?.status !== "pending" };
    }
    await assertNotFull(c, club);
    await activate(c, clubId, userId);
    return { status: "active" as const };
  });
}

/** Leave the club, or withdraw a request, or turn down an invite. */
export async function leaveClub(userId: string, clubId: string) {
  await tx(async (c) => {
    await lockClub(c, clubId);
    const m = await memberRow(c, clubId, userId);
    if (!m || ["left", "removed", "banned"].includes(m.status)) return;
    if (m.status === "active" && m.role === "owner") {
      if ((await ownerCount(c, clubId)) <= 1) {
        throw new ClubError("last_owner", 409);
      }
    }
    await setMember(c, clubId, userId, "left", "member");
  });
}

/**
 * Invite a friend. Friends only, so a club can't be used to message strangers:
 * anyone else gets the link or the QR code.
 */
export async function inviteToClub(
  actorId: string,
  clubId: string,
  targetId: string,
): Promise<{ status: "invited" | "active" }> {
  if (typeof targetId !== "string" || !targetId || targetId === actorId) {
    throw bad("user_id_invalid");
  }
  const out = await inviteTx(actorId, clubId, targetId);
  if (out.fresh && out.status === "invited") await notifyInvite(clubId, actorId, targetId);
  if (out.status === "active") await notifyApproved(clubId, actorId, targetId);
  return { status: out.status };
}

/** `fresh`: this call is what put the invite in (a repeat call isn't). */
function inviteTx(
  actorId: string,
  clubId: string,
  targetId: string,
): Promise<{ status: "invited" | "active"; fresh?: boolean }> {
  return tx(async (c) => {
    await lockUser(c, targetId);
    const club = await lockClub(c, clubId);
    const actor = await assertRole(c, clubId, actorId, ["owner", "admin", "member"]);
    const staff = actor.role !== "member";
    if (!staff && !club.members_can_invite) throw new ClubError("not_allowed", 403);

    const ok = await c.query(
      `SELECT 1 FROM friendships f
			 WHERE f.user_id = $1 AND f.friend_id = $2 AND f.status = 'accepted'
			   AND ${notBlockedSql("$1", "$2")}`,
      [actorId, targetId],
    );
    if (!ok.rows.length) throw new ClubError("not_a_friend", 403);

    const m = await memberRow(c, clubId, targetId);
    if (m?.status === "active") throw new ClubError("already_member", 409);
    // Never say WHY to a plain member: a ban is the club staff's business.
    if (m?.status === "banned") {
      throw new ClubError(staff ? "banned" : "cannot_invite", 409);
    }
    if (m?.status === "pending" && staff) {
      await assertJoinRoom(c, club, targetId, "member_at_limit");
      await assertNotFull(c, club);
      await activate(c, clubId, targetId);
      return { status: "active" as const };
    }
    if (m?.status === "pending") return { status: "invited" as const };
    await c.query(
      `INSERT INTO club_members (club_id, user_id, role, status, invited_by)
			 VALUES ($1, $2, 'member', 'invited', $3)
			 ON CONFLICT (club_id, user_id) DO UPDATE
			   SET status = 'invited', role = 'member', invited_by = EXCLUDED.invited_by,
			       updated_at = now()`,
      [clubId, targetId, actorId],
    );
    return { status: "invited" as const, fresh: m?.status !== "invited" };
  });
}

/** A member's own switches for one club. Absent keys are left as they are. */
export async function setClubNotifications(
  userId: string,
  clubId: string,
  prefs: { muted?: boolean; post_alerts?: boolean },
) {
  const given = [prefs?.muted, prefs?.post_alerts].filter((v) => v !== undefined);
  if (!given.length || given.some((v) => typeof v !== "boolean")) throw bad("notifications_invalid");
  const rows = await db.query(
    `UPDATE club_members
		 SET muted = COALESCE($3::boolean, muted),
		     post_alerts = COALESCE($4::boolean, post_alerts), updated_at = now()
		 WHERE club_id = $1 AND user_id = $2 AND status = 'active'
		 RETURNING muted, post_alerts`,
    [clubId, userId, prefs.muted ?? null, prefs.post_alerts ?? null],
  );
  if (!rows.length) throw new ClubError("members_only", 403);
  return rows[0];
}

/**
 * Every change one member makes to another (or to themself, for `step_down`).
 * Admins run the club day to day; owners decide who is in charge.
 */
export async function updateClubMember(
  actorId: string,
  clubId: string,
  targetId: string,
  action: ClubMemberAction,
) {
  if (!CLUB_MEMBER_ACTIONS.includes(action)) throw bad("action_invalid");
  await updateClubMemberTx(actorId, clubId, targetId, action);
  if (action === "approve") await notifyApproved(clubId, actorId, targetId);
}

function updateClubMemberTx(
  actorId: string,
  clubId: string,
  targetId: string,
  action: ClubMemberAction,
): Promise<void> {
  return tx(async (c) => {
    if (action === "approve" || action === "make_owner") await lockUser(c, targetId);
    const club = await lockClub(c, clubId);
    const actor = await assertRole(c, clubId, actorId, ["owner", "admin", "member"]);
    const self = actorId === targetId;
    if (self !== (action === "step_down")) throw bad("action_invalid");
    const target = await memberRow(c, clubId, targetId);
    if (!target) throw new ClubError("member_not_found", 404);

    const staff = actor.role !== "member";
    const owner = actor.role === "owner";
    const need = (ok: boolean) => {
      if (!ok) throw new ClubError("not_allowed", 403);
    };
    const state = (ok: boolean) => {
      if (!ok) throw new ClubError("member_not_found", 404);
    };
    /** An admin may act on members only; an owner on members and admins. */
    const outranks = () =>
      target.status !== "active" ||
      target.role === "member" ||
      (owner && target.role === "admin");

    switch (action) {
      case "approve":
        need(staff);
        state(target.status === "pending");
        await assertJoinRoom(c, club, targetId, "member_at_limit");
        await assertNotFull(c, club);
        await activate(c, clubId, targetId);
        return;
      case "decline":
        need(staff);
        state(target.status === "pending" || target.status === "invited");
        await setMember(c, clubId, targetId, "removed", "member");
        return;
      case "remove":
        need(staff);
        state(target.status === "active");
        need(outranks());
        await setMember(c, clubId, targetId, "removed", "member");
        return;
      case "ban":
        need(staff);
        state(target.status !== "banned");
        need(outranks());
        await setMember(c, clubId, targetId, "banned", "member");
        return;
      case "unban":
        need(staff);
        state(target.status === "banned");
        await setMember(c, clubId, targetId, "removed", "member");
        return;
      case "make_admin":
        need(owner);
        state(target.status === "active" && target.role === "member");
        await setMember(c, clubId, targetId, "active", "admin");
        return;
      case "remove_admin":
        need(owner);
        state(target.status === "active" && target.role === "admin");
        await setMember(c, clubId, targetId, "active", "member");
        return;
      case "make_owner":
        need(owner);
        state(target.status === "active" && target.role !== "owner");
        if ((await ownerCount(c, clubId)) >= CLUB_MAX_OWNERS) {
          throw new ClubError("owner_limit", 409, { limit: CLUB_MAX_OWNERS });
        }
        if (!exempt(club) && (await ownedCount(c, targetId)) >= CLUB_MAX_OWNED) {
          throw new ClubError("member_owned_limit", 409, { limit: CLUB_MAX_OWNED });
        }
        await setMember(c, clubId, targetId, "active", "owner");
        return;
      case "remove_owner":
        // Only the person who started the club, so a co-owner added last week
        // can't take it from them.
        need(owner && club.created_by === actorId);
        state(target.status === "active" && target.role === "owner");
        await setMember(c, clubId, targetId, "active", "admin");
        return;
      case "step_down":
        need(owner);
        if ((await ownerCount(c, clubId)) <= 1) {
          throw new ClubError("last_owner", 409);
        }
        await setMember(c, clubId, actorId, "active", "admin");
        return;
    }
  });
}

// ─── People ────────────────────────────────────────────────────────────

const ROLE_RANK_SQL = `CASE m.role WHEN 'owner' THEN 0 WHEN 'admin' THEN 1 ELSE 2 END`;

export async function listClubMembers(
  viewerId: string,
  clubId: string,
  limit: number,
  offset: number,
) {
  const club = await clubForMember(viewerId, clubId);
  const rows = await db.query(
    `SELECT ${FRIEND_SAFE_USER_COLUMNS}, m.role,
				to_char(m.joined_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS joined_at,
				EXISTS (SELECT 1 FROM friendships f
					WHERE f.user_id = $1 AND f.friend_id = m.user_id AND f.status = 'accepted') AS is_friend,
				(m.user_id = $1) AS is_current_user
		 FROM club_members m JOIN users u ON u.user_id = m.user_id
		 WHERE m.club_id = $2 AND m.status = 'active'
		   AND ${notBlockedSql("$1", "m.user_id")}
		 ORDER BY ${ROLE_RANK_SQL}, m.joined_at ASC, m.user_id ASC
		 LIMIT $3 OFFSET $4`,
    [viewerId, clubId, limit + 1, offset],
  );
  return {
    members: rows.slice(0, limit),
    has_more: rows.length > limit,
    total_count: club.member_count ?? 0,
  };
}

/** Open join requests, invites out, and bans. Owners and admins only. */
export async function listClubRequests(viewerId: string, clubId: string) {
  const club = await clubForMember(viewerId, clubId);
  if (club.viewer_role === "member") throw new ClubError("not_allowed", 403);
  const rows = await db.query<{ status: string }>(
    `SELECT ${FRIEND_SAFE_USER_COLUMNS}, m.status,
				to_char(m.updated_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') AS since
		 FROM club_members m JOIN users u ON u.user_id = m.user_id
		 WHERE m.club_id = $1 AND m.status IN ('pending', 'invited', 'banned')
		 ORDER BY m.updated_at ASC
		 LIMIT 200`,
    [clubId],
  );
  const of = (s: string) => rows.filter((r) => r.status === s);
  return { requests: of("pending"), invited: of("invited"), banned: of("banned") };
}

// ─── Leaderboard and stats ─────────────────────────────────────────────

/**
 * Who is ranked and counted: active members who haven't gone private, minus
 * anyone blocked either way with the viewer. The viewer is always in it.
 */
async function rankedMemberIds(viewerId: string, clubId: string): Promise<string[]> {
  const rows = await db.query<{ user_id: string }>(
    `SELECT m.user_id FROM club_members m
		 WHERE m.club_id = $2 AND m.status = 'active'
		   AND (m.user_id = $1 OR (${OWNER_NOT_PRIVATE_SQL("m.user_id")}
		        AND ${notBlockedSql("$1", "m.user_id")}))`,
    [viewerId, clubId],
  );
  return rows.map((r) => r.user_id);
}

export async function getClubLeaderboard(
  viewerId: string,
  clubId: string,
  metric: LeaderboardMetric,
  period: LeaderboardPeriod,
  limit: number,
  offset: number,
): Promise<LeaderboardPage> {
  await clubForMember(viewerId, clubId);
  return getLeaderboard({
    metric,
    period,
    userId: viewerId,
    limit,
    offset,
    scopeUserIds: await rankedMemberIds(viewerId, clubId),
  });
}

interface ClubAggregate {
  counted_members: number;
  done_today: number;
  /** Members done today, longest streak first. Capped. */
  done_user_ids: string[];
  miles_week: number;
  miles_month: number;
  miles_since_joining: number;
}

const STATS_TTL_MS = 60_000;
const DONE_IDS_CAP = 200;
const ROLL_CALL_FACES = 30;
const statsCache = new Map<string, { at: number; value: ClubAggregate }>();

/** Test hook: the cache would otherwise outlive a check's seeded rows. */
export function clearClubStatsCache() {
  statsCache.clear();
  highlightsCache.clear();
}

/**
 * The club-wide numbers, the same for every viewer, so they cache per club.
 * Miles count from the day each member joined, so a club's total is what its
 * members did AS members.
 */
async function clubAggregate(clubId: string): Promise<ClubAggregate> {
  const hit = statsCache.get(clubId);
  if (hit && Date.now() - hit.at < STATS_TTL_MS) return hit.value;

  const counted = `m.club_id = $1 AND m.status = 'active' AND ${OWNER_NOT_PRIVATE_SQL("m.user_id")}`;
  const [miles] = await db.query<{ week: number; month: number; total: number }>(
    `SELECT COALESCE(SUM(w.distance) FILTER (WHERE w.local_date >= $2::date), 0)::float AS week,
				COALESCE(SUM(w.distance) FILTER (WHERE w.local_date >= $3::date), 0)::float AS month,
				COALESCE(SUM(w.distance), 0)::float AS total
		 FROM club_members m
		 JOIN workouts w ON w.user_id = m.user_id
		 WHERE ${counted}
		   AND w.local_date >= (m.joined_at AT TIME ZONE 'UTC')::date
		   AND ${countedWorkoutSql("w")}`,
    [clubId, periodStartDate("week"), periodStartDate("month")],
  );
  // "Done today" is the streak rule (0.95 mi or the step goal) on each
  // member's own local day.
  const roll = await db.query<{ user_id: string; done: boolean }>(
    `SELECT m.user_id,
				(COALESCE((SELECT SUM(w.distance) FROM workouts w
					WHERE w.user_id = m.user_id AND w.local_date = ${userTodaySql("u")}
					  AND ${countedWorkoutSql("w")}), 0) >= ${STREAK_QUALIFYING_MILES}
				 OR ${stepGoalMetSql("m.user_id", userTodaySql("u"))}) AS done
		 FROM club_members m JOIN users u ON u.user_id = m.user_id
		 WHERE ${counted}
		 ORDER BY u.current_streak DESC NULLS LAST, m.joined_at ASC`,
    [clubId],
  );
  const done = roll.filter((r) => r.done);
  const value: ClubAggregate = {
    counted_members: roll.length,
    done_today: done.length,
    done_user_ids: done.slice(0, DONE_IDS_CAP).map((r) => r.user_id),
    miles_week: miles?.week ?? 0,
    miles_month: miles?.month ?? 0,
    miles_since_joining: miles?.total ?? 0,
  };
  statsCache.set(clubId, { at: Date.now(), value });
  return value;
}

// ─── Streak, records, weekly awards ────────────────────────────────────

/** One candidate for a record or an award: who, and their number. */
interface Ranked {
  user_id: string;
  value: number;
  /** The day it happened, where there is one. */
  on?: string | null;
}

interface ClubHighlights {
  streak_days: number;
  /** The streak ran to the edge of the window we look at: "at least". */
  streak_capped: boolean;
  records: Record<"longest_workout" | "fastest_mile" | "longest_streak", Ranked[]>;
  week: { starts_on: string; ends_on: string };
  awards: Record<"most_miles" | "biggest_jump" | "early_bird" | "most_hype", Ranked[]>;
}

const HIGHLIGHTS_TTL_MS = 10 * 60_000;
/** How far back the club streak looks. Past this it reads "at least". */
const CLUB_STREAK_WINDOW_DAYS = 400;
/**
 * Candidates kept per record and award. More than one, so a viewer who has
 * blocked the winner (or is blocked by them) is shown the next person instead
 * of the cache having to be per viewer.
 */
const RANKED_KEPT = 5;
/** A workout that starts before this local hour counts for Early Bird. */
const EARLY_BIRD_HOUR = 7;
/** Early Bird needs this many early starts in the week. */
const EARLY_BIRD_MIN = 2;
/** Biggest Jump needs a real week before, or every newcomer would win it. */
const JUMP_MIN_PRIOR_MILES = 1;
const highlightsCache = new Map<string, { at: number; value: ClubHighlights }>();

const addDays = (isoDate: string, days: number) => {
  const d = new Date(`${isoDate}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
};

/**
 * Consecutive days on which at least one counted member got their mile, ending
 * today or yesterday. `days` is newest first, distinct. Members live in
 * different time zones, so "today" is allowed to be a day either side of UTC's.
 */
export function clubStreakFrom(days: string[], utcToday: string): number {
  if (!days.length || days[0] < addDays(utcToday, -1)) return 0;
  let streak = 1;
  for (let i = 1; i < days.length; i++) {
    if (days[i] !== addDays(days[i - 1], -1)) break;
    streak++;
  }
  return streak;
}

/**
 * The club's streak, records and last week's awards. The same for every
 * viewer and slow to change, so cached per club. Everything counts from the
 * day each member joined, like the mile totals, and leaves out members who
 * keep workouts private. Records and awards use device-measured workouts only:
 * a typed-in distance must not hold a club record.
 */
async function clubHighlights(clubId: string): Promise<ClubHighlights> {
  const hit = highlightsCache.get(clubId);
  if (hit && Date.now() - hit.at < HIGHLIGHTS_TTL_MS) return hit.value;

  const counted = `m.club_id = $1 AND m.status = 'active' AND ${OWNER_NOT_PRIVATE_SQL("m.user_id")}`;
  const sinceJoining = (dateCol: string) =>
    `${dateCol} >= (m.joined_at AT TIME ZONE 'UTC')::date`;
  const measured = `${countedWorkoutSql("w")} AND ${deviceMeasuredWorkoutSql("w")}`;
  // Last week: the Sunday-to-Saturday week before the current one.
  const thisWeek = periodStartDate("week")!;
  const week = { starts_on: addDays(thisWeek, -7), ends_on: addDays(thisWeek, -1) };
  const prior = { starts_on: addDays(thisWeek, -14), ends_on: addDays(thisWeek, -8) };
  const top = `LIMIT ${RANKED_KEPT}`;

  const [dayRows, longest, fastest, streaks, miles, early, hype] = await Promise.all([
    // A club day: any counted member done (the streak rule: miles or steps).
    db.query<{ d: string }>(
      `SELECT DISTINCT d::text AS d FROM (
				SELECT w.local_date AS d
				FROM club_members m JOIN workouts w ON w.user_id = m.user_id
				WHERE ${counted} AND ${sinceJoining("w.local_date")}
				  AND w.local_date > CURRENT_DATE - ${CLUB_STREAK_WINDOW_DAYS}
				  AND ${countedWorkoutSql("w")}
				GROUP BY m.user_id, w.local_date
				HAVING SUM(w.distance) >= ${STREAK_QUALIFYING_MILES}
				UNION
				SELECT ds.local_date
				FROM club_members m JOIN daily_steps ds ON ds.user_id = m.user_id
				WHERE ${counted} AND ${sinceJoining("ds.local_date")}
				  AND ds.local_date > CURRENT_DATE - ${CLUB_STREAK_WINDOW_DAYS}
				  AND ds.steps >= ${STREAK_QUALIFYING_STEPS}
			) x ORDER BY d DESC`,
      [clubId],
    ),
    db.query<Ranked>(
      `SELECT m.user_id, w.distance::float AS value, w.local_date::text AS on
			 FROM club_members m JOIN workouts w ON w.user_id = m.user_id
			 WHERE ${counted} AND ${sinceJoining("w.local_date")} AND ${measured}
			 ORDER BY w.distance DESC, w.local_date ASC ${top}`,
      [clubId],
    ),
    db.query<Ranked>(
      `SELECT m.user_id, ws.split_pace::float AS value, w.local_date::text AS on
			 FROM club_members m
			 JOIN workouts w ON w.user_id = m.user_id
			 JOIN workout_splits ws ON ws.workout_id = w.workout_id
			 WHERE ${counted} AND ${sinceJoining("w.local_date")} AND ${measured}
			   AND ws.split_distance >= 0.999
			   AND ws.split_pace >= ${MIN_PLAUSIBLE_MILE_SECONDS}
			 ORDER BY ws.split_pace ASC, w.local_date ASC ${top}`,
      [clubId],
    ),
    db.query<Ranked>(
      `SELECT m.user_id, (${effectiveStreakSql("u")})::int AS value
			 FROM club_members m JOIN users u ON u.user_id = m.user_id
			 WHERE ${counted} AND (${effectiveStreakSql("u")}) > 0
			 ORDER BY value DESC, m.joined_at ASC ${top}`,
      [clubId],
    ),
    // Each member's miles last week and the week before, in one pass.
    db.query<{ user_id: string; last: number; before: number }>(
      `SELECT m.user_id,
					COALESCE(SUM(w.distance) FILTER (WHERE w.local_date >= $2::date), 0)::float AS last,
					COALESCE(SUM(w.distance) FILTER (WHERE w.local_date < $2::date), 0)::float AS before
			 FROM club_members m JOIN workouts w ON w.user_id = m.user_id
			 WHERE ${counted} AND ${sinceJoining("w.local_date")} AND ${measured}
			   AND w.local_date BETWEEN $3::date AND $4::date
			 GROUP BY m.user_id`,
      [clubId, week.starts_on, prior.starts_on, week.ends_on],
    ),
    // Early starts, on the clock of wherever the workout was recorded.
    db.query<Ranked>(
      `SELECT m.user_id, COUNT(*)::int AS value
			 FROM club_members m JOIN workouts w ON w.user_id = m.user_id
			 WHERE ${counted} AND ${sinceJoining("w.local_date")} AND ${measured}
			   AND w.local_date BETWEEN $2::date AND $3::date
			   AND EXTRACT(HOUR FROM (
						(w.device_end_date - w.total_duration * interval '1 second')
						AT TIME ZONE 'UTC' + w.timezone_offset * interval '1 minute'
					)) < ${EARLY_BIRD_HOUR}
			 GROUP BY m.user_id
			 HAVING COUNT(*) >= ${EARLY_BIRD_MIN}
			 ORDER BY value DESC, m.user_id ASC ${top}`,
      [clubId, week.starts_on, week.ends_on],
    ),
    // Hypes given to fellow members during the week.
    db.query<Ranked>(
      `SELECT m.user_id, COUNT(*)::int AS value
			 FROM club_members m
			 JOIN hype_log h ON h.sender_id = m.user_id
			 JOIN club_members tm ON tm.club_id = m.club_id AND tm.user_id = h.target_id
				AND tm.status = 'active'
			 WHERE ${counted} AND h.target_id <> h.sender_id
			   AND h.created_at >= $2::date AND h.created_at < ($3::date + 1)
			 GROUP BY m.user_id
			 ORDER BY value DESC, m.user_id ASC ${top}`,
      [clubId, week.starts_on, week.ends_on],
    ),
  ]);

  const ranked = (rows: Ranked[]) => rows.slice(0, RANKED_KEPT);
  const days = dayRows.map((r) => r.d);
  const streak = clubStreakFrom(days, new Date().toISOString().slice(0, 10));
  const value: ClubHighlights = {
    streak_days: streak,
    streak_capped: streak >= CLUB_STREAK_WINDOW_DAYS - 2,
    records: {
      longest_workout: longest,
      fastest_mile: fastest,
      longest_streak: streaks,
    },
    week,
    awards: {
      most_miles: ranked(
        miles
          .filter((r) => r.last > 0)
          .sort((a, b) => b.last - a.last || a.user_id.localeCompare(b.user_id))
          .map((r) => ({ user_id: r.user_id, value: r.last })),
      ),
      biggest_jump: ranked(
        miles
          .filter((r) => r.before >= JUMP_MIN_PRIOR_MILES && r.last > r.before)
          .map((r) => ({ user_id: r.user_id, value: r.last - r.before }))
          .sort((a, b) => b.value - a.value || a.user_id.localeCompare(b.user_id)),
      ),
      early_bird: early,
      most_hype: hype,
    },
  };
  highlightsCache.set(clubId, { at: Date.now(), value });
  return value;
}

export async function getClubStats(viewerId: string, clubId: string) {
  const club = await clubForMember(viewerId, clubId);
  const [agg, high] = await Promise.all([clubAggregate(clubId), clubHighlights(clubId)]);
  const blocked = new Set(await getBlockedIds(viewerId));
  // The first candidate the viewer isn't blocked with, per record and award.
  const pick = (list: Ranked[]) => list.find((r) => !blocked.has(r.user_id)) ?? null;
  const picks = {
    ...Object.fromEntries(Object.entries(high.records).map(([k, v]) => [`r:${k}`, pick(v)])),
    ...Object.fromEntries(Object.entries(high.awards).map(([k, v]) => [`a:${k}`, pick(v)])),
  } as Record<string, Ranked | null>;
  const pickedIds = [...new Set(Object.values(picks).flatMap((r) => (r ? [r.user_id] : [])))];
  const faceIds = agg.done_user_ids
    .filter((id) => !blocked.has(id))
    .slice(0, ROLL_CALL_FACES);
  const peopleIds = [...new Set([...faceIds, ...pickedIds])];
  const people = peopleIds.length
    ? await db.query<{ user_id: string }>(
        `SELECT ${PERSON_COLUMNS} FROM users u WHERE u.user_id = ANY($1::text[])`,
        [peopleIds],
      )
    : [];
  const byId = new Map(people.map((f) => [f.user_id, f]));
  /** `{ user, value, on }` for one record or award, or null when nobody earned it. */
  const served = (key: string) => {
    const r = picks[key];
    const user = r ? byId.get(r.user_id) : null;
    return r && user ? { user, value: r.value, on: r.on ?? null } : null;
  };
  return {
    member_count: club.member_count ?? 0,
    roll_call: {
      // Members who keep workouts private aren't counted on either side.
      done: agg.done_today,
      of: agg.counted_members,
      faces: faceIds.map((id) => byId.get(id)).filter(Boolean),
      viewer_done: agg.done_user_ids.includes(viewerId),
    },
    miles: {
      week: agg.miles_week,
      month: agg.miles_month,
      since_joining: agg.miles_since_joining,
    },
    // Consecutive days at least one member got their mile.
    club_streak: { days: high.streak_days, at_least: high.streak_capped },
    // Since each member joined. Miles, seconds per mile, days.
    records: {
      longest_workout: served("r:longest_workout"),
      fastest_mile: served("r:fastest_mile"),
      longest_streak: served("r:longest_streak"),
    },
    // Last full Sunday-to-Saturday week. Null where nobody earned it.
    awards: {
      week_starts_on: high.week.starts_on,
      week_ends_on: high.week.ends_on,
      most_miles: served("a:most_miles"),
      biggest_jump: served("a:biggest_jump"),
      early_bird: served("a:early_bird"),
      most_hype: served("a:most_hype"),
    },
  };
}

// ─── Feed ──────────────────────────────────────────────────────────────

const POST_UUID_RE =
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const postNotFound = () => new ClubError("post_not_found", 404);

export async function getClubFeedPage(
  viewerId: string,
  clubId: string,
  limit: number,
  before: string | null,
): Promise<FeedEntryRow[]> {
  await clubForMember(viewerId, clubId);
  return getClubFeed(viewerId, clubId, limit, before);
}

/**
 * Share one of your own posts into a club you are in. The post stays yours and
 * stays on your own feed; this only adds the club's members to who can see it.
 * Whether a share is LIVE is always `clubPostLiveSql`, judged at read: this
 * only refuses up front what that rule would hide anyway, so nobody shares a
 * post into a club and then can't find it.
 */
export async function sharePostToClub(userId: string, clubId: string, postId: string) {
  if (typeof postId !== "string" || !POST_UUID_RE.test(postId)) throw postNotFound();
  const fresh = await tx(async (c) => {
    await lockClub(c, clubId);
    await assertRole(c, clubId, userId, ["owner", "admin", "member"]);
    const post = await c.query<{ share_to_feed: boolean; author_public: boolean }>(
      `SELECT p.share_to_feed, ${OWNER_NOT_PRIVATE_SQL("p.user_id")} AS author_public
			 FROM posts p
			 WHERE p.post_id = $1 AND p.user_id = $2 AND p.deleted_at IS NULL`,
      [postId, userId],
    );
    // Someone else's post reads the same as no post: only the author shares.
    if (!post.rows[0]) throw postNotFound();
    if (!post.rows[0].share_to_feed) throw new ClubError("post_not_on_feed", 409);
    // A 'private' account's posts are hidden from everyone but its author.
    if (!post.rows[0].author_public) throw new ClubError("author_private", 409);

    const existing = await c.query<{ removed_at: string | null }>(
      `SELECT removed_at FROM club_posts WHERE club_id = $1 AND post_id = $2`,
      [clubId, postId],
    );
    if (existing.rows[0]?.removed_at) throw new ClubError("removed_by_club", 403);
    if (existing.rows[0]) return false;
    await c.query(
      `INSERT INTO club_posts (club_id, post_id, shared_by) VALUES ($1, $2, $3)`,
      [clubId, postId, userId],
    );
    // The club is live and the author is in it, so the only thing left that
    // can make the share dead is someone on the post who isn't a member.
    const live = await c.query<{ live: boolean }>(
      `SELECT ${clubPostLiveSql("cp")} AS live
			 FROM club_posts cp JOIN posts p ON p.post_id = cp.post_id
			 WHERE cp.club_id = $1 AND cp.post_id = $2`,
      [clubId, postId],
    );
    if (!live.rows[0]?.live) throw new ClubError("crew_not_in_club", 409);
    return true;
  });
  if (fresh) await notifyClubPost(clubId, userId, postId);
}

/**
 * Take a post out of a club. The author simply un-shares it. An owner or admin
 * removing someone else's post leaves a tombstone, so it can't be shared back.
 * The post itself is never touched.
 */
export async function removePostFromClub(userId: string, clubId: string, postId: string) {
  if (typeof postId !== "string" || !POST_UUID_RE.test(postId)) throw postNotFound();
  await tx(async (c) => {
    await lockClub(c, clubId);
    const actor = await assertRole(c, clubId, userId, ["owner", "admin", "member"]);
    const row = await c.query<{ author_id: string; removed_at: string | null }>(
      `SELECT p.user_id AS author_id, cp.removed_at
			 FROM club_posts cp JOIN posts p ON p.post_id = cp.post_id
			 WHERE cp.club_id = $1 AND cp.post_id = $2`,
      [clubId, postId],
    );
    if (!row.rows[0]) throw postNotFound();
    const mine = row.rows[0].author_id === userId;
    if (!mine && actor.role === "member") throw new ClubError("not_allowed", 403);
    if (row.rows[0].removed_at) {
      // Already removed by staff: the author can't clear the tombstone.
      if (mine && actor.role === "member") throw new ClubError("removed_by_club", 403);
      return;
    }
    if (mine) {
      await c.query(`DELETE FROM club_posts WHERE club_id = $1 AND post_id = $2`, [
        clubId,
        postId,
      ]);
    } else {
      await c.query(
        `UPDATE club_posts SET removed_at = now(), removed_by = $3
				 WHERE club_id = $1 AND post_id = $2`,
        [clubId, postId, userId],
      );
    }
  });
}

/** Which of the viewer's clubs one of THEIR OWN posts is shared into. */
export async function listClubsForPost(userId: string, postId: string) {
  if (typeof postId !== "string" || !POST_UUID_RE.test(postId)) throw postNotFound();
  const rows = await db.query<{ club_id: string; removed: boolean }>(
    `SELECT cp.club_id, (cp.removed_at IS NOT NULL) AS removed
		 FROM club_posts cp
		 JOIN posts p ON p.post_id = cp.post_id
		 JOIN clubs cl ON cl.club_id = cp.club_id AND cl.archived_at IS NULL
		 WHERE cp.post_id = $1 AND p.user_id = $2 AND p.deleted_at IS NULL
		 ORDER BY cp.shared_at ASC`,
    [postId, userId],
  );
  return { clubs: rows };
}

// ─── Reports ───────────────────────────────────────────────────────────

export async function reportClub(
  reporterId: string,
  clubId: string,
  reason: unknown,
  details: unknown,
) {
  if (!REPORT_REASONS.includes(reason as ReportReason)) throw bad("reason_invalid");
  const text = typeof details === "string" ? details.trim().slice(0, 1000) : null;
  await clubFor(reporterId, "club_id", clubId);
  await db.query(
    `INSERT INTO club_reports (club_id, reporter_id, reason, details)
		 VALUES ($1, $2, $3, $4)
		 ON CONFLICT (club_id, reporter_id) DO NOTHING`,
    [clubId, reporterId, reason, text || null],
  );
}

// ─── Account deletion ──────────────────────────────────────────────────

/**
 * Before an account is deleted: any club it is the ONLY owner of gets a new
 * owner (the longest-standing admin, else the longest-standing member), or is
 * archived when nobody else is in it. The membership rows themselves go with
 * the user (FK cascade), so this only has to keep clubs from being orphaned.
 */
export async function releaseClubsOwnedBy(userId: string) {
  const sole = await db.query<{ club_id: string }>(
    `SELECT m.club_id FROM club_members m
		 JOIN clubs c ON c.club_id = m.club_id
		 WHERE m.user_id = $1 AND m.status = 'active' AND m.role = 'owner'
		   AND c.archived_at IS NULL
		   AND NOT EXISTS (SELECT 1 FROM club_members o
				WHERE o.club_id = m.club_id AND o.status = 'active'
				  AND o.role = 'owner' AND o.user_id <> $1)`,
    [userId],
  );
  for (const { club_id } of sole) {
    await tx(async (c) => {
      await lockClub(c, club_id);
      const next = await c.query<{ user_id: string }>(
        `SELECT user_id FROM club_members
				 WHERE club_id = $1 AND status = 'active' AND user_id <> $2
				 ORDER BY (role = 'admin') DESC, joined_at ASC, user_id ASC
				 LIMIT 1`,
        [club_id, userId],
      );
      if (next.rows[0]) {
        await setMember(c, club_id, next.rows[0].user_id, "active", "owner");
      } else {
        await c.query(
          `UPDATE clubs SET archived_at = now(), updated_at = now() WHERE club_id = $1`,
          [club_id],
        );
      }
    });
  }
}

// ─── The official club ─────────────────────────────────────────────────

export const OFFICIAL_CLUB = {
  slug: "mad-run-club",
  name: "MAD Run Club",
  description:
    "The home club for streakers. Run or walk your mile anywhere, any time, then check in with everyone else keeping their streak alive.",
  /** Usernames. The first one found is recorded as the creator. */
  owners: ["rob", "dave"],
};

/**
 * Create the official club if it doesn't exist. Insert-only: once it exists
 * its owners run it from the app, and a boot must never undo what they did.
 * Skipped (and logged) when none of the owner accounts exist, which is every
 * environment but production.
 */
export async function seedOfficialClub(config = OFFICIAL_CLUB): Promise<boolean> {
  try {
    const exists = await db.query(`SELECT 1 FROM clubs WHERE slug = $1`, [config.slug]);
    if (exists.length) return false;
    const owners = await db.query<{ user_id: string; username: string }>(
      `SELECT user_id, username FROM users WHERE lower(username) = ANY($1::text[])`,
      [config.owners.map((o) => o.toLowerCase())],
    );
    if (!owners.length) {
      console.log(`[clubs] official club not seeded: no owner account found`);
      return false;
    }
    owners.sort(
      (a, b) =>
        config.owners.indexOf(a.username.toLowerCase()) -
        config.owners.indexOf(b.username.toLowerCase()),
    );
    await tx(async (c) => {
      const r = await c.query<{ club_id: string }>(
        `INSERT INTO clubs (slug, name, description, style, activity, join_policy,
				   visibility, created_by, is_official, member_cap)
				 VALUES ($1, $2, $3, 'anytime', 'both', 'open', 'public', $4, true, NULL)
				 ON CONFLICT (slug) DO NOTHING
				 RETURNING club_id`,
        [config.slug, config.name, config.description, owners[0].user_id],
      );
      if (!r.rows[0]) return;
      for (const o of owners) await activate(c, r.rows[0].club_id, o.user_id, "owner");
    });
    console.log(`[clubs] seeded ${config.name} with ${owners.length} owner(s)`);
    return true;
  } catch (error) {
    console.error("[clubs] official club seed failed:", error);
    return false;
  }
}
