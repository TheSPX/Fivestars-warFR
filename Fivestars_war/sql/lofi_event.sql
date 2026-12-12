-- ═══════════════════════════════════════════════════════════════════════════
--  lofi_event — schema
--
--  The resource creates both of these itself on first boot, so importing this
--  file is optional. It is here so the tables can be read before they exist.
-- ═══════════════════════════════════════════════════════════════════════════

-- One row per player whose real inventory the event is holding.
--
-- While a row exists, that player is owed their gear back. The resource keeps
-- trying to give it to them — on leave, on the event ending, on their next
-- login, and on the next server start — and only deletes the row once every
-- item is actually back in their inventory.
--
-- PRIMARY KEY on citizenid is load-bearing: it makes a second wipe of an
-- already-vaulted player impossible, which is what stops a relog mid-event from
-- burying somebody's real inventory under an event loadout.
CREATE TABLE IF NOT EXISTS `lofi_event_vault` (
    `citizenid`  VARCHAR(50)   NOT NULL,
    `name`       VARCHAR(100)  NOT NULL DEFAULT '',
    `squad`      VARCHAR(64)   NOT NULL DEFAULT '',
    `stored_at`  INT UNSIGNED  NOT NULL,
    `slots`      INT UNSIGNED  NOT NULL DEFAULT 0,
    `items`      LONGTEXT      NOT NULL,
    PRIMARY KEY (`citizenid`),
    KEY `stored_at` (`stored_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;

-- Append-only audit trail: create, join, leave, kick, deploy, resupply,
-- disconnect, restore, disband.
CREATE TABLE IF NOT EXISTS `lofi_event_log` (
    `id`        INT UNSIGNED  NOT NULL AUTO_INCREMENT,
    `at`        INT UNSIGNED  NOT NULL,
    `action`    VARCHAR(24)   NOT NULL,
    `squad`     VARCHAR(64)   NULL,
    `citizenid` VARCHAR(50)   NULL,
    `name`      VARCHAR(100)  NULL,
    `note`      TEXT          NULL,
    PRIMARY KEY (`id`),
    KEY `at` (`at`),
    KEY `citizenid` (`citizenid`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_general_ci;
