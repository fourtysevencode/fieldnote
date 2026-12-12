CREATE TABLE google_calendar_connections (
    account_id TEXT PRIMARY KEY NOT NULL REFERENCES auth_accounts(id) ON DELETE CASCADE,
    sealed_refresh_token TEXT NOT NULL
);
