#!/usr/bin/env python3
"""Unit tests for ChromaRSS standalone stdio MCP server (`chromarss_mcp.py`)."""

from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import threading
import unittest
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import chromarss_mcp as mcp  # noqa: E402


def _create_sample_store(app_support_dir: Path) -> Path:
    profiles_dir = app_support_dir / "Profiles"
    profiles_dir.mkdir(parents=True, exist_ok=True)
    profiles = [
        {
            "id": "default",
            "name": "Personal",
            "icon": "person.crop.circle",
            "colorName": "indigo",
            "pinnedFeedURLs": [],
            "folderOrder": ["Tech", "AI"],
            "isDefault": True,
        }
    ]
    (profiles_dir / "profiles.json").write_text(json.dumps(profiles), encoding="utf-8")

    db_path = profiles_dir / "default.store"
    conn = sqlite3.connect(db_path)
    conn.execute(
        """
        CREATE TABLE ZFEED (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZPREFEREXTENSIONBROWSER INTEGER, ZCREATEDAT TIMESTAMP, ZLASTUPDATED TIMESTAMP,
            ZFEEDDESCRIPTION VARCHAR, ZFEEDURL VARCHAR, ZFOLDERNAME VARCHAR,
            ZICONURL VARCHAR, ZSITEURL VARCHAR, ZTITLE VARCHAR
        )
        """
    )
    conn.execute(
        """
        CREATE TABLE ZARTICLE (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZISREAD INTEGER, ZISSTARRED INTEGER, ZFEED INTEGER,
            ZPUBLISHEDAT TIMESTAMP, ZSORTDATE TIMESTAMP, ZAUTHOR VARCHAR,
            ZCONTENTHTML VARCHAR, ZFEEDURL VARCHAR, ZGUID VARCHAR,
            ZIMAGEURL VARCHAR, ZLINK VARCHAR, ZSUMMARY VARCHAR,
            ZTITLE VARCHAR, ZUNIQUEKEY VARCHAR
        )
        """
    )
    conn.execute(
        """
        CREATE TABLE ZBOOKMARKITEM (
            Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER,
            ZCREATEDAT TIMESTAMP, ZCACHEDCONTENTHTML VARCHAR, ZIMAGEURL VARCHAR,
            ZNOTE VARCHAR, ZSNIPPETTEXT VARCHAR, ZSOURCENAME VARCHAR,
            ZTAGSSTORAGE VARCHAR, ZTITLE VARCHAR, ZURL VARCHAR, ZID BLOB
        )
        """
    )

    conn.execute(
        """
        INSERT INTO ZFEED (Z_PK, ZPREFEREXTENSIONBROWSER, ZCREATEDAT, ZLASTUPDATED,
                           ZFEEDDESCRIPTION, ZFEEDURL, ZFOLDERNAME, ZSITEURL, ZTITLE)
        VALUES (1, 0, 780000000.0, 780000100.0, 'AI research news',
                'https://example.com/feed.xml', 'AI', 'https://example.com', 'AI Weekly')
        """
    )
    conn.execute(
        """
        INSERT INTO ZARTICLE (Z_PK, ZISREAD, ZISSTARRED, ZFEED, ZPUBLISHEDAT, ZSORTDATE,
                              ZAUTHOR, ZCONTENTHTML, ZFEEDURL, ZGUID, ZLINK, ZSUMMARY, ZTITLE, ZUNIQUEKEY)
        VALUES
        (1, 0, 1, 1, 780000200.0, 780000200.0, 'Ada', '<p>Full MCP protocol details &amp; architecture.</p>',
         'https://example.com/feed.xml', 'g1', 'https://example.com/post-1', '<p>Unread AI post summary</p>',
         'Understanding MCP 2025', 'key-1'),
        (2, 1, 0, 1, 779000000.0, 779000000.0, 'Bob', '<p>Old post body</p>',
         'https://example.com/feed.xml', 'g2', 'https://example.com/post-2', '<p>Already read</p>',
         'Older Article', 'key-2')
        """
    )
    conn.execute(
        """
        INSERT INTO ZBOOKMARKITEM (Z_PK, ZCREATEDAT, ZNOTE, ZSNIPPETTEXT, ZSOURCENAME,
                                   ZTAGSSTORAGE, ZTITLE, ZURL, ZID)
        VALUES
        (1, 780000300.0, 'Key architecture takeaway', 'Streamable HTTP unifies local & remote MCP servers.',
         'AI Weekly', '["ai","mcp"]', 'MCP Architecture Note', 'https://example.com/post-1', ?),
        (2, 780000050.0, NULL, NULL, 'Swift Org', '["swift","ios"]', 'Swift 6 Concurrency', 'https://swift.org/concurrency', ?)
        """,
        (uuid.uuid4().bytes, uuid.uuid4().bytes),
    )
    conn.commit()
    conn.close()
    return db_path


