import { Response } from "express";
import fs from "fs";
import path from "path";
import sharp from "sharp";
import { AuthenticatedRequest } from "../middleware/auth.js";
import * as clubs from "../services/clubService.js";
import * as updates from "../services/clubUpdatesService.js";
import crypto from "crypto";
import {
  clampLimit,
  clampOffset,
  type LeaderboardMetric,
  type LeaderboardPeriod,
} from "../services/leaderboardService.js";
import { lockUnearnedPhotos } from "../services/postService.js";
import { signMediaUrlsDeep } from "../services/mediaSigningService.js";
import { getDailyGoalStatus } from "../services/workoutService.js";

type Handler = (req: AuthenticatedRequest, res: Response) => Promise<unknown>;

/** Runs a handler; a `ClubError` becomes `{ error: code, ...extra }`. */
const wrap = (fn: Handler, status = 200) =>
  async (req: AuthenticatedRequest, res: Response) => {
    try {
      const out = await fn(req, res);
      if (!res.headersSent) res.status(status).json(out ?? { success: true });
    } catch (e) {
      if (e instanceof clubs.ClubError) {
        return res.status(e.status).json({ error: e.code, ...e.extra });
      }
      console.error("[clubs] request failed:", e);
      res.status(500).json({ error: "clubs_error" });
    }
  };

const METRICS = new Set(["miles_ran", "miles_total", "pace", "streak"]);
const PERIODS = new Set(["today", "week", "month", "year", "all"]);
const str = (v: unknown) => (typeof v === "string" && v ? v : undefined);

export const mine = wrap((req) => clubs.listMyClubs(req.userId!));

export const browse = wrap((req) =>
  clubs.browseClubs(req.userId!, {
    q: str(req.query.q),
    style: str(req.query.style),
    activity: str(req.query.activity),
    tag: str(req.query.tag),
    limit: clampLimit(Number(req.query.limit)),
    offset: clampOffset(Number(req.query.offset)),
  }),
);

export const bySlug = wrap((req) =>
  clubs.getClub(req.userId!, { slug: req.params.slug }),
);
export const get = wrap((req) =>
  clubs.getClub(req.userId!, { clubId: req.params.clubId }),
);
export const create = wrap((req) => clubs.createClub(req.userId!, req.body), 201);
export const update = wrap((req) =>
  clubs.updateClub(req.userId!, req.params.clubId, req.body),
);
export const archive = wrap((req) =>
  clubs.archiveClub(req.userId!, req.params.clubId),
);

export const join = wrap((req) => clubs.joinClub(req.userId!, req.params.clubId));
export const leave = wrap((req) => clubs.leaveClub(req.userId!, req.params.clubId));
export const invite = wrap((req) =>
  clubs.inviteToClub(req.userId!, req.params.clubId, req.body?.user_id),
);
/** `{ muted?, post_alerts? }`: the member's own switches for this club. */
export const notifications = wrap((req) =>
  clubs.setClubNotifications(req.userId!, req.params.clubId, {
    muted: req.body?.muted,
    post_alerts: req.body?.post_alerts,
  }),
);

export const members = wrap((req) =>
  clubs.listClubMembers(
    req.userId!,
    req.params.clubId,
    clampLimit(Number(req.query.limit)),
    clampOffset(Number(req.query.offset)),
  ),
);
export const requests = wrap((req) =>
  clubs.listClubRequests(req.userId!, req.params.clubId),
);
export const updateMember = wrap((req) =>
  clubs.updateClubMember(
    req.userId!,
    req.params.clubId,
    req.params.userId,
    req.body?.action,
  ),
);

export const leaderboard = wrap((req) => {
  const metricRaw = String(req.query.metric ?? "miles_ran");
  const periodRaw = String(req.query.period ?? "week");
  if (!METRICS.has(metricRaw)) throw new clubs.ClubError("metric_invalid", 400);
  if (!PERIODS.has(periodRaw)) throw new clubs.ClubError("period_invalid", 400);
  const metric = metricRaw as LeaderboardMetric;
  // Streak is all-time by nature, as on the friends leaderboard.
  const period = (metric === "streak" ? "all" : periodRaw) as LeaderboardPeriod;
  return clubs.getClubLeaderboard(
    req.userId!,
    req.params.clubId,
    metric,
    period,
    clampLimit(Number(req.query.limit)),
    clampOffset(Number(req.query.offset)),
  );
});

export const stats = wrap((req) =>
  clubs.getClubStats(req.userId!, req.params.clubId),
);

export const report = wrap((req) =>
  clubs.reportClub(
    req.userId!,
    req.params.clubId,
    req.body?.reason,
    req.body?.details,
  ),
);

const DEFAULT_FEED_LIMIT = 20;
const MAX_FEED_LIMIT = 50;

/**
 * The club feed, in the unified feed's response shape. Today's photos stay
 * behind the viewer's own mile, exactly as on the main feed; a stats hiccup
 * fails open so it can never blank the whole feed.
 */
export const feed = wrap(async (req) => {
  const userId = req.userId!;
  const rawLimit = parseInt(String(req.query.limit ?? ""), 10);
  const limit = Number.isFinite(rawLimit)
    ? Math.min(Math.max(rawLimit, 1), MAX_FEED_LIMIT)
    : DEFAULT_FEED_LIMIT;
  const before = typeof req.query.before === "string" && req.query.before ? req.query.before : null;
  if (before && Number.isNaN(Date.parse(before))) {
    throw new clubs.ClubError("before_invalid", 400);
  }
  const items = await clubs.getClubFeedPage(userId, req.params.clubId, limit, before);
  let gate = { completed: true, localDate: "" };
  try {
    const goal = await getDailyGoalStatus(userId);
    gate = { completed: goal.completed, localDate: goal.localDate };
  } catch (e: any) {
    console.error("[clubs] goal status failed:", e?.message ?? e);
  }
  lockUnearnedPhotos(items, userId, gate);
  const last = items[items.length - 1];
  return {
    items: signMediaUrlsDeep(items),
    next_before: items.length === limit ? (last.cursor ?? last.sort_ts) : null,
  };
});

