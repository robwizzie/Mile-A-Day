# Run Clubs

Status: phase 1 backend is partly built on `claude/run-clubs-backend` (see Build status). Phase 1 iOS is on `claude/run-clubs-ios` (see Build status). The remaining open questions affect phases 2 and 4.

## Why

Everything social in Mile A Day is built on friends: the feed, leaderboards, competitions and buddy walks all need people you already know. A new user with no friends in the app gets none of it, and there is no way for a real-world group (a shoe shop's Thursday run, a neighborhood walking group, an online community) to exist in the app as a group.

Run Clubs give people a shared space that does not depend on the friend graph. A club has members, a feed, leaderboards, stats and scheduled runs or walks. It can meet in person, run together at the same time from anywhere, or have no schedule at all.

The thing only Mile A Day can do is tie a club to the daily mile: "14 of 20 got their mile today" is a stat no other club app has. The design leans on that instead of copying a general-purpose club feature.

**Success measures**

- Share of weekly active users who belong to a club
- Day 7 and day 30 retention of club members against similar non-members
- Share of club runs with at least 3 attached workouts
- Share of attach suggestions accepted
- Plus conversions that start from "Create a club" or "Join another club"

## Concepts

| Thing | What it is |
|---|---|
| Club | Name, photo, description, style, activity (run, walk, both), who can join, owner, admins, members |
| Club style | `in_person`, `virtual` or `anytime`. It sets the defaults and how the club is presented and discovered. It does not lock what the club can schedule |
| Club run | One scheduled run or walk. Its format decides how a workout is matched to it |
| Series | A repeating club run ("Saturdays 8:00 am"). Each occurrence is a club run |
| Attendance | A member's real workout attached to a club run |
| Community club | Created by any Plus member |
| Partner club | A shop or established club that we set up and verify. Gets a verified mark and can have custom Flamey gear |
| Official club | MAD Run Club. One global club run by us, owned jointly by Rob and Dave. Everyone can join. Solves the empty-list problem on day one |

### Run formats

The format belongs to the run, not the club, so a hybrid club can hold a Saturday meetup and also an open weekly run for members who live elsewhere.

| Format | When | Where | A workout matches when |
|---|---|---|---|
| `meetup` | A start time | A meeting point | It starts within 30 minutes of the start time, and its route starts within 400 m of the meeting point |
| `virtual` | A start time | Anywhere | It starts within 45 minutes of the start time |
| `open` | A window of local dates (a day or a week) | Anywhere | Its `local_date` falls inside the window |

`open` is also the answer to time zones. "Any time Saturday, wherever you are" uses each member's own local date, so nobody runs at 3 am.

An `anytime` club needs no runs at all. It is the feed, the leaderboard, the roll call and the members. It can still post an open weekly run if it wants one.

### Run goals

| Goal | Meaning |
|---|---|
| `show_up` | Any counted workout of at least `STREAK_QUALIFYING_MILES` |
| `distance` | Reach a set distance, for example 3 miles |
| `duration` | Move for a set time, for example 30 minutes |
| `group_distance` | Everyone's miles add up to one club target |

A run also sets its activity (run, walk, either) and optional free-text pace groups for meetups.

## The experience

### Finding and joining

1. **Community tab:** the Friends tab becomes Community with two segments, Friends and Clubs. The tab bar stays at five.
2. **Clubs segment:** your clubs first, then the official club, then Browse (by style, activity and tags such as beginners, walkers, early birds). Nearby comes later, once there are enough in-person clubs to fill it.
3. **Links and QR:** every club has `mileaday.run/c/<slug>` and a QR code. A shop prints the poster. The link opens the club page in the app, or a public web page with an App Store button.
4. **Join:** one tap for open clubs, a request for request-to-join clubs, an invite for invite-only clubs.

### The club page

Four sections.

- **Home:** the next run with an "I'm in" button, today's roll call, this week's club miles, recent photos.
- **Runs:** upcoming and past runs. A past run opens its recap.
- **Leaderboard:** the existing podium and list, scoped to members. Same metrics and periods as the friends leaderboard.
- **Members:** everyone, with role marks. Tap through to a profile and add a friend from there.

### Creating a club

Plus only. Three steps: name and photo, style and activity, who can join. Scheduling the first run is offered at the end and can be skipped.

### Tracking a club run

Nothing new to learn. A club run decorates a normal workout, the same rule buddy sessions follow, so streaks, the daily mile, competitions and badges are untouched.

A member can track any way they already do: the in-app tracker, the Watch app, Apple's Workout app, or any other app that writes to Health. The workout reaches us through the existing sync, and attaching it happens after.

**Before the run**

- "I'm in" on the run. This is the RSVP and it is what allows automatic attaching.
- A reminder push 15 minutes before a `meetup` or `virtual` run, and on the last day of an `open` window if they have not run.
- "Start" on the run page opens the normal tracker.

**After the run, four ways to attach**

| Path | When | What the member sees |
|---|---|---|
| Automatic | They said "I'm in" and the workout matches | "Counted for Saturday Long Run" with Undo |
| Suggested | They did not RSVP but the workout matches a run in one of their clubs | A card after the workout and one push: "Looks like you ran with Riverside Runners. Add it?" One tap to accept, one to dismiss |
| From the workout | Any time | "Add to a club run" on the workout detail screen, listing matching runs |
| From the run | Any time within 48 hours | "Add my run" on the run page, listing that day's workouts |

Rules:

- A suggestion is made once per run and never repeated after it is dismissed.
- Stealth workouts are never suggested or attached automatically.
- Hand-entered workouts cannot be attached.
- A workout attaches to at most one run per club.
- An attachment can always be removed by the member.
- A `meetup` workout with no route (indoor, or location off) is suggested but never automatic. The host can also confirm someone from the roster.

**The recap**

When the window closes, the run gets a recap: who came, total miles, total time, the group goal result, and a shared album. Attendees are prompted to add a photo, reusing the crew photo flow. The recap appears in the club feed as "12 of us ran 38 miles".

### Club feed and photos

The post composer gains a "Share to" choice: your feed alone, or your feed and one or more of your clubs. A post can't go to a club without also being on your own feed. Club posts use the existing post card, hype, comments and report sheets, and club members can open, hype and comment on a shared post even when they aren't friends with its author. A post that has other people on it (a buddy walk) can be shared only when everyone on it is in the club. There is no chat in the first version (see Feedback).

### Stats

- **Roll call:** members who got their mile today, as a count and a row of avatars
- **Club streak:** consecutive days at least one member got their mile. A second, harder number (days everyone did) is not built
- **Totals:** club miles this week, month and all time, with milestone moments at round numbers
- **Turnout:** biggest run, average attendance
- **Club records:** longest run, fastest mile, longest member streak
- **Weekly awards,** for the last full Sunday to Saturday week: most miles, biggest jump (over the week before, which must have had at least a mile), early bird (two or more workouts started before 7am local) and most hype given to clubmates. Most loyal waits for run attendance (phase 2). Records and awards count device-measured workouts only, from the day each member joined, and leave out members who keep workouts private

### Competitions (phase 3)

A competition can belong to a club. Two ways to fill it: everyone in the club (members are entered and can opt out), or picked members (the existing invite flow, with the picker showing members instead of friends). Club versus club uses the existing teams and comes later.

### Partner gear (phase 4)

A partner club can have a small gear set earned by verified attendance, for example 1 run: a pin, 5 runs: a hat, 10 runs: a full look. Only `meetup` attendance verified by location or host counts. Each set is art we make by hand and ship as skin files.

### Updates

Every club has an Updates page: the first thing a member sees.

- **Announcements** are from owners and admins and notify every member who hasn't muted the club. An announcement can be marked **Run cancelled** or **Run changed**, which shows as a coloured label and leads the push.
- **Polls** are from owners and admins: a question and two to six options, for a meeting place or a time. One answer or several, open-ended or closing after a day, three days or a week. Members see the results once they vote.
- **Messages** are from any member, unless the club's owners turn member posting off. Replies and votes stay open either way.
- Any of them can carry one photo, with or without words, so a flyer can be the whole post.
- Owners and admins can pin one update to the top and remove anything. Authors can delete their own.
- Every message and reply has Report and Block. A report hides the thing from the reporter at once.

## Rules

| Rule | Decision |
|---|---|
| Create a club | Plus only, enforced on the server |
| Clubs owned | Up to 2 per person, counting every club where they are an owner, whether they created it or were added |
| Clubs joined, free | 1. The official club and partner clubs do not count |
| Clubs joined, Plus | 5. The official club and partner clubs do not count |
| Plus lapses, owner | The club stays and keeps working. The owner cannot create another |
| Plus and co-owners | Only creating a club needs Plus. Someone added as a co-owner or admin does not need it |
| Plus lapses, member of several | Nobody is removed. They cannot join a new club until they are back at the free limit |
| Member cap | 250 for community clubs at launch. Higher for partner and official clubs |
| Roles | Owner, admin, member. See Roles below |
| Owners | Any club can have up to 5. A club always has at least one: the last owner must hand over or archive the club before leaving |
| Official club | Created by a seed script, not through the app, with `rob` and `dave` as owners, looked up by username. Style `anytime`, join policy open, no member cap. It can still post open runs |
| What counts as attendance | A workout passing `countedWorkoutSql` and `deviceMeasuredWorkoutSql`, the same bar competitions use |
| Late syncs | A workout can attach up to 48 hours after the window closes |
| Leaving | Attendance history stays with the member. Their posts leave the club feed with them, and come back if they rejoin |
| Removing a post | The author un-shares their own. An owner or admin can remove anyone's from the club; it can't be shared back. The post itself is never deleted |
| Deleting a club | The owner archives it. Nothing is hard-deleted. Posts shared to both places stay in personal feeds |
| Blocks | Hold everywhere. A blocked person's posts, comments and name in rosters are hidden from the blocker |
| Meeting point | Visible to members only for community clubs. Public for partner clubs |
| Routes | A member's route is never shown to the club unless they post it themselves |

### Roles

Admin is the middle role: someone who helps run the club day to day without being able to change what the club is or who is in charge.

| Can | Member | Admin | Owner |
|---|---|---|---|
| Post, comment, hype, RSVP, attach runs | Yes | Yes | Yes |
| Invite people | If the club allows it | Yes | Yes |
| Schedule, edit and cancel runs and series | | Yes | Yes |
| Approve join requests | | Yes | Yes |
| Confirm attendance from the roster | | Yes | Yes |
| Remove posts and comments | | Yes | Yes |
| Remove or ban a member | | Members only | Members and admins |
| Start a club competition (phase 3) | | Yes | Yes |
| Edit name, photo, description, style, who can join | | | Yes |
| Make or remove admins | | | Yes |
| Add a co-owner | | | Yes |
| Remove a co-owner | | | The club's creator only; any owner can step down |
| Archive the club | | | Yes |

### The official club

- **Name:** MAD Run Club
- **Photo:** the app logo
- **Description:** "The home club for streakers. Run or walk your mile anywhere, any time, then check in with everyone else keeping their streak alive."
- **Owners:** `rob` and `dave`

## Backend

All changes are additive, through Drizzle migrations. No existing endpoint changes shape.

### Data

`clubs`

- `club_id` primary key, `slug` unique
- `name`, `description`, `avatar_url`, `banner_url`, `tags` text array
- `style`: in_person | virtual | anytime
- `activity`: run | walk | both
- `join_policy`: open | request | invite_only
- `visibility`: public | unlisted
- `home_label`, `home_lat`, `home_lng` nullable, `timezone`
- `created_by`, `is_partner`, `is_official`, `member_cap` (null means no cap)
- Ownership is the `owner` role in `club_members`, not a column here, so any club can have co-owners. The service enforces at most 5 owners and at least 1
- `created_at`, `archived_at`

`club_members`

- `club_id`, `user_id`, primary key on both
- `role`: owner | admin | member
- `status`: active | pending | invited | left | removed | banned
- `muted` boolean, `post_alerts` boolean (default off), `joined_at`

`club_run_series`

- Same time model as `buddy_recurring_walks`: `days_of_week`, `minutes_of_day`, `timezone`, `is_active`, `last_spawned_date`. Local wall-clock time, never a stored instant, so it survives DST
- Plus the run template: `title`, `format`, `activity`, `goal_kind`, `goal_value`, meeting point, `window_days` for `open` runs

`club_runs`

- `run_id`, `club_id`, `series_id` nullable
- `title`, `notes`, `format`, `activity`, `goal_kind`, `goal_value`
- `starts_at` for `meetup` and `virtual`
- `window_start`, `window_end` local dates for `open`
- `place_label`, `place_lat`, `place_lng` nullable
- `status`: scheduled | cancelled | closed
- `reminder_sent_at`, claimed before the send, nullable with no default
- `created_by`, `created_at`

`club_run_rsvps`: `run_id`, `user_id`, `status` (in | out)

`club_run_attendance`

- `run_id`, `user_id`, unique on both
- `workout_id`, `miles`, `seconds`
- `source`: auto | suggested | manual | host
- `verified` boolean, true for a location match or a host confirm

`club_run_dismissals`: `run_id`, `user_id`. Suggestions are computed on read; only the dismissal is stored.

`club_reports`: same shape and reasons as `post_reports`.

`club_posts`: `club_id`, `post_id`, primary key on both; `shared_by`, `shared_at`, `removed_at`, `removed_by`. A share, not a new kind of post, so `posts` is unchanged.

New nullable column: `competitions.club_id` in phase 3.

### Matching

`reconcileClubRuns(userId, workoutIds)` runs after upload beside `reconcileBuddySessions` in `workoutController.ts`, fire and forget. For each new workout it finds runs in the member's active clubs whose format rule matches, then attaches it if they said "I'm in" or leaves it to be offered as a suggestion.

A workout's start is `device_end_date` minus `total_duration`. Its start point is the first point of `workout_routes.route`, when a route exists.

### Endpoints

| Endpoint | Purpose |
|---|---|
| `GET /clubs/mine`, `GET /clubs/browse`, `GET /clubs/:id`, `GET /clubs/by-slug/:slug` | Read |
| `POST /clubs`, `PATCH /clubs/:id`, `POST /clubs/:id/archive` | Create (Plus), edit, archive |
| `POST /clubs/:id/join`, `POST /clubs/:id/leave`, `POST /clubs/:id/invite`, `PUT /clubs/:id/notifications` | Membership. Invites go to friends only. Notifications takes `{ muted?, post_alerts? }`: the member's own switches for that club |
| `GET /clubs/:id/members`, `GET /clubs/:id/requests`, `PATCH /clubs/:id/members/:userId` | Roster, requests, and one `action`: approve, decline, remove, ban, unban, make_admin, remove_admin, make_owner, remove_owner, step_down |
| `POST /clubs/:id/avatar`, `DELETE /clubs/:id/avatar` | Club photo |
| `GET /clubs/:id/feed`, `GET /clubs/:id/leaderboard`, `GET /clubs/:id/stats` | Club page. The feed has the unified feed's shape (`items`, `next_before`) |
| `POST /clubs/:id/posts`, `DELETE /clubs/:id/posts/:postId`, `GET /clubs/post/:postId` | Share one of your posts, take it out, and list where a post of yours is shared |
| `POST /clubs/:id/report` | Moderation |
| `GET /clubs/:id/runs`, `POST /clubs/:id/runs`, `POST /clubs/:id/series` | Phase 2 |
| `GET /club-runs/:id`, `POST /club-runs/:id/rsvp` | Phase 2 |
| `POST /club-runs/:id/attendance`, `DELETE /club-runs/:id/attendance` | Attach and remove |
| `GET /club-runs/suggestions`, `POST /club-runs/:id/dismiss` | Suggestions |

### Things that must not break

- **Old app versions:** a club share never enters `getFeed` or `getUnifiedFeed`, so shipped clients see no change. Club members who aren't friends see the post only in the club feed.
- **Photos:** post photos are served by signed url, so the club feed signs them like every other post response.
- **Plus gate:** `requirePlus` lives inside `runPlansController.ts`. Move it to shared middleware and use it for `POST /clubs`.
- **Push:** built: `club_join_request` (to owners and admins), `club_invite`, `club_request_approved`, and `club_post`. All four sit behind one preference, `club_notifications_enabled`, respect a per-club mute and blocks, and go only to devices that declare `run_clubs_v1`. New club posts do not push by default: a member turns on post alerts per club. Phase 2 adds `club_run_reminder`, `club_run_suggestion`, `club_run_recap`.
- **Leaderboards:** the leaderboard query is friends-scoped. Add a member-scoped variant instead of changing the existing one.

## iOS

- `MainTabView`: Friends tab becomes Community. `FriendsListView` moves under the Friends segment unchanged
- New `Views/Clubs/`: list, browse, club page, create flow, run page, recap, attach sheet, member list, admin screens
- Reuse: `PostCardView`, `CommentsSheet`, `ReportPostSheet`, `LeaderboardSection`, `CompeteStandingsRow`, `MADCameraView`, the crew photo flow, `PlusPaywallView` with a new `.clubs` context
- `PostShareStepView`: add clubs as destinations
- `DeepLinkRouter`: `c/<slug>` and `club-run/<id>`
- Dashboard: an optional card for the next club run and today's roll call
- Workout detail: "Add to a club run"
- Post-workout flow: the suggestion card, shown only when there is a match
- Watch: nothing in phase 2. A club run is a normal Watch workout that gets attached after sync

## App Store review

- **User-generated content (1.2):** report a club, report a post or comment (exists), block a user (exists), admins can remove members and posts, and we can archive a club. All of this ships in phase 1, not later.
- **Subscriptions (3.1):** creating a club and joining more than one are Plus features bought through in-app purchase. Partner clubs are not sold in the app.
- **Location (5.1):** matching uses routes the member already syncs. No new permission. Meeting points are never derived from a member's location.
- **Meeting strangers:** in-person community clubs show a short safety note on the run page, and the exact meeting point is members-only.

## Build order

| Phase | Contents |
|---|---|
| 1 | Clubs, membership, roles, club feed, leaderboard, stats, links and QR, moderation, Plus gates, the official club |
| 2 | Runs, series, RSVP, reminders, matching, the four attach paths, recaps |
| 3 | Club competitions |
| 4 | Partner clubs, verified attendance, custom gear, nearby discovery, public club pages on the website |
| Later | Live virtual start with a shared countdown, club versus club, chat |

Phases 1 and 2 are separate pull requests but should launch together. A club with no runs is only complete for `anytime` clubs. The backend for each phase deploys before its iOS release.

## Build status

Phase 1 backend, on `claude/run-clubs-backend` (migration 0119, `clubService.ts`, `scripts/clubs-check.mjs`):

| Piece | State |
|---|---|
| Clubs, membership, roles, join policies, invites, bans | Built |
| Plus gate, join and owned limits, member cap | Built |
| Member-scoped leaderboard | Built |
| Stats: roll call and club miles (week, month, since joining) | Built |
| Stats: club streak, records, weekly awards | Built. `GET /clubs/:id/stats` adds `club_streak`, `records`, `awards`. "Days everyone did" and "most loyal" are not built |
| Reports, blocks, account deletion | Built |
| MAD Run Club seed | Built. The photo is left empty: the app draws its own logo for the official club |
| Club photo upload | Built |
| Club feed: share, un-share, staff removal, open, hype and comment | Built. Posts are shared into a club, so no post read other than direct access changed |
| Club-only posts (not on the author's own feed) | Not built, on purpose |
| Push when someone posts in your club | Built, opt-in per club (`post_alerts`) |
| Pushes (join request, invite, approval) | Built. Sent only to builds that declare `run_clubs_v1`, so nothing goes out until the iOS app ships |
| Public club page for the website | Not built (phase 4) |
| Updates: messages, announcements, polls, replies, photos, pins, reports | Built on `claude/run-clubs-updates-backend` (migration 0121, `clubUpdatesService.ts`, `scripts/club-updates-check.mjs`). Not merged yet |

Phase 1 iOS, on `claude/run-clubs-ios` (`Views/Clubs/`, `Services/ClubService.swift`). Type-checked; not yet run on a device:

| Piece | State |
|---|---|
| Community tab with a Clubs mode (invites, your clubs, find a club, start a club) | Built |
| Find a club: search and filters | Built |
| Club page: join states, Feed, Board, Stats | Built |
| Create and edit a club, photo, close a club | Built. Creating needs Mile A Day+ |
| Members, roles, requests, invites, bans | Built |
| Share your posts into a club | Built, from the club page. Not offered in the post composer yet |
| Report a club, per-club notification settings, leave | Built |
| Pushes and inbox rows open the club | Built (`run_clubs_v1`) |
| Club links | `mileaday://c/<slug>` works. `https://mileaday.run/c/<slug>` needs the website page and universal link path |
| QR poster | Not built |
| German copy | Not translated yet |

Three things differ from the plan above. A post is shared into a club in addition to the author's feed; it can't be club-only. `requirePlus` was left where it is: `createClub` checks Plus itself, so every door is gated without moving run-plans code. And club miles count from the day each member joined, not their whole history.

## Feedback and risks

- **Empty clubs.** A three-person club looks dead. The official club gives every user somewhere to land, and a pilot with two or three real groups should come before any outreach to shops.
- **No chat yet.** Real-time chat among strangers is the heaviest moderation load in the whole feature. Posts and comments already have reporting. Revisit once clubs are in use.
- **The free limit and partner clubs.** If partner clubs counted toward the one-club limit, someone already in a friend's club could not join the shop whose run they just attended. That is why they are exempt.
- **What a shop gets.** A verified page, a printable QR poster, turnout numbers, and gear carrying their look. We need written permission to use a shop's name and logo on gear.
- **Photo storage.** Uploads are on local disk. Club albums will grow it faster than personal posts do. Decide on object storage before phase 2.
- **Scale.** Competitions have no participant cap and scoring has not been run at 250 members. Load-test before phase 3.
- **Gear fraud.** Low stakes, but verified attendance for partner gear keeps "I ran near the shop once" from being enough.
- **Naming.** "Crew" already means buddy walk participants and "team" means competition teams. Use "club" everywhere in code and push types.

## Open questions

1. Can a free member who is an admin schedule runs, or is scheduling owner-only when the owner is the Plus member?
2. Auto-attach needs an "I'm in". Should members be able to turn on "always count my matching runs" per club?
3. Do partners pay anything, now or later? If so it is a business agreement outside the app.
4. Minimum age for joining in-person community clubs.

## Decided

- The Friends tab becomes Community, with Friends and Clubs segments. Revisit once clubs are in use.
- Limits: 5 joined clubs for Plus, 1 for free, 2 owned, 250 members per community club. Revisit once clubs are in use.
- One official club at launch, MAD Run Club, owned by Rob and Dave.
- Any club can have several owners (up to 5), with admin as the middle role.
