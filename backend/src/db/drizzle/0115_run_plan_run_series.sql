CREATE TABLE "run_plan_run_series" (
	"plan_id" uuid NOT NULL,
	"user_id" text NOT NULL,
	"local_date" date NOT NULL,
	"workout_id" varchar(255),
	"prescription_version" integer,
	"series" jsonb,
	"derived" jsonb,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "run_plan_run_series_pkey" PRIMARY KEY("plan_id","local_date")
);
--> statement-breakpoint
ALTER TABLE "run_plan_run_series" ENABLE ROW LEVEL SECURITY;--> statement-breakpoint
ALTER TABLE "run_plan_grades" ALTER COLUMN "on_target" DROP NOT NULL;--> statement-breakpoint
ALTER TABLE "run_plan_grades" ALTER COLUMN "consistency" DROP NOT NULL;--> statement-breakpoint
ALTER TABLE "run_plan_run_series" ADD CONSTRAINT "run_plan_run_series_plan_id_fkey" FOREIGN KEY ("plan_id") REFERENCES "public"."run_plans"("plan_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "run_plan_run_series" ADD CONSTRAINT "run_plan_run_series_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("user_id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "idx_run_plan_run_series_user_date" ON "run_plan_run_series" USING btree ("user_id","local_date");