export const sharePost = wrap((req) =>
  clubs.sharePostToClub(req.userId!, req.params.clubId, req.body?.post_id),
);
export const removePost = wrap((req) =>
  clubs.removePostFromClub(req.userId!, req.params.clubId, req.params.postId),
);
export const postClubs = wrap((req) =>
  clubs.listClubsForPost(req.userId!, req.params.postId),
);

const CLUB_IMAGE_DIR = "club-images";

function removeClubImage(url: string | null) {
  if (!url || !url.startsWith(`/uploads/${CLUB_IMAGE_DIR}/`)) return;
  const file = path.join(process.cwd(), url);
  if (fs.existsSync(file)) fs.unlinkSync(file);
}

/** The club photo. Square, like a profile image. Owners only. */
export const uploadAvatar = wrap(async (req) => {
  if (!req.file) throw new clubs.ClubError("image_required", 400);
  const clubId = req.params.clubId;
  // Check before writing a file, so a refused upload leaves nothing on disk.
  await clubs.assertClubOwner(req.userId!, clubId);
  const filename = `${clubId}-${Date.now()}.jpg`;
  await sharp(req.file.buffer)
    .rotate()
    .resize(512, 512, { fit: "cover" })
    .jpeg({ quality: 80 })
    .toFile(path.join(process.cwd(), "uploads", CLUB_IMAGE_DIR, filename));
  const avatarUrl = `/uploads/${CLUB_IMAGE_DIR}/${filename}`;
  removeClubImage(await clubs.setClubAvatar(req.userId!, clubId, avatarUrl));
  return { success: true, avatar_url: avatarUrl };
});

export const deleteAvatar = wrap(async (req) => {
  removeClubImage(await clubs.setClubAvatar(req.userId!, req.params.clubId, null));
});

// ─── Updates: messages, announcements, polls, replies ──────────────────

const POSTS_DIR = "posts";
/** Longest side of a message picture. A flyer has small print, so not tiny. */
const MESSAGE_IMAGE_MAX = 1600;

export const messages = wrap(async (req) =>
  signMediaUrlsDeep(
    await updates.listClubMessages(
      req.userId!,
      req.params.clubId,
      clampLimit(Number(req.query.limit)),
      str(req.query.before) ?? null,
    ),
  ),
);

export const message = wrap(async (req) =>
  signMediaUrlsDeep(
    await updates.getClubMessage(req.userId!, req.params.clubId, req.params.messageId),
  ),
);

/** JSON, or multipart with an `image` (a flyer, with or without words). */
export const createMessage = wrap(async (req) => {
  const clubId = req.params.clubId;
  const parsed = updates.parseMessage(req.body, Boolean(req.file));
  // Refuse before writing a file, so a refused post leaves nothing on disk.
  await updates.assertCanPostMessage(req.userId!, clubId, parsed.kind);
  let image: updates.MessageImage | null = null;
  let file: string | null = null;
  if (req.file) {
    const filename = `club-${clubId}-${crypto.randomUUID()}.jpg`;
    file = path.join(process.cwd(), "uploads", POSTS_DIR, filename);
    const info = await sharp(req.file.buffer)
      .rotate()
      .resize(MESSAGE_IMAGE_MAX, MESSAGE_IMAGE_MAX, { fit: "inside", withoutEnlargement: true })
      .jpeg({ quality: 82 })
      .toFile(file);
    image = {
      url: `/uploads/${POSTS_DIR}/${filename}`,
      aspect: info.height > 0 ? info.width / info.height : 1,
    };
  }
  try {
    return signMediaUrlsDeep(
      await updates.createClubMessage(req.userId!, clubId, parsed, image),
    );
  } catch (e) {
    if (file && fs.existsSync(file)) fs.unlinkSync(file);
    throw e;
  }
}, 201);

export const deleteMessage = wrap((req) =>
  updates.deleteClubMessage(req.userId!, req.params.clubId, req.params.messageId),
);

export const pinMessage = wrap(async (req) =>
  signMediaUrlsDeep(
    await updates.pinClubMessage(
      req.userId!,
      req.params.clubId,
      req.params.messageId,
      req.body?.pinned,
    ),
  ),
);

export const voteMessage = wrap(async (req) =>
  signMediaUrlsDeep(
    await updates.voteOnClubPoll(
      req.userId!,
      req.params.clubId,
      req.params.messageId,
      req.body?.option_ids,
    ),
  ),
);

export const replies = wrap(async (req) =>
  signMediaUrlsDeep(
    await updates.listClubReplies(
      req.userId!,
      req.params.clubId,
      req.params.messageId,
      clampLimit(Number(req.query.limit)),
      clampOffset(Number(req.query.offset)),
    ),
  ),
);

export const addReply = wrap(
  (req) =>
    updates.addClubReply(
      req.userId!,
      req.params.clubId,
      req.params.messageId,
      req.body?.content,
    ),
  201,
);

export const deleteReply = wrap((req) =>
  updates.deleteClubReply(
    req.userId!,
    req.params.clubId,
    req.params.messageId,
    req.params.replyId,
  ),
);

export const reportMessage = wrap((req) =>
  updates.reportClubMessage(
    req.userId!,
    req.params.clubId,
    req.params.messageId,
    req.params.replyId ?? null,
    req.body?.reason,
    req.body?.details,
  ),
);
