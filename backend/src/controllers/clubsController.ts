import { Response } from "express";
import fs from "fs";
import path from "path";
import sharp from "sharp";
import { AuthenticatedRequest } from "../middleware/auth.js";
import * as clubs from "../services/clubService.js";
import {
  clampLimit,
  clampOffset,
  type LeaderboardMetric,
  type LeaderboardPeriod,
} from "../services/leaderboardService.js";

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
export const mute = wrap(async (req) => {
  if (typeof req.body?.muted !== "boolean") {
    throw new clubs.ClubError("muted_invalid", 400);
  }
  await clubs.setClubMuted(req.userId!, req.params.clubId, req.body.muted);
});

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
