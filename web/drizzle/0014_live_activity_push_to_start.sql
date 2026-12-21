CREATE TABLE `live_activity_push_to_start` (
	`device_id` text PRIMARY KEY NOT NULL,
	`push_token` text NOT NULL,
	`environment` text NOT NULL,
	`created_at` integer NOT NULL,
	`updated_at` integer NOT NULL,
	FOREIGN KEY (`device_id`) REFERENCES `client_devices`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE TABLE `live_activity_watches` (
	`device_id` text NOT NULL,
	`provider` text NOT NULL,
	`resource_id` text NOT NULL,
	`resource_name` text NOT NULL,
	`started_at` integer,
	`created_at` integer NOT NULL,
	`updated_at` integer NOT NULL,
	PRIMARY KEY(`device_id`, `provider`, `resource_id`),
	FOREIGN KEY (`device_id`) REFERENCES `client_devices`(`id`) ON UPDATE no action ON DELETE cascade
);
