CREATE TABLE "hiit_profiles" (
	"user_id" text PRIMARY KEY NOT NULL,
	"profile" jsonb NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "hiit_sessions" (
	"user_id" text NOT NULL,
	"session_id" uuid NOT NULL,
	"started_at" timestamp with time zone NOT NULL,
	"local_date" date NOT NULL,
	"planned_reps" integer NOT NULL,
	"run_mph" double precision NOT NULL,
	"walk_mph" double precision NOT NULL,
	"max_hr" integer,
	"stopped_early" boolean DEFAULT false NOT NULL,
	"feel" smallint,
	"reps" jsonb DEFAULT '[]'::jsonb NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "hiit_sessions_pkey" PRIMARY KEY("user_id","session_id")
);
--> statement-breakpoint
ALTER TABLE "hiit_profiles" ADD CONSTRAINT "hiit_profiles_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "hiit_sessions" ADD CONSTRAINT "hiit_sessions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "idx_hiit_sessions_user_started" ON "hiit_sessions" USING btree ("user_id","started_at");