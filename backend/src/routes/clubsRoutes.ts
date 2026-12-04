import { Router } from "express";
import multer from "multer";
import * as c from "../controllers/clubsController.js";
import { postCreateLimiter, reportLimiter, uploadLimiter } from "../middleware/rateLimit.js";

// Run Clubs (docs/specs/run-clubs.md). Mounted at /clubs, after authenticateToken.
const router = Router();

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 5 * 1024 * 1024 }, // 5MB, as for profile images
  fileFilter: (_req, file, cb) =>
    cb(null, ["image/jpeg", "image/png", "image/webp"].includes(file.mimetype)),
});

// Fixed paths first, so they are never read as a club id.
router.get("/mine", c.mine);
router.get("/browse", c.browse);
router.get("/by-slug/:slug", c.bySlug);
// Which clubs one of your own posts is shared into.
router.get("/post/:postId", c.postClubs);
router.post("/", c.create);

router.get("/:clubId", c.get);
router.patch("/:clubId", c.update);
router.post("/:clubId/archive", c.archive);
router.post("/:clubId/avatar", uploadLimiter, upload.single("image"), c.uploadAvatar);
router.delete("/:clubId/avatar", c.deleteAvatar);

router.post("/:clubId/join", c.join);
router.post("/:clubId/leave", c.leave);
router.post("/:clubId/invite", c.invite);
router.put("/:clubId/notifications", c.notifications);

router.get("/:clubId/members", c.members);
router.get("/:clubId/requests", c.requests);
router.patch("/:clubId/members/:userId", c.updateMember);

router.get("/:clubId/feed", c.feed);
router.post("/:clubId/posts", postCreateLimiter, c.sharePost);
router.delete("/:clubId/posts/:postId", c.removePost);

router.get("/:clubId/leaderboard", c.leaderboard);
router.get("/:clubId/stats", c.stats);
router.post("/:clubId/report", reportLimiter, c.report);

export default router;
