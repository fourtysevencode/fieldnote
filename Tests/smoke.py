#!/usr/bin/env python3
"""Exercise migration, Markdown resources, and MCP against a disposable library."""

import fcntl
import json
import os
from pathlib import Path
import plistlib
import shutil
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
        journal_id = str(uuid.uuid4()).upper()
        private_id = str(uuid.uuid4()).upper()
        (legacy / "Notes").mkdir(parents=True)
        (legacy / "Folders.json").write_text(json.dumps([
            {"id": server_id, "name": "Studio", "color": 0, "icon": "book.closed.fill"},
            {"id": journal_id, "name": "Journal", "color": 1, "icon": "book.closed.fill", "journalMCPCreation": True}
        ]))
        old_note = legacy / "Notes" / (note_id + ".json")
        old_note.write_text(json.dumps({
            "id": note_id, "title": "Café research", "body": "## Ideas\n\n- [ ] Test migration",
            "folderID": server_id, "tags": ["planning"], "pinned": True, "trashed": False,
            "created": 1, "updated": 1,
        }))
        (legacy / "Notes" / (private_id + ".json")).write_text(json.dumps({
            "id": private_id, "title": "Unshared", "body": "Quiet morning",
            "folderID": journal_id, "tags": [], "pinned": False, "trashed": False,
            "created": 1, "updated": 1, "journalDay": "2026-12-13", "journalShared": True,
        }))
        previous_settings = {"mcpEnabled": True, "theme": "True Black", "blackAccent": "Mint", "mode": "Live"}
        (legacy / "Settings.json").write_text(json.dumps(previous_settings))
        assert rpc(executable, env, "ping").returncode != 0, "MCP accepted requests before launch"
        app = launch(executable, env)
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
            assert len(declaration["tools"]) == 11
            found = check_ok(tool(executable, env, "search_channels", {"query": "cafe #planning"}))
            assert found["channels"][0]["id"] == note_id.lower()
            assert found["channels"][0]["title"] == "Café-research"
            by_name = check_ok(tool(executable, env, "search_channels", {"query": "#cafe-research"}))
            assert by_name["channels"][0]["id"] == note_id.lower()
            resource = result(executable, env, "resources/list")["resources"][0]
            exported = result(executable, env, "resources/read", {"uri": resource["uri"]})
            assert exported["contents"][0]["text"].startswith("# Café-research\n")
            blocked = rpc(executable, env, "resources/read", {"uri": "file:///tmp/unrelated.md"})
            assert json.loads(blocked.stdout)["error"]["code"] == -32602

            private_uri = f"fieldnote://channels/{private_id.lower()}.md"
            assert private_uri not in str(result(executable, env, "resources/list"))
            assert "error" in json.loads(rpc(executable, env, "resources/read", {"uri": private_uri}).stdout)
            assert tool(executable, env, "read_channel", {"channel_id": private_id}).get("isError")
            assert not check_ok(tool(executable, env, "search_channels", {"query": "Quiet"}))["channels"]
            entry = {"journal_date": "2026-12-13", "title": "Weekly", "markdown": "Wrap up"}
            assert tool(executable, env, "create_channel", {**entry, "server_id": server_id}).get("isError")
            allowed = check_ok(tool(executable, env, "create_channel", {**entry, "server_id": journal_id}))["channel"]
            journal = check_ok(tool(executable, env, "list_channels", {"journal_date": entry["journal_date"]}))
            assert [item["id"] for item in journal["channels"]] == [allowed["id"]]
            assert allowed["journal_date"] == entry["journal_date"]

            created = check_ok(tool(executable, env, "create_channel", {
                "title": "#Release \t smoke", "markdown": "## First\n\nA draft.",
                "server_id": server_id, "tags": ["check"], "pinned": True,
            }))["channel"]
            assert created["title"] == "Release-smoke"
            updated = check_ok(tool(executable, env, "update_channel", {
                "channel_id": created["id"], "expected_revision": created["revision"],
                "find": "A draft.", "replace": "**An edit.**", "title": "Release notes",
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
            assert disk["title"] == "Release-notes"
            assert disk["body"] == read["markdown"] and disk["pinned"]
            for key, value in previous_settings.items():
                assert json.loads((library / "Settings.json").read_text())[key] == value
            print(f"MCP ready in {ready_time:.2f}s on this run.")
            print("Passed migration, scoped resource access, search, creation, editing, stale revisions, Trash, and disk persistence.")
        finally:
            stop(app)
        assert rpc(executable, env, "ping").returncode != 0, "MCP accepted requests after the app stopped"


def wait_for(check, app, failure):
    deadline = time.monotonic() + 10
    while app.poll() is None and time.monotonic() < deadline:
        if check():
            return
        time.sleep(0.1)
    raise AssertionError(failure)


def launch(executable, env):
    return subprocess.Popen([executable], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def stop(app):
    if app.poll() is None:
        app.terminate()
    app.wait(timeout=10)


def verify_shared_library(bundle, upgrade):
    executable = str(bundle.resolve() / "Contents/MacOS/Fieldnote")
    upgraded_executable = str(upgrade.resolve() / "Contents/MacOS/Fieldnote")
    version = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    upgraded_version = plistlib.loads((upgrade / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    assert version != upgraded_version
    instance = uuid.uuid4().hex[:16]
    runtime = Path(f"/private/tmp/fieldnote-mcp-{os.geteuid()}-{instance}")
    runtime.mkdir(mode=0o700)
    try:
        with tempfile.TemporaryDirectory(prefix="fieldnote-restart-") as folder:
            library = Path(folder)
            settings = library / "Settings.json"
            settings.write_text(json.dumps({"mcpEnabled": True, "theme": "Forest", "fontSize": 18,
                                            "automaticallyChecksForUpdates": False}))
            env = dict(os.environ, FIELDNOTE_LIBRARY_PATH=str(library),
                       FIELDNOTE_LEGACY_LIBRARY_PATH="", FIELDNOTE_MCP_INSTANCE=instance)
            lock = os.open(runtime / "lock", os.O_CREAT | os.O_EXCL | os.O_RDWR, 0o600)
            try:
                fcntl.flock(lock, fcntl.LOCK_EX)
                app = launch(executable, env)
                try:
                    wait_for(lambda: bool(json.loads(settings.read_text()).get("lastNote")),
                             app, "Fieldnote did not finish opening the library.")
                    assert json.loads(settings.read_text())["mcpEnabled"] is True, (
                        "A busy listener reset the saved MCP setting."
                    )
                    assert rpc(executable, env, "ping").returncode != 0
                    fcntl.flock(lock, fcntl.LOCK_UN)
                    wait_for(lambda: rpc(executable, env, "ping").returncode == 0,
                             app, "Fieldnote did not start MCP after its endpoint became available.")
                    with (library / ".fieldnote.lock").open("r") as library_lock:
                        try:
                            fcntl.flock(library_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        except BlockingIOError:
                            pass
                        else:
                            raise AssertionError("A second app could take the open library's lock.")
                    channel = check_ok(tool(executable, env, "create_channel", {
                        "title": "Upgrade check", "markdown": "Same note after the update."
                    }))["channel"]
                finally:
                    stop(app)
            finally:
                os.close(lock)

            assert json.loads(settings.read_text())["mcpEnabled"] is True
            assert json.loads(settings.read_text())["lastLaunchedVersion"] == version
            relaunched = launch(upgraded_executable, env)
            try:
                wait_for(lambda: rpc(upgraded_executable, env, "ping").returncode == 0 and
                         json.loads(settings.read_text()).get("lastLaunchedVersion") == upgraded_version,
                         relaunched, "MCP did not restart using the saved preference.")
                prefs = json.loads(settings.read_text())
                assert prefs["mcpEnabled"] is True and prefs["theme"] == "Forest" and prefs["fontSize"] == 18
                assert prefs["automaticallyChecksForUpdates"] is False
                read_back = check_ok(tool(upgraded_executable, env, "read_channel", {"channel_id": channel["id"]}))
                assert read_back["channel"]["markdown"] == "Same note after the update."
            finally:
                stop(relaunched)
        print("Passed MCP preference retention, busy-endpoint recovery, and shared notes/settings across app builds.")
    finally:
        shutil.rmtree(runtime)


def make_test_build(source, destination, build_offset):
    subprocess.run(["/usr/bin/ditto", source, destination], check=True)
    info_path = destination / "Contents/Info.plist"
    info = plistlib.loads(info_path.read_bytes())
    info["CFBundleIdentifier"] = "local.fieldnote.markdown.test"
    info["CFBundleVersion"] = str(int(info["CFBundleVersion"]) + build_offset)
    version = info["CFBundleShortVersionString"].split(".")
    version[-1] = str(int(version[-1]) + build_offset)
    info["CFBundleShortVersionString"] = ".".join(version)
    info_path.write_bytes(plistlib.dumps(info))
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", "-", destination], check=True, capture_output=True)


if __name__ == "__main__":
    bundle = Path(sys.argv[1] if len(sys.argv) > 1 else "build/Fieldnote.app").resolve()
    with tempfile.TemporaryDirectory(prefix="fieldnote-test-apps-") as directory:
        test_bundle = Path(directory) / "Fieldnote Test.app"
        upgrade_bundle = Path(directory) / "Fieldnote Upgraded Test.app"
        make_test_build(bundle, test_bundle, build_offset=0)
        make_test_build(bundle, upgrade_bundle, build_offset=1)
        verify_shared_library(test_bundle, upgrade_bundle)
        run(test_bundle)
