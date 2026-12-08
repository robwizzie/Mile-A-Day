import { Request, Response } from 'express';
import { PostgresService } from '../services/DbService.js';
import crypto from 'crypto';
import fs from 'fs';
import path from 'path';
import sharp from 'sharp';
import hasRequiredKeys from '../utils/hasRequiredKeys.js';
import {
	appleRevocationStatements,
	captureAppleRefreshToken,
	revokeQueuedToken
} from '../services/appleSignInTokenService.js';
import {
	updateUsername,
	checkUsernameAvailability,
	updateBio,
	updateProfileImage,
	updateProfileBanner,
	updateOnboardingInfo,
	getUserCount,
	getPublicStreak,
	getUserProfileRow,
	searchUsers as searchUsersByName
} from '../services/userService.js';
import {
	DASHBOARD_STYLES,
	flameyBlockFor,
	getFlameyCloset,
	ownedFlameyItems,
	parseFlameyLook,
	saveFlameyLook,
	parseFlameyName,
	saveFlameyName,
	parseFlameyOutfits,
	readFlameyOutfits,
	replaceFlameyOutfits,
	type FlameyBlock
} from '../services/flameyService.js';
import { FLAMEY_CATALOG_VERSION, clientOwnedItemIds } from '../services/flameyCatalog.js';
import type { AuthenticatedRequest } from '../middleware/auth.js';
import { releaseClubsOwnedBy } from '../services/clubService.js';

const db = PostgresService.getInstance();

export async function getUser(req: Request, res: Response) {
	if (!hasRequiredKeys(['userId'], req, res)) return;

	const viewerId = (req as AuthenticatedRequest).userId;
	const row = await getUserProfileRow(req.params.userId, viewerId);

	if (!row) {
		return res.status(404).json({
			error: 'User not found'
		});
	}

	// Additive: a friend's Flamey (Fun dashboard only). `{enabled:false}` for
	// everyone else, including strangers — see flameyBlockFor. Never fails the
	// profile read: a broken block degrades to "no Flamey".
	const flamey = await flameyBlockFor(viewerId, req.params.userId).catch(
		(err: any): FlameyBlock => {
			console.error('[flamey] block failed:', err?.message ?? err);
			return { enabled: false };
		}
	);

	// The raw closet column never rides the row: it is served only inside the
	// friends-only `flamey` block, re-validated for ownership.
	// Same for Flamey's name: friends-only, inside the block.
	const { flamey_look: _rawLook, flamey_name: _rawName, ...user } = row;
	res.json({ ...user, flamey });
}

// Flamey's Closet — `GET /users/:id/flamey-closet` (self). The look as served
// plus what the server says this user owns, so the app can confirm its own
// badge-derived ownership.
export async function getFlameyClosetController(req: Request, res: Response) {
	const closet = await getFlameyCloset(req.params.userId);
	if (!closet) return res.status(404).json({ error: 'User not found' });
	res.json(closet);
}

// `PUT /users/:id/flamey-look` (self). Body `{ look: {slot: item|null} | null }`.
// Saved regardless of dashboard style — switching styles must never lose a
// look; display gating is the client's.
export async function putFlameyLook(req: Request, res: Response) {
	const userId = req.params.userId;
	if (!req.body || typeof req.body !== 'object' || !('look' in req.body)) {
		return res.status(400).json({ error: 'invalid_flamey_look', detail: 'look:missing' });
	}
	const owned = await ownedFlameyItems(userId);
	const parsed = parseFlameyLook(req.body.look, owned);
	if (!parsed.ok) {
		return res.status(400).json({ error: 'invalid_flamey_look', detail: parsed.detail });
	}
	if (!(await saveFlameyLook(userId, parsed.look))) {
		return res.status(404).json({ error: 'User not found' });
	}
	res.json({
		look: parsed.look,
		owned_item_ids: clientOwnedItemIds(owned),
		catalog_version: FLAMEY_CATALOG_VERSION
	});
}

// `PUT /users/:id/flamey-name` (self). Body `{ name: "Sparky" | null }` — null
// resets to the default. Friends read it (App Review 1.2), so it is validated
// and moderated: 400 `invalid_flamey_name` + `reason`
// (too_long | empty | characters | not_allowed).
export async function putFlameyName(req: Request, res: Response) {
	const userId = req.params.userId;
	if (!req.body || typeof req.body !== 'object' || !('name' in req.body)) {
		return res.status(400).json({ error: 'invalid_flamey_name', reason: 'empty' });
	}
	const parsed = parseFlameyName(req.body.name);
	if (!parsed.ok) {
		return res.status(400).json({ error: 'invalid_flamey_name', reason: parsed.reason });
	}
	if (!(await saveFlameyName(userId, parsed.name))) {
		return res.status(404).json({ error: 'User not found' });
	}
	res.json({ name: parsed.name });
}