class ChromaRSSMCPTests(unittest.TestCase):
    def setUp(self) -> None:
        self._env_backup = dict(os.environ)

    def tearDown(self) -> None:
        os.environ.clear()
        os.environ.update(self._env_backup)

    def test_initialize_and_tools_list(self) -> None:
        server = mcp.ChromaRSSMCPServer(allow_bridge=False)
        init_resp = server.handle_message(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {"protocolVersion": "2025-03-26"},
            }
        )
        self.assertIsNotNone(init_resp)
        assert init_resp is not None
        self.assertEqual(init_resp["result"]["serverInfo"]["name"], "chromarss")
        self.assertEqual(init_resp["result"]["protocolVersion"], "2025-03-26")

        notif = server.handle_message({"jsonrpc": "2.0", "method": "notifications/initialized"})
        self.assertIsNone(notif)

        tools_resp = server.handle_message({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
        assert tools_resp is not None
        names = {t["name"] for t in tools_resp["result"]["tools"]}
        self.assertEqual(
            names,
            {
                "list_profiles",
                "list_feeds",
                "get_articles",
                "get_article_content",
                "list_bookmarks",
                "save_bookmark",
                "subscribe_feed",
                "mark_articles_read",
            },
        )

    def test_offline_sqlite_queries_and_write_guard(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            app_support = Path(tmp) / "ChromaRSS"
            _create_sample_store(app_support)
            os.environ["CHROMARSS_APP_SUPPORT_DIR"] = str(app_support)

            server = mcp.ChromaRSSMCPServer(allow_bridge=False)

            profiles = server.handle_message(
                {"jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": {"name": "list_profiles", "arguments": {}}}
            )
            assert profiles is not None
            self.assertEqual(profiles["result"]["structuredContent"]["profiles"][0]["feedCount"], 1)

            feeds = server.handle_message(
                {"jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": {"name": "list_feeds", "arguments": {"folder": "ai"}}}
            )
            assert feeds is not None
            self.assertEqual(feeds["result"]["structuredContent"]["count"], 1)
            self.assertEqual(feeds["result"]["structuredContent"]["feeds"][0]["unreadCount"], 1)

            unread = server.handle_message(
                {
                    "jsonrpc": "2.0",
                    "id": 12,
                    "method": "tools/call",
                    "params": {"name": "get_articles", "arguments": {"unread_only": True, "query": "MCP"}},
                }
            )
            assert unread is not None
            articles_sc = unread["result"]["structuredContent"]
            self.assertEqual(articles_sc["count"], 1)
            self.assertEqual(articles_sc["articles"][0]["uniqueKey"], "key-1")

            content = server.handle_message(
                {
                    "jsonrpc": "2.0",
                    "id": 13,
                    "method": "tools/call",
                    "params": {"name": "get_article_content", "arguments": {"article_key": "key-1"}},
                }
            )
            assert content is not None
            self.assertIn("Full MCP protocol details & architecture.", content["result"]["structuredContent"]["contentText"])

            bookmarks = server.handle_message(
                {
                    "jsonrpc": "2.0",
                    "id": 14,
                    "method": "tools/call",
                    "params": {"name": "list_bookmarks", "arguments": {"tag": "MCP", "snippets_only": True}},
                }
            )
            assert bookmarks is not None
            b_sc = bookmarks["result"]["structuredContent"]
            self.assertEqual(b_sc["count"], 1)
            self.assertEqual(b_sc["bookmarks"][0]["title"], "MCP Architecture Note")
            self.assertEqual(b_sc["bookmarks"][0]["tags"], ["ai", "mcp"])

            write_err = server.handle_message(
                {
                    "jsonrpc": "2.0",
                    "id": 15,
                    "method": "tools/call",
                    "params": {"name": "save_bookmark", "arguments": {"url": "https://example.com"}},
                }
            )
            assert write_err is not None
            self.assertTrue(write_err["result"]["isError"])

    def test_live_bridge_forwarding_with_bearer_auth(self) -> None:
        captured: dict[str, str] = {}

        class MockBridgeHandler(BaseHTTPRequestHandler):
            def do_POST(self) -> None:  # noqa: N802
                captured["auth"] = self.headers.get("Authorization", "")
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                captured["tool"] = body["params"]["name"]
                payload = json.dumps(
                    {
                        "jsonrpc": "2.0",
                        "id": body["id"],
                        "result": {
                            "content": [{"type": "text", "text": '{"saved": true}'}],
                            "structuredContent": {"saved": True},
                            "isError": False,
                        },
                    }
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, format: str, *args: object) -> None:
                return

        httpd = ThreadingHTTPServer(("127.0.0.1", 0), MockBridgeHandler)
        thread = threading.Thread(target=httpd.serve_forever, daemon=True)
        thread.start()
        try:
            port = httpd.server_address[1]
            os.environ["CHROMARSS_MCP_URL"] = f"http://127.0.0.1:{port}/mcp"
            os.environ["CHROMARSS_MCP_TOKEN"] = "secret-test-token-1234"

            server = mcp.ChromaRSSMCPServer(allow_bridge=True)
            resp = server.handle_message(
                {
                    "jsonrpc": "2.0",
                    "id": 99,
                    "method": "tools/call",
                    "params": {"name": "save_bookmark", "arguments": {"url": "https://openai.com", "tags": ["ai"]}},
                }
            )
            assert resp is not None
            self.assertEqual(captured["auth"], "Bearer secret-test-token-1234")
            self.assertEqual(captured["tool"], "save_bookmark")
            self.assertTrue(resp["result"]["structuredContent"]["saved"])
        finally:
            httpd.shutdown()
            httpd.server_close()

    def test_stdio_subprocess_roundtrip(self) -> None:
        script_path = Path(__file__).resolve().parent / "chromarss_mcp.py"
        requests = "\n".join(
            [
                json.dumps({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-03-26"}}),
                json.dumps({"jsonrpc": "2.0", "method": "notifications/initialized"}),
                json.dumps({"jsonrpc": "2.0", "id": 2, "method": "ping"}),
                json.dumps({"jsonrpc": "2.0", "id": 3, "method": "tools/list"}),
            ]
        ) + "\n"
        proc = subprocess.run(
            [sys.executable, str(script_path)],
            input=requests,
            text=True,
            capture_output=True,
            check=True,
        )
        lines = [json.loads(line) for line in proc.stdout.strip().splitlines() if line.strip()]
        self.assertEqual([line["id"] for line in lines], [1, 2, 3])
        self.assertEqual(len(lines[2]["result"]["tools"]), 8)


if __name__ == "__main__":
    unittest.main()
