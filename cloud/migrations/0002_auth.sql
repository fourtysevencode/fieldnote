CREATE TABLE auth_accounts (
    id TEXT PRIMARY KEY NOT NULL,
    google_subject TEXT NOT NULL UNIQUE,
    email TEXT,
    name TEXT
);

CREATE TABLE auth_browser_sessions (
    token_hash TEXT PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL REFERENCES auth_accounts(id) ON DELETE CASCADE,
    expires_at INTEGER NOT NULL
);
CREATE INDEX auth_browser_sessions_expiry ON auth_browser_sessions(expires_at);

CREATE TABLE auth_browser_flows (
    token_hash TEXT PRIMARY KEY NOT NULL,
    purpose TEXT NOT NULL,
    payload TEXT NOT NULL,
    expires_at INTEGER NOT NULL
);
CREATE INDEX auth_browser_flows_expiry ON auth_browser_flows(expires_at);

CREATE TABLE auth_mcp_grants (
    id TEXT PRIMARY KEY NOT NULL,
    account_id TEXT NOT NULL REFERENCES auth_accounts(id) ON DELETE CASCADE,
    client_name TEXT NOT NULL,
    channel_ids TEXT NOT NULL,
    expires_at INTEGER NOT NULL
);
CREATE INDEX auth_mcp_grants_account ON auth_mcp_grants(account_id, expires_at);
CREATE INDEX auth_mcp_grants_expiry ON auth_mcp_grants(expires_at);

CREATE TABLE auth_native_client (
    slot INTEGER PRIMARY KEY NOT NULL CHECK(slot = 1),
    client_id TEXT NOT NULL UNIQUE
);
