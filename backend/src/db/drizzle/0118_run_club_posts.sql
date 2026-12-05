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
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_club_id_fkey" FOREIGN KEY ("club_id") REFERENCES "public"."clubs"("club_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_post_id_fkey" FOREIGN KEY ("post_id") REFERENCES "public"."posts"("post_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_shared_by_fkey" FOREIGN KEY ("shared_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "club_posts" ADD CONSTRAINT "club_posts_removed_by_fkey" FOREIGN KEY ("removed_by") REFERENCES "public"."users"("user_id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "idx_club_posts_feed" ON "club_posts" USING btree ("club_id","shared_at" DESC NULLS LAST);--> statement-breakpoint
CREATE INDEX "idx_club_posts_post" ON "club_posts" USING btree ("post_id");