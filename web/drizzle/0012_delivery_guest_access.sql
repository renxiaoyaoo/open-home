CREATE TABLE `guest_attempts` (
	`id` text PRIMARY KEY NOT NULL,
	`grant_id` text NOT NULL,
	`door_id` text NOT NULL,
	`request_key` text NOT NULL,
	`state` text NOT NULL,
	`created_at` integer NOT NULL,
	`completed_at` integer,
	FOREIGN KEY (`grant_id`) REFERENCES `guest_grants`(`id`) ON UPDATE no action ON DELETE no action,
	CONSTRAINT "guest_attempts_state" CHECK("guest_attempts"."state" IN ('pending','success','failed','unknown','denied'))
);
--> statement-breakpoint
CREATE UNIQUE INDEX `guest_attempts_request` ON `guest_attempts` (`grant_id`,`door_id`,`request_key`);--> statement-breakpoint
CREATE INDEX `guest_attempts_allowance` ON `guest_attempts` (`grant_id`,`door_id`,`state`);--> statement-breakpoint
CREATE TABLE `guest_grants` (
	`id` text PRIMARY KEY NOT NULL,
	`token_hash` text NOT NULL,
	`encrypted_doors` text NOT NULL,
	`created_at` integer NOT NULL,
	`expires_at` integer NOT NULL,
	`revoked_at` integer
);
--> statement-breakpoint
CREATE UNIQUE INDEX `guest_grants_token_hash_unique` ON `guest_grants` (`token_hash`);