CREATE TABLE "year_in_miles_push_log" (
	"user_id" text NOT NULL,
	"year" integer NOT NULL,
	"sent_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "year_in_miles_push_log_pkey" PRIMARY KEY("user_id","year")
);
--> statement-breakpoint
ALTER TABLE "year_in_miles_push_log" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE "year_in_miles_push_log" ADD CONSTRAINT "year_in_miles_push_log_user_id_users_user_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;