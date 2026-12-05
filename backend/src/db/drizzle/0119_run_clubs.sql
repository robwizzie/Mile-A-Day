CREATE TABLE "club_members" (
	"club_id" varchar(32) NOT NULL,
	"user_id" text NOT NULL,
	"role" text DEFAULT 'member' NOT NULL,
	"status" text NOT NULL,
	"muted" boolean DEFAULT false NOT NULL,
	"post_alerts" boolean DEFAULT false NOT NULL,
	"invited_by" text,
	"joined_at" timestamp with time zone,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "club_members_pkey" PRIMARY KEY("club_id","user_id"),
	CONSTRAINT "club_members_role_check" CHECK (role IN ('owner', 'admin', 'member')),
	CONSTRAINT "club_members_status_check" CHECK (status IN ('active', 'pending', 'invited', 'left', 'removed', 'banned'))
);
--> statement-breakpoint
CREATE TABLE "club_posts" (
	"club_id" varchar(32) NOT NULL,
	"post_id" uuid NOT NULL,
	"shared_by" text,
	"shared_at" timestamp with time zone DEFAULT now() NOT NULL,
	"removed_at" timestamp with time zone,
	"removed_by" text,
	CONSTRAINT "club_posts_pkey" PRIMARY KEY("club_id","post_id")
);
--> statement-breakpoint
CREATE TABLE "club_reports" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"club_id" varchar(32) NOT NULL,
	"reporter_id" text NOT NULL,
	"reason" text NOT NULL,
	"details" text,
	"status" text DEFAULT 'open' NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "club_reports_reason_check" CHECK (reason IN ('spam', 'nudity', 'harassment', 'violence', 'other'))
);
--> statement-breakpoint
CREATE TABLE "clubs" (
	"club_id" varchar(32) PRIMARY KEY DEFAULT replace((gen_random_uuid())::text, '-'::text, ''::text) NOT NULL,
	"slug" text NOT NULL,
	"name" text NOT NULL,
	"description" text DEFAULT '' NOT NULL,
	"avatar_url" text,
	"banner_url" text,
	"tags" text[] DEFAULT '{}'::text[] NOT NULL,
	"style" text NOT NULL,
	"activity" text NOT NULL,
	"join_policy" text NOT NULL,
	"visibility" text DEFAULT 'public' NOT NULL,
	"members_can_invite" boolean DEFAULT false NOT NULL,
	"home_label" text,
	"home_lat" double precision,
	"home_lng" double precision,
	"timezone" text,
	"created_by" text,
	"is_partner" boolean DEFAULT false NOT NULL,
	"is_official" boolean DEFAULT false NOT NULL,
	"member_cap" integer,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	"archived_at" timestamp with time zone,
	CONSTRAINT "clubs_style_check" CHECK (style IN ('in_person', 'virtual', 'anytime')),
	CONSTRAINT "clubs_activity_check" CHECK (activity IN ('run', 'walk', 'both')),
	CONSTRAINT "clubs_join_policy_check" CHECK (join_policy IN ('open', 'request', 'invite_only')),
	CONSTRAINT "clubs_visibility_check" CHECK (visibility IN ('public', 'unlisted'))
);
--> statement-breakpoint
ALTER TABLE "notification_settings" ADD COLUMN "club_notifications_enabled" boolean DEFAULT true;--> statement-breakpoint
ALTER TABLE "club_members" ADD CONSTRAINT "club_members_club_id_fkey" FOREIGN KEY ("club_id") REFERENCES "public"."clubs"("club_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_members" ADD CONSTRAINT "club_members_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_members" ADD CONSTRAINT "club_members_invited_by_fkey" FOREIGN KEY ("invited_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_club_id_fkey" FOREIGN KEY ("club_id") REFERENCES "public"."clubs"("club_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_post_id_fkey" FOREIGN KEY ("post_id") REFERENCES "public"."posts"("post_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_shared_by_fkey" FOREIGN KEY ("shared_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_removed_by_fkey" FOREIGN KEY ("removed_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_reports" ADD CONSTRAINT "club_reports_club_id_fkey" FOREIGN KEY ("club_id") REFERENCES "public"."clubs"("club_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_reports" ADD CONSTRAINT "club_reports_reporter_id_fkey" FOREIGN KEY ("reporter_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "clubs" ADD CONSTRAINT "clubs_created_by_fkey" FOREIGN KEY ("created_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "idx_club_members_user" ON "club_members" USING btree ("user_id","status");--> statement-breakpoint
CREATE INDEX "idx_club_members_club_status" ON "club_members" USING btree ("club_id","status","joined_at");--> statement-breakpoint
CREATE INDEX "idx_club_posts_feed" ON "club_posts" USING btree ("club_id","shared_at" DESC NULLS LAST);--> statement-breakpoint
CREATE INDEX "idx_club_posts_post" ON "club_posts" USING btree ("post_id");--> statement-breakpoint
CREATE UNIQUE INDEX "club_reports_dedupe_idx" ON "club_reports" USING btree ("club_id","reporter_id");--> statement-breakpoint
CREATE INDEX "idx_club_reports_status" ON "club_reports" USING btree ("status","created_at");--> statement-breakpoint
CREATE UNIQUE INDEX "uq_clubs_slug" ON "clubs" USING btree ("slug");--> statement-breakpoint
CREATE INDEX "idx_clubs_browse" ON "clubs" USING btree ("visibility","archived_at");