// `GET /users/:id/flamey-outfits` (self): saved outfits in order, each look
// re-validated for ownership (a revoked medal drops its item, row untouched).
export async function getFlameyOutfits(req: Request, res: Response) {
	res.json({ outfits: await readFlameyOutfits(req.params.userId) });
}

// `PUT /users/:id/flamey-outfits` (self). Body `{ outfits: [{ id?, name, look }] }`
// REPLACES the list (max 5). Names are moderated like Flamey's name; looks are
// validated exactly like PUT …/flamey-look. Answers the stored list.
export async function putFlameyOutfits(req: Request, res: Response) {
	const userId = req.params.userId;
	if (!req.body || typeof req.body !== 'object' || !('outfits' in req.body)) {
		return res.status(400).json({ error: 'invalid_outfits', detail: 'outfits:missing' });
	}
	const exists = await db.query('SELECT 1 FROM users WHERE user_id = $1', [userId]);
	if (!exists.length) return res.status(404).json({ error: 'User not found' });
	const owned = await ownedFlameyItems(userId);
	const parsed = parseFlameyOutfits(req.body.outfits, owned);
	if (!parsed.ok) return res.status(400).json(parsed.body);
	await replaceFlameyOutfits(userId, parsed.outfits);
	res.json({ outfits: await readFlameyOutfits(userId, owned) });
}

export async function searchUsers(req: Request, res: Response) {
	if (!hasRequiredKeys(['query'], req, res)) return;

	const { query } = req.query;
	// The caller never appears in their own results — see userService.searchUsers.
	const results = await searchUsersByName(String(query), (req as any).userId ?? null);

	if (!results.length) {
		return res.status(404).json({
			error: 'User not found'
		});
	}

	res.json(results);
}

const MUTABLE_FIELDS = ['username', 'first_name', 'last_name', 'bio'];

// Gradient presets the client draws behind the avatar when there is no banner
// image. Validated here so a build that ships a new preset name can't write a
// value older builds can't draw — an unknown style decodes client-side as the
// default look, so the worst case is still a correct profile.
const BANNER_STYLES = new Set(['ember', 'sunrise', 'sky', 'trail', 'ghost', 'night']);

/** Best-effort removal of an uploaded file we own; never throws. */
function unlinkUploadQuietly(relativePath: unknown) {
	if (typeof relativePath !== 'string' || !relativePath.startsWith('/uploads/')) return;
	try {
		const full = path.join(process.cwd(), relativePath);
		if (fs.existsSync(full)) fs.unlinkSync(full);
	} catch (error) {
		console.warn('[users] could not remove upload', relativePath, error);
	}
}

