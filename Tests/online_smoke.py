#!/usr/bin/env python3
"""Check the online read-only endpoint with disposable notes."""

import json
from pathlib import Path
import platform
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request


repo = Path(__file__).resolve().parents[1]


def compile_harness(folder):
    source = repo / "Sources/App.swift"
    harness_app = folder / source.name
    harness_app.write_text(source.read_text().replace("@main\nfinal class FieldnoteApp", "final class FieldnoteApp", 1))
    arch = platform.machine()
    sdk = subprocess.check_output(["xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    executable = folder / "online-smoke"
    sources = [path for path in sorted((repo / "Sources").glob("*.swift")) if path != source]
    subprocess.run([
        "xcrun", "swiftc", "-O", "-sdk", sdk, "-target", f"{arch}-apple-macos14.0",
        "-I", repo / "build/cmark", "-I", repo / "Vendor/cmark-gfm/src",
        "-I", repo / "Vendor/cmark-gfm/extensions", "-import-objc-header", repo / "Resources/CMark.h",
        *sources, harness_app, repo / "Tests/OnlineHarness.swift", repo / f"build/{arch}/libcmark.a", "-o", executable
    ], check=True)
    return executable


def available_port():
    with socket.socket(socket.AF_INET) as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def wait_for(path, process, seconds):
    deadline = time.monotonic() + seconds
    while process.poll() is None and time.monotonic() < deadline:
        if path.exists():
            return
        time.sleep(0.1)
    assert path.exists(), f"The fixture did not create {path.name}."


def request(url, token=None, message=None, headers=None):
    data = None if message is None else json.dumps(message).encode()
    fields = {
        "Accept": "application/json, text/event-stream",
        **({"Content-Type": "application/json"} if data else {}),
        **({"Authorization": f"Bearer {token}"} if token is not None else {}),
        **(headers or {})
    }
    try:
        with urllib.request.urlopen(urllib.request.Request(url, data=data, headers=fields), timeout=8) as response:
            body = response.read()
            assert response.headers["Cache-Control"] == "no-store"
            return response.status, (json.loads(body) if body else None)
    except urllib.error.HTTPError as error:
        return error.code, None


def verify(connection, url):
    token = connection["token"]

    def rpc(method, params=None):
        return request(url, token, {"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})

    def tool(name, arguments=None):
        status, response = rpc("tools/call", {"name": "fieldnote_" + name, "arguments": arguments or {}})
        assert status == 200
        return response["result"]

    assert request(url)[0] == 401
    assert request(url, "wrong-token")[0] == 401
    assert request(url, token, headers={"Origin": "https://other.example.test"})[0] == 403
    assert request(url, token)[0] == 405
    assert request(url, token, {"jsonrpc": "2.0", "method": "notifications/initialized"}) == (202, None)
    status, result = rpc("initialize", {"protocolVersion": "2025-11-25"})
    assert status == 200 and result["result"]["protocolVersion"] == "2025-11-25"
    unsupported = {"MCP-Protocol-Version": "unsupported"}
    assert request(url, token, {"jsonrpc": "2.0", "id": 1, "method": "ping"}, unsupported)[0] == 400

    status, result = rpc("tools/list")
    assert status == 200
    assert {tool["name"] for tool in result["result"]["tools"]} == {
        "fieldnote_list_channels", "fieldnote_search_channels", "fieldnote_read_channel"
    }
    listing = tool("list_channels", {"include_trashed": True})["structuredContent"]["channels"]
    assert [channel["id"] for channel in listing] == [connection["shared"]]
    assert not tool("search_channels", {"query": "Private fixture."})["structuredContent"]["channels"]
    assert tool("read_channel", {"channel_id": connection["shared"]})["structuredContent"]["channel"]["markdown"] == "Read-only online fixture."
    assert tool("read_channel", {"channel_id": connection["unshared"]})["isError"]
    assert tool("read_channel", {"channel_id": connection["trashed"]})["isError"]
    assert tool("create_channel", {"title": "Unauthorized write"})["isError"]
    shared_uri = f"fieldnote://channels/{connection['shared']}.md"
    status, result = rpc("resources/list")
    assert status == 200
    assert [resource["uri"] for resource in result["result"]["resources"]] == [shared_uri]
    status, result = rpc("resources/read", {"uri": shared_uri})
    assert status == 200
    assert result["result"]["contents"][0]["text"] == "# Test shared channel\n\nRead-only online fixture."
    for key in ["unshared", "trashed"]:
        status, result = rpc("resources/read", {"uri": f"fieldnote://channels/{connection[key]}.md"})
        assert status == 200 and result["error"]["code"] == -32002


def verify_revoked(url, token):
    ping = {"jsonrpc": "2.0", "id": 1, "method": "ping"}
    try:
        status, _ = request(url, token, ping)
        assert status != 200, "Revoked credential still worked."
    except urllib.error.URLError:
        pass


def run(mode):
    with tempfile.TemporaryDirectory(prefix="fieldnote-online-test-") as path:
        folder = Path(path)
        executable = compile_harness(folder)
        process = subprocess.Popen([executable, folder, mode, str(available_port())])
        try:
            ready = folder / "connection.json"
            wait_for(ready, process, 40)
            connection = json.loads(ready.read_text())
            assert "error" not in connection, connection.get("error")
            verify(connection, connection["localURL"])
            public_verified = False
            if mode == "quick":
                try:
                    verify(connection, connection["url"])
                    public_verified = True
                except urllib.error.URLError as error:
                    if not isinstance(error.reason, socket.gaierror):
                        raise
                    print("Cloudflare registered the tunnel. Public DNS resolution was unavailable.")
            (folder / "stop").touch()
            wait_for(folder / "stopped", process, 5)
            verify_revoked(connection["localURL"], connection["token"])
            if public_verified:
                verify_revoked(connection["url"], connection["token"])
        finally:
            (folder / "stop").touch()
            (folder / "exit").touch()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.terminate()
                process.wait(timeout=5)
    print("Passed loopback endpoint authentication, read-only tools, channel scope, and revocation.")
    if public_verified:
        print("Passed the same checks over the public Cloudflare endpoint.")


if __name__ == "__main__":
    run("quick" if "--quick" in sys.argv else "proxy")
