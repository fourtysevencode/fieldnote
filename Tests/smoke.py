#!/usr/bin/env python3
"""Exercise migration, Markdown resources, and MCP against a disposable library."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import uuid


def rpc(executable, env, method, params=None):
    request = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}}
    return subprocess.run(
        [executable, "--mcp-stdio"], input=json.dumps(request) + "\n", capture_output=True,
        text=True, env=env, timeout=8,
    )


def result(executable, env, method, params=None):
    response = rpc(executable, env, method, params)
    assert response.returncode == 0, response.stderr
    message = json.loads(response.stdout)
    assert message.get("id") == 1 and "result" in message, message
    return message["result"]


def tool(executable, env, name, args=None):
    return result(executable, env, "tools/call", {"name": "fieldnote_" + name, "arguments": args or {}})


def check_ok(response):
    assert not response.get("isError"), response
    return response["structuredContent"]


def run(bundle):
    executable = str(bundle.resolve() / "Contents/MacOS/Fieldnote")
    with tempfile.TemporaryDirectory(prefix="fieldnote-smoke-") as folder:
        scratch = Path(folder)
        legacy = scratch / "Application Support/Fieldnote"
        library = scratch / "Documents/Fieldnote"
        instance = uuid.uuid4().hex[:16]
        env = dict(os.environ, FIELDNOTE_LIBRARY_PATH=str(library),
                   FIELDNOTE_LEGACY_LIBRARY_PATH=str(legacy), FIELDNOTE_MCP_INSTANCE=instance)
        server_id = str(uuid.uuid4()).upper()
        note_id = str(uuid.uuid4()).upper()
        (legacy / "Notes").mkdir(parents=True)
        (legacy / "Folders.json").write_text(json.dumps([
            {"id": server_id, "name": "Studio", "color": 0, "icon": "book.closed.fill"}
        ]))
        old_note = legacy / "Notes" / (note_id + ".json")
        old_note.write_text(json.dumps({
            "id": note_id, "title": "Café research", "body": "## Ideas\n\n- [ ] Test migration",
            "folderID": server_id, "tags": ["planning"], "pinned": True, "trashed": False,
            "created": 1, "updated": 1,
        }))
        previous_settings = {"mcpEnabled": True, "theme": "True Black", "blackAccent": "Mint", "mode": "Live"}
        (legacy / "Settings.json").write_text(json.dumps(previous_settings))
        assert rpc(executable, env, "ping").returncode != 0, "MCP accepted requests before launch"
        app = subprocess.Popen([executable], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            start = time.monotonic()
            while True:
                response = rpc(executable, env, "initialize", {
                    "protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "smoke", "version": "1"}
                })
                if response.returncode == 0:
                    handshake = json.loads(response.stdout)["result"]
                    assert handshake["protocolVersion"] == "2025-11-25"
                    break
                assert app.poll() is None and time.monotonic() - start < 15, response.stderr
                time.sleep(0.1)
            ready_time = time.monotonic() - start

            assert (library / "Notes" / old_note.name).exists() and old_note.exists()
            servers = check_ok(tool(executable, env, "list_servers"))["servers"]
            assert servers[0]["icon"] == "book.closed.fill"
            declaration = result(executable, env, "tools/list")
            assert len(declaration["tools"]) == 10
            found = check_ok(tool(executable, env, "search_channels", {"query": "cafe #planning"}))
            assert found["channels"][0]["id"] == note_id.lower()
            resource = result(executable, env, "resources/list")["resources"][0]
            exported = result(executable, env, "resources/read", {"uri": resource["uri"]})
            assert exported["contents"][0]["text"].startswith("# Café research\n")
            blocked = rpc(executable, env, "resources/read", {"uri": "file:///tmp/unrelated.md"})
            assert json.loads(blocked.stdout)["error"]["code"] == -32602

            created = check_ok(tool(executable, env, "create_channel", {
                "title": "#Release smoke", "markdown": "## First\n\nA draft.",
                "server_id": server_id, "tags": ["check"], "pinned": True,
            }))["channel"]
            updated = check_ok(tool(executable, env, "update_channel", {
                "channel_id": created["id"], "expected_revision": created["revision"],
                "find": "A draft.", "replace": "**An edit.**",
            }))["channel"]
            stale = tool(executable, env, "update_channel", {
                "channel_id": created["id"], "expected_revision": created["revision"], "markdown": "Wrong",
            })
            assert stale.get("isError"), stale
            read = check_ok(tool(executable, env, "read_channel", {"channel_id": created["id"]}))["channel"]
            assert read["markdown"] == "## First\n\n**An edit.**"
            trashed = check_ok(tool(executable, env, "trash_channel", {
                "channel_id": created["id"], "expected_revision": updated["revision"],
            }))["channel"]
            assert trashed["trashed"]
            restored = check_ok(tool(executable, env, "restore_channel", {
                "channel_id": created["id"], "expected_revision": trashed["revision"],
            }))["channel"]
            assert not restored["trashed"] and restored["id"] == created["id"]
            disk = json.loads((library / "Notes" / (created["id"].upper() + ".json")).read_text())
            assert disk["body"] == read["markdown"] and disk["pinned"]
            for key, value in previous_settings.items():
                assert json.loads((library / "Settings.json").read_text())[key] == value
            print(f"MCP ready in {ready_time:.2f}s on this run.")
            print("Passed migration, scoped resource access, search, creation, editing, stale revisions, Trash, and disk persistence.")
        finally:
            app.terminate()
            app.wait(timeout=10)
        assert rpc(executable, env, "ping").returncode != 0, "MCP accepted requests after the app stopped"


if __name__ == "__main__":
    run(Path(sys.argv[1] if len(sys.argv) > 1 else "build/Fieldnote.app"))