export async function updateUser(req: Request, res: Response) {
	if (!hasRequiredKeys(['userId'], req, res)) return;

	const userId = req.params.userId;
	const existingUserResults = await db.query('SELECT * FROM users WHERE user_id = $1', [userId]);

	if (!existingUserResults.length) {
		return res.status(404).json({
			error: 'User not found'
		});
	}

	// Check username uniqueness if being updated
	if (req.body.username !== undefined) {
		const existingUser = await db.query('SELECT user_id FROM users WHERE username = $1 AND user_id != $2', [
			req.body.username,
			userId
		]);
		if (existingUser.length > 0) {
			return res.status(400).json({ error: 'Username already taken' });
		}
	}

	const updates: string[] = [];
	const values: any[] = [];

	MUTABLE_FIELDS.forEach(key => {
		const value = req.body[key];
		if (value === undefined) return;
		values.push(value);
		updates.push(`${key} = $${values.length}`);
	});

	// Banner preset: one of BANNER_STYLES, or null to go back to the default.
	if (req.body.profile_banner_style !== undefined) {
		const style = req.body.profile_banner_style;
		if (style !== null && (typeof style !== 'string' || !BANNER_STYLES.has(style))) {
			return res.status(400).json({ error: 'Unknown profile_banner_style' });
		}
		values.push(style);
		updates.push(`profile_banner_style = $${values.length}`);
	}

	// Which dashboard the app draws — 'fun' (Flamey) or 'modern'. Gates the
	// friend's-Flamey block and the Flamey poke. Absent = untouched.
	if (req.body.dashboard_style !== undefined) {
		const style = req.body.dashboard_style;
		if (typeof style !== 'string' || !DASHBOARD_STYLES.has(style)) {
			return res.status(400).json({ error: 'invalid_dashboard_style' });
		}
		values.push(style);
		updates.push(`dashboard_style = $${values.length}`);
	}

	// Banner image: this PATCH can only CLEAR it. The path is written solely by
	// the upload endpoint, which is what ties the file to this user — accepting
	// an arbitrary path here would let a profile point at someone else's photo.
	if (req.body.profile_banner_url !== undefined) {
		const url = req.body.profile_banner_url;
		if (url !== null && url !== '') {
			return res.status(400).json({ error: 'profile_banner_url can only be cleared here; upload via /banner/upload' });
		}
		unlinkUploadQuietly(existingUserResults[0].profile_banner_url);
		values.push(null);
		updates.push(`profile_banner_url = $${values.length}`);
	}

	if (!updates.length) {
		return res.status(400).json({ error: 'No valid update fields present in request.' });
	}

	values.push(userId);

	const query = `
        UPDATE users
        SET ${updates.join(', ')}
        WHERE user_id = $${values.length}
        RETURNING *
    `;

	const results = await db.query(query, values);

	res.json(results[0]);
}

export async function deleteUser(req: Request, res: Response) {
	if (!hasRequiredKeys(['userId'], req, res)) return;

	const userId = req.params.userId;

	const results = await db.query('SELECT * FROM users WHERE user_id = $1', [userId]);

	if (!results.length) {
		return res.status(404).json({
			error: 'User not found'
		});
	}

	// Permanently remove the account and every user-scoped row, in one transaction
	// (App Store Guideline 5.1.1(v) — account deletion must remove the user's data).
	//
	// Some child tables ON DELETE CASCADE from users (competition_users, daily_steps,
	// device_tokens, friendships, pending_notifications, refresh_tokens, user_badges,
	// user_challenge_completions) and would be cleaned up automatically — but we delete
	// them explicitly so this stays correct if constraints change. The tables below have
	// NO foreign key (the *_log + notification tables) or a NO ACTION FK
	// (in_app_notifications), so they MUST be deleted here or the final DELETE FROM users
	// either leaves orphaned rows or fails outright. competitions.owner/winner are
	// ON DELETE SET NULL, so the user's competitions survive with a null owner.
	//
	// Deliberately kept: plus_purchases and plus_gifts (the purchase ledger) and
	// mcp_audit_log (the admin connector's audit trail outlives the account).

	// A client that just re-authenticated can send a fresh code, which is the only
	// way to reach an account that has no stored Apple token. Optional: shipped
	// clients send no body. Apple failing here doesn't stop the deletion.
	const authorizationCode = req.body?.authorization_code;
	if (typeof authorizationCode === 'string' && authorizationCode) {
		await captureAppleRefreshToken(userId, authorizationCode, results[0].apple_sub);
	}
	const appleRevocationId = crypto.randomUUID();

	// Clubs this account is the only owner of get a new owner (or are archived
	// when empty) BEFORE its membership rows cascade away with the user.
	await releaseClubsOwnedBy(userId);

	const p = [userId];
	const shoeImages = await db.query<{ image_url: string }>(
		'SELECT image_url FROM shoes WHERE user_id = $1 AND image_url IS NOT NULL',
		p
	);
	await db.transaction([
		{
			query: 'DELETE FROM workout_splits WHERE workout_id IN (SELECT workout_id FROM workouts WHERE user_id = $1)',
			params: p
		},
		{ query: 'DELETE FROM workouts WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM competition_users WHERE user_id = $1', params: p },
		{
			query: 'DELETE FROM friendships WHERE user_id = $1 OR friend_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM friend_notification_settings WHERE user_id = $1 OR friend_id = $1',
			params: p
		},
		{ query: 'DELETE FROM refresh_tokens WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM device_tokens WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM daily_steps WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM user_badges WHERE user_id = $1', params: p },
		{
			query: 'DELETE FROM user_challenge_completions WHERE user_id = $1',
			params: p
		},
		{ query: 'DELETE FROM pending_notifications WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM in_app_notifications WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM notification_log WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM notification_settings WHERE user_id = $1', params: p },
		{
			query: 'DELETE FROM workout_completion_notifications WHERE user_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM milestone_notifications WHERE user_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM hype_log WHERE sender_id = $1 OR target_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM nudge_log WHERE sender_id = $1 OR target_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM friend_nudge_log WHERE sender_id = $1 OR target_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM flex_log WHERE sender_id = $1 OR target_id = $1',
			params: p
		},
		{ query: 'DELETE FROM workout_shoes WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM shoes WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM client_diagnostics WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM feature_events WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM weekly_recap_log WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM pending_friend_notifications WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM notification_audience_settings WHERE user_id = $1', params: p },
		{ query: 'DELETE FROM mcp_oauth_codes WHERE user_id = $1', params: p },
		{
			query: 'DELETE FROM close_friends WHERE user_id = $1 OR close_friend_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM friend_request_log WHERE sender_id = $1 OR target_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM photo_ask_log WHERE sender_id = $1 OR target_id = $1',
			params: p
		},
		{
			query: 'DELETE FROM hype_notify_log WHERE sender_id = $1 OR recipient_id = $1',
			params: p
		},
		{
			// A failed sign-in has no account to log against: it recorded the client's
			// Apple user id, and older rows the raw email in context.
			query: `DELETE FROM error_log
			        WHERE user_id = ANY($1::text[])
			           OR (category = 'auth' AND context->>'email' = NULLIF($2, ''))`,
			params: [[userId, results[0].apple_sub], results[0].email ?? '']
		},
		...appleRevocationStatements(userId, appleRevocationId),
		{ query: 'DELETE FROM users WHERE user_id = $1', params: p }
	]);

	// The row is gone; drop the files it pointed at (avatar + banner). Best
	// effort — a leftover file is not a reason to fail an account deletion.
	unlinkUploadQuietly(results[0].profile_image_url);
	unlinkUploadQuietly(results[0].profile_banner_url);
	for (const shoe of shoeImages) unlinkUploadQuietly(shoe.image_url);

	// Strings only: shipped clients decode this response as [String: String].
	res.json({
		message: `Successfully deleted user ${userId}`,
		apple_revocation: await revokeQueuedToken(appleRevocationId)
	});
}

