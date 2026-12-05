CREATE TABLE "club_message_replies" (
	"reply_id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"message_id" uuid NOT NULL,
	"user_id" text NOT NULL,
	"content" text NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"deleted_at" timestamp with time zone,
	"removed_by" text
);
--> statement-breakpoint
CREATE TABLE "club_message_reports" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"message_id" uuid NOT NULL,
	"target_type" text NOT NULL,
	"target_id" uuid NOT NULL,
	"reporter_id" text NOT NULL,
	"reason" text NOT NULL,
	"details" text,
	"status" text DEFAULT 'open' NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "club_message_reports_target_check" CHECK (target_type IN ('message', 'reply')),
	CONSTRAINT "club_message_reports_reason_check" CHECK (reason IN ('spam', 'nudity', 'harassment', 'violence', 'other'))
);
--> statement-breakpoint
CREATE TABLE "club_messages" (
	"message_id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"club_id" varchar(32) NOT NULL,
	"user_id" text NOT NULL,
	"kind" text DEFAULT 'message' NOT NULL,
	"notice" text,
	"body" text DEFAULT '' NOT NULL,
	"image_url" text,
	"image_aspect" double precision,
	"poll_multi" boolean DEFAULT false NOT NULL,
	"poll_closes_at" timestamp with time zone,
	"pinned_at" timestamp with time zone,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"deleted_at" timestamp with time zone,
	"removed_by" text,
	CONSTRAINT "club_messages_kind_check" CHECK (kind IN ('message', 'announcement', 'poll')),
	CONSTRAINT "club_messages_notice_check" CHECK (notice IS NULL OR notice IN ('cancelled', 'changed'))
);
--> statement-breakpoint
CREATE TABLE "club_poll_options" (
	"option_id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"message_id" uuid NOT NULL,
	"position" integer NOT NULL,
	"label" text NOT NULL
);
--> statement-breakpoint
CREATE TABLE "club_poll_votes" (
	"option_id" uuid NOT NULL,
	"user_id" text NOT NULL,
	"message_id" uuid NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "club_poll_votes_pkey" PRIMARY KEY("option_id","user_id")
);
--> statement-breakpoint
ALTER TABLE "clubs" ADD COLUMN "members_can_post" boolean DEFAULT true NOT NULL;--> statement-breakpoint
ALTER TABLE "club_message_replies" ADD CONSTRAINT "club_message_replies_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "public"."club_messages"("message_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_message_replies" ADD CONSTRAINT "club_message_replies_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_message_replies" ADD CONSTRAINT "club_message_replies_removed_by_fkey" FOREIGN KEY ("removed_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_message_reports" ADD CONSTRAINT "club_message_reports_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "public"."club_messages"("message_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_message_reports" ADD CONSTRAINT "club_message_reports_reporter_id_fkey" FOREIGN KEY ("reporter_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_messages" ADD CONSTRAINT "club_messages_club_id_fkey" FOREIGN KEY ("club_id") REFERENCES "public"."clubs"("club_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_messages" ADD CONSTRAINT "club_messages_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_messages" ADD CONSTRAINT "club_messages_removed_by_fkey" FOREIGN KEY ("removed_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_poll_options" ADD CONSTRAINT "club_poll_options_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "public"."club_messages"("message_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_poll_votes" ADD CONSTRAINT "club_poll_votes_option_id_fkey" FOREIGN KEY ("option_id") REFERENCES "public"."club_poll_options"("option_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_poll_votes" ADD CONSTRAINT "club_poll_votes_message_id_fkey" FOREIGN KEY ("message_id") REFERENCES "public"."club_messages"("message_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_poll_votes" ADD CONSTRAINT "club_poll_votes_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "idx_club_message_replies_message" ON "club_message_replies" USING btree ("message_id","created_at");--> statement-breakpoint
CREATE UNIQUE INDEX "club_message_reports_dedupe_idx" ON "club_message_reports" USING btree ("target_id","reporter_id");--> statement-breakpoint
CREATE INDEX "idx_club_message_reports_status" ON "club_message_reports" USING btree ("status","created_at");--> statement-breakpoint
CREATE INDEX "idx_club_message_reports_reporter" ON "club_message_reports" USING btree ("reporter_id","target_id");--> statement-breakpoint
CREATE INDEX "idx_club_messages_club" ON "club_messages" USING btree ("club_id","created_at" DESC NULLS LAST);--> statement-breakpoint
CREATE INDEX "idx_club_messages_image" ON "club_messages" USING btree ("image_url");--> statement-breakpoint
CREATE UNIQUE INDEX "uq_club_poll_options_position" ON "club_poll_options" USING btree ("message_id","position");--> statement-breakpoint
CREATE INDEX "idx_club_poll_votes_message" ON "club_poll_votes" USING btree ("message_id","user_id");