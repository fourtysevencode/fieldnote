ALTER TABLE auth_mcp_grants ADD COLUMN manage_library INTEGER NOT NULL DEFAULT 0 CHECK (manage_library IN (0, 1));
