CREATE TABLE sync_records (
    account_id TEXT NOT NULL,
    kind TEXT NOT NULL CHECK (kind IN ('channel', 'server')),
    id TEXT NOT NULL,
    sequence INTEGER NOT NULL,
    revision INTEGER NOT NULL CHECK (revision > 0),
    payload TEXT,
    PRIMARY KEY (account_id, kind, id)
) WITHOUT ROWID;

CREATE TABLE sync_changes (
    account_id TEXT NOT NULL,
    sequence INTEGER NOT NULL,
    mutation_id TEXT NOT NULL,
    kind TEXT NOT NULL,
    record_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    delta TEXT NOT NULL,
    deleted INTEGER NOT NULL CHECK (deleted IN (0, 1)),
    PRIMARY KEY (account_id, sequence),
    UNIQUE (account_id, mutation_id)
) WITHOUT ROWID;

CREATE TABLE sync_receipts (
    account_id TEXT NOT NULL,
    mutation_id TEXT NOT NULL,
    request_hash TEXT NOT NULL,
    applied_sequence INTEGER,
    conflict_sequence INTEGER,
    conflict_revision INTEGER,
    conflict_payload TEXT,
    PRIMARY KEY (account_id, mutation_id)
) WITHOUT ROWID;

CREATE INDEX sync_receipt_conflict_payload
    ON sync_receipts (account_id, conflict_sequence)
    WHERE conflict_payload IS NOT NULL;

CREATE TABLE sync_retention (
    account_id TEXT PRIMARY KEY,
    floor INTEGER NOT NULL
) WITHOUT ROWID;

-- Cap the history and drop superseded bodies immediately after a permanent deletion.
-- The cursor floor tells devices when they must take a new snapshot.
CREATE TRIGGER sync_compact_history AFTER INSERT ON sync_changes
WHEN NEW.sequence > 256 OR NEW.deleted = 1
BEGIN
    INSERT INTO sync_retention (account_id, floor)
    VALUES (NEW.account_id, max(0, NEW.sequence - 256, CASE WHEN NEW.deleted = 1 THEN
        coalesce((SELECT max(sequence) FROM sync_changes
                  WHERE account_id = NEW.account_id AND kind = NEW.kind AND record_id = NEW.record_id
                    AND sequence < NEW.sequence), 0)
        ELSE 0 END))
    ON CONFLICT (account_id) DO UPDATE SET floor = max(floor, excluded.floor);

    DELETE FROM sync_changes WHERE account_id = NEW.account_id
        AND sequence <= (SELECT floor FROM sync_retention WHERE account_id = NEW.account_id);

    UPDATE sync_receipts SET conflict_payload = NULL WHERE account_id = NEW.account_id
        AND conflict_payload IS NOT NULL
        AND conflict_sequence <= (SELECT floor FROM sync_retention WHERE account_id = NEW.account_id);
END;