export async function updateUserUsername(req: Request, res: Response) {
	if (!hasRequiredKeys(['username'], req, res)) return;

	const userId = req.params.userId;
	const { username } = req.body;

	try {
		await updateUsername({ userId, username });
		res.json({ success: true, message: 'Username updated successfully' });
	} catch (error) {
		res.status(400).json({
			error: 'Username update failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

export async function checkUsername(req: Request, res: Response) {
	if (!hasRequiredKeys(['username'], req, res)) return;

	const { username } = req.query;

	try {
		const isAvailable = await checkUsernameAvailability(username as string);
		res.json({ available: isAvailable });
	} catch (error: any) {
		console.error('Error: username check failed:', error.message);
		res.status(500).json({
			error: 'Username check failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

export async function updateUserBio(req: Request, res: Response) {
	if (!hasRequiredKeys(['bio'], req, res)) return;

	const userId = req.params.userId;
	const { bio } = req.body;

	try {
		await updateBio({ userId, bio });
		res.json({ success: true, message: 'Bio updated successfully' });
	} catch (error) {
		res.status(400).json({
			error: 'Bio update failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

export async function updateUserProfileImage(req: Request, res: Response) {
	if (!hasRequiredKeys(['profileImageUrl'], req, res)) return;

	const userId = req.params.userId;
	const { profileImageUrl } = req.body;

	try {
		await updateProfileImage({ userId, profileImageUrl });
		res.json({ success: true, message: 'Profile image updated successfully' });
	} catch (error) {
		res.status(400).json({
			error: 'Profile image update failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

// Fixed catalog of "how did you hear about us" answers. Anything the client
// sends outside this set is normalized to 'other' so referral analytics stay
// clean even if a future client adds a chip the server doesn't know yet.
const REFERRAL_SOURCES = new Set([
	'app_store',
	'friend',
	'developer',
	'instagram',
	'tiktok',
	'reddit',
	'google',
	'youtube',
	'ai_chat',
	'social_ad',
	'flyer',
	'other'
]);


/**
 * Trim a string body field and cap it to the column's varchar length so an
 * over-long value can never overflow the column (Postgres errors, not
 * truncates). Returns undefined for missing/blank values so the service skips
 * the column instead of nulling it out.
 */
function normalizeOnboardingField(value: unknown, maxLength: number): string | undefined {
	if (typeof value !== 'string') return undefined;
	const trimmed = value.trim();
	if (!trimmed) return undefined;
	return trimmed.slice(0, maxLength);
}

export async function updateUserOnboarding(req: Request, res: Response) {
	const userId = req.params.userId;

	const existing = await db.query('SELECT user_id FROM users WHERE user_id = $1', [userId]);
	if (!existing.length) {
		return res.status(404).json({ error: 'User not found' });
	}

	let referralSource = normalizeOnboardingField(req.body.referral_source, 40);
	if (referralSource) {
		referralSource = referralSource.toLowerCase();
		if (!REFERRAL_SOURCES.has(referralSource)) referralSource = 'other';
	}

	const referralDetail = normalizeOnboardingField(req.body.referral_detail, 120);
	const signupGoal = normalizeOnboardingField(req.body.signup_goal, 40);
	const experienceLevel = normalizeOnboardingField(req.body.experience_level, 40);

	try {
		await updateOnboardingInfo({
			userId,
			referralSource,
			referralDetail,
			signupGoal,
			experienceLevel
		});
		res.json({ success: true });
	} catch (error) {
		res.status(400).json({
			error: 'Onboarding update failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

export async function uploadProfileImage(req: Request, res: Response) {
	const userId = req.params.userId;

	if (!req.file) {
		return res.status(400).json({ error: 'No image file provided' });
	}

	try {
		// Look up existing profile image to delete old file
		const existingUser = await db.query('SELECT profile_image_url FROM users WHERE user_id = $1', [userId]);
		if (existingUser.length && existingUser[0].profile_image_url) {
			const oldPath = path.join(process.cwd(), existingUser[0].profile_image_url);
			if (fs.existsSync(oldPath)) {
				fs.unlinkSync(oldPath);
			}
		}

		// Process image with sharp: resize and compress
		const filename = `${userId}-${Date.now()}.jpg`;
		const outputPath = path.join(process.cwd(), 'uploads', 'profile-images', filename);

		await sharp(req.file.buffer).resize(512, 512, { fit: 'cover' }).jpeg({ quality: 80 }).toFile(outputPath);

		const profileImageUrl = `/uploads/profile-images/${filename}`;
		await updateProfileImage({ userId, profileImageUrl });

		res.json({ success: true, profileImageUrl });
	} catch (error) {
		res.status(500).json({
			error: 'Profile image upload failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

/**
 * Upload a profile banner. Landscape 3:1 (1500×500, the Twitter header size),
 * center-cropped by sharp so the client needs no cropper. Replaces any
 * previous banner file. The client draws its gradient preset whenever this is
 * null, so clearing is `PATCH /users/:id { profile_banner_url: null }`.
 */
export async function uploadProfileBanner(req: Request, res: Response) {
	const userId = req.params.userId;

	if (!req.file) {
		return res.status(400).json({ error: 'No image file provided' });
	}

	try {
		const existingUser = await db.query('SELECT profile_banner_url FROM users WHERE user_id = $1', [userId]);
		if (!existingUser.length) {
			return res.status(404).json({ error: 'User not found' });
		}
		unlinkUploadQuietly(existingUser[0].profile_banner_url);

		const filename = `${userId}-${Date.now()}.jpg`;
		const outputPath = path.join(process.cwd(), 'uploads', 'profile-banners', filename);

		await sharp(req.file.buffer)
			.rotate()
			.resize(1500, 500, { fit: 'cover' })
			.jpeg({ quality: 82 })
			.toFile(outputPath);

		const profileBannerUrl = `/uploads/profile-banners/${filename}`;
		await updateProfileBanner({ userId, profileBannerUrl });

		res.json({ success: true, profileBannerUrl });
	} catch (error) {
		res.status(500).json({
			error: 'Profile banner upload failed',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

export async function getPublicUserCount(_req: Request, res: Response) {
	try {
		const count = await getUserCount();
		res.json({ count });
	} catch (error) {
		res.status(500).json({
			error: 'Failed to fetch user count',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}

export async function getPublicUserStreak(req: Request, res: Response) {
	try {
		const result = await getPublicStreak(req.params.username);
		if (!result) {
			return res.status(404).json({ error: 'Not found' });
		}
		res.json(result);
	} catch (error) {
		res.status(500).json({
			error: 'Failed to fetch streak',
			message: error instanceof Error ? error.message : 'Unknown error'
		});
	}
}
