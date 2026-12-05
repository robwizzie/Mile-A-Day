CREATE TABLE "flamey_change_log" (
	"id" bigserial PRIMARY KEY NOT NULL,
	"user_id" text NOT NULL,
	"kind" text NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
ALTER TABLE "flamey_change_log" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE "flamey_change_log" ADD CONSTRAINT "flamey_change_log_user_id_users_user_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "idx_flamey_change_log_user_created" ON "flamey_change_log" USING btree ("user_id","created_at" DESC NULLS FIRST);