#!/usr/bin/env python3
"""
ChromaRSS standalone stdio MCP Server (zero external dependencies).

Supports:
1. Live HTTP MCP bridge forwarding to running ChromaRSS app (`http://127.0.0.1:<port>/mcp`)
   discovered via `mcp-bridge.json` or `CHROMARSS_MCP_URL` / `CHROMARSS_MCP_TOKEN`.
2. Offline read-only SwiftData SQLite fallback when ChromaRSS is closed on macOS.
"""

from __future__ import annotations

import datetime as dt
import glob
import html
import json
import os
import re
import sqlite3
import sys
import urllib.error
import urllib.request
import uuid
from html.parser import HTMLParser
from pathlib import Path
from typing import Any

PROTOCOL_VERSION = "2025-03-26"
APPLE_REFERENCE_EPOCH_OFFSET = 978307200.0  # Seconds between 1970-01-01 and 2001-01-01

TOOL_DEFINITIONS: list[dict[str, Any]] = [
    {
        "name": "list_profiles",
        "description": "List all ChromaRSS workspace profiles, active profile ID, folder ordering, and feed counts.",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "list_feeds",
        "description": "List subscribed RSS/Atom/JSON and rsshub:// feeds with unread counts and folder groups.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "profile": {"type": "string", "description": "Optional profile ID or name."},
                "folder": {"type": "string", "description": "Optional folder/group name filter."},
            },
        },
    },
    {
        "name": "get_articles",
        "description": "Query articles by feed URL, unread/starred state, or keyword search.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "profile": {"type": "string"},
                "feed_url": {"type": "string"},
                "unread_only": {"type": "boolean"},
                "starred_only": {"type": "boolean"},
                "query": {"type": "string"},
                "limit": {"type": "integer", "minimum": 1, "maximum": 200},
                "include_content": {"type": "boolean"},
            },
        },
    },
    {
        "name": "get_article_content",
        "description": "Read full plain-text content for a saved article_key or URL (runs live reader extraction when ChromaRSS is open and fetch_full=true).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "profile": {"type": "string"},
                "article_key": {"type": "string"},
                "url": {"type": "string"},
                "fetch_full": {"type": "boolean"},
            },
        },
    },
    {
        "name": "list_bookmarks",
        "description": "List saved bookmarks and text snippets filtered by tag, snippets_only, or keyword.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "profile": {"type": "string"},
                "tag": {"type": "string"},
                "snippets_only": {"type": "boolean"},
                "query": {"type": "string"},
                "limit": {"type": "integer", "minimum": 1, "maximum": 200},
            },
        },
    },
    {
        "name": "save_bookmark",
        "description": "Save a URL bookmark or highlighted snippet into ChromaRSS with tags and notes (requires running ChromaRSS bridge).",
        "inputSchema": {
            "type": "object",
            "required": ["url"],
            "properties": {
                "profile": {"type": "string"},
                "url": {"type": "string"},
                "title": {"type": "string"},
                "snippet": {"type": "string"},
                "note": {"type": "string"},
                "tags": {"type": "array", "items": {"type": "string"}},
                "source_name": {"type": "string"},
            },
        },
    },
    {
        "name": "subscribe_feed",
        "description": "Subscribe to a new RSS/Atom/JSON feed or rsshub:// route (requires running ChromaRSS bridge).",
        "inputSchema": {
            "type": "object",
            "required": ["url"],
            "properties": {
                "profile": {"type": "string"},
                "url": {"type": "string"},
                "folder": {"type": "string"},
                "prefer_extension_browser": {"type": "boolean"},
            },
        },
    },
    {
        "name": "mark_articles_read",
        "description": "Mark specific article_keys or an entire feed_url as read or unread (requires running ChromaRSS bridge).",
        "inputSchema": {
            "type": "object",
            "properties": {
                "profile": {"type": "string"},
                "article_keys": {"type": "array", "items": {"type": "string"}},
                "feed_url": {"type": "string"},
                "is_read": {"type": "boolean"},
            },
        },
    },
]


class _HTMLTextParser(HTMLParser):
    def __init__(self, preserve_paragraphs: bool = True) -> None:
        super().__init__()
        self.preserve_paragraphs = preserve_paragraphs
        self._chunks: list[str] = []
        self._ignored_depth = 0

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        tag_l = tag.lower()
        if tag_l in {"script", "style", "noscript"}:
            self._ignored_depth += 1
        elif self.preserve_paragraphs and tag_l in {"p", "br", "li", "h1", "h2", "h3", "h4", "blockquote", "div"}:
            self._chunks.append("\n")

    def handle_endtag(self, tag: str) -> None:
        tag_l = tag.lower()
        if tag_l in {"script", "style", "noscript"} and self._ignored_depth > 0:
            self._ignored_depth -= 1
        elif self.preserve_paragraphs and tag_l in {"p", "li", "h1", "h2", "h3", "h4", "blockquote"}:
            self._chunks.append("\n")

    def handle_data(self, data: str) -> None:
        if self._ignored_depth == 0:
            self._chunks.append(data)


def html_to_text(raw_html: str | None, max_length: int = 8000, preserve_paragraphs: bool = True) -> str:
    if not raw_html:
        return ""
    parser = _HTMLTextParser(preserve_paragraphs=preserve_paragraphs)
    try:
        parser.feed(raw_html)
        parser.close()
    except Exception:
        pass
    text = html.unescape("".join(parser._chunks))
    if preserve_paragraphs:
        lines = [re.sub(r"[ \t]+", " ", ln).strip() for ln in text.splitlines()]
        text = re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()
    else:
        text = re.sub(r"\s+", " ", text).strip()
    if len(text) > max_length:
        return text[: max_length - 1].rstrip() + "…"
    return text


def apple_ts_to_iso(ts: float | int | None) -> str | None:
    if ts is None:
        return None
    try:
        unix_ts = float(ts) + APPLE_REFERENCE_EPOCH_OFFSET
        return dt.datetime.fromtimestamp(unix_ts, tz=dt.timezone.utc).isoformat().replace("+00:00", "Z")
    except Exception:
        return None


def decode_tags(storage: str | None) -> list[str]:
    """Decode the JSON string array that the app's BookmarkTagCodec writes to ZTAGSSTORAGE."""
    try:
        decoded = json.loads(storage or "[]")
    except ValueError:
        return []
    if not isinstance(decoded, list):
        return []
    return [tag.strip() for tag in decoded if isinstance(tag, str) and tag.strip()]


def _candidate_app_support_dirs() -> list[Path]:
    env_dir = os.environ.get("CHROMARSS_APP_SUPPORT_DIR")
    if env_dir:
        return [Path(env_dir).expanduser()]

    home = Path.home()
    candidates = [
        home / "Library" / "Application Support" / "ChromaRSS",
    ]
    container_pattern = str(home / "Library" / "Containers" / "*" / "Data" / "Library" / "Application Support" / "ChromaRSS")
    for match in sorted(glob.glob(container_pattern)):
        candidates.append(Path(match))
    return candidates


def discover_bridge_config() -> tuple[str | None, str | None]:
    env_url = (os.environ.get("CHROMARSS_MCP_URL") or "").strip()
    env_token = (os.environ.get("CHROMARSS_MCP_TOKEN") or "").strip()
    if env_url and env_token:
        return env_url, env_token

    for base_dir in _candidate_app_support_dirs():
        bridge_file = base_dir / "mcp-bridge.json"
        if bridge_file.is_file():
            try:
                data = json.loads(bridge_file.read_text(encoding="utf-8"))
                endpoint = (data.get("mcpEndpoint") or "").strip()
                token = (data.get("token") or "").strip()
                if endpoint and token:
                    return endpoint, token
            except Exception:
                continue

    return (env_url or None), (env_token or None)


def _discover_profiles_root() -> Path | None:
    for base_dir in _candidate_app_support_dirs():
        profiles_dir = base_dir / "Profiles"
        if profiles_dir.is_dir():
            return profiles_dir
        default_store = base_dir.parent / "default.store"
        if default_store.is_file():
            return base_dir
    return None


def _load_profiles() -> list[dict[str, Any]]:
    profiles_root = _discover_profiles_root()
    if profiles_root is not None:
        profiles_json = profiles_root / "profiles.json"
        if profiles_json.is_file():
            try:
                loaded = json.loads(profiles_json.read_text(encoding="utf-8"))
                if isinstance(loaded, list) and loaded:
                    return loaded
            except Exception:
                pass
    return [
        {
            "id": "default",
            "name": "Personal",
            "icon": "person.crop.circle",
            "colorName": "indigo",
            "pinnedFeedURLs": [],
            "folderOrder": [],
            "isDefault": True,
        }
    ]


def _resolve_store_path(profile_arg: str | None) -> tuple[dict[str, Any], Path | None]:
    profiles = _load_profiles()
    target = (profile_arg or "").strip().lower()
    selected = profiles[0]
    if target:
        for p in profiles:
            if str(p.get("id", "")).lower() == target or str(p.get("name", "")).lower() == target:
                selected = p
                break
    else:
        active_id = (os.environ.get("CHROMARSS_ACTIVE_PROFILE_ID") or "").strip().lower()
        if active_id:
            for p in profiles:
                if str(p.get("id", "")).lower() == active_id:
                    selected = p
                    break

    profiles_root = _discover_profiles_root()
    if profiles_root is None:
        return selected, None

    # Standard SwiftData store candidates:
    # - Secondary profiles live at Profiles/<id>.store
    # - Default profile may live at Profiles/<id>.store, Profiles/default.store, or ../default.store
    candidates: list[Path] = []
    if profiles_root.name == "Profiles":
        candidates.append(profiles_root / f"{selected.get('id', 'default')}.store")
        if selected.get("isDefault"):
            candidates.append(profiles_root.parent.parent / "default.store")
            candidates.append(profiles_root.parent / "default.store")
    else:
        candidates.append(profiles_root / f"{selected.get('id', 'default')}.store")
        candidates.append(profiles_root.parent / "default.store")

    for candidate in candidates:
        if candidate.is_file():
            return selected, candidate
    return selected, None


class OfflineSQLiteReader:
    """Read-only SQLite fallback matching ChromaRSS SwiftData ZFEED / ZARTICLE / ZBOOKMARKITEM schemas."""

    def _connect(self, db_path: Path) -> sqlite3.Connection:
        conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=2.0)
        conn.row_factory = sqlite3.Row
        return conn

    def list_profiles(self) -> dict[str, Any]:
        profiles = _load_profiles()
        out: list[dict[str, Any]] = []
        for idx, p in enumerate(profiles):
            _, store = _resolve_store_path(str(p.get("id", "")))
            feed_count = 0
            if store is not None:
                try:
                    with self._connect(store) as conn:
                        row = conn.execute("SELECT COUNT(*) AS cnt FROM ZFEED").fetchone()
                        if row:
                            feed_count = int(row["cnt"])
                except Exception:
                    pass
            out.append(
                {
                    "id": p.get("id", "default"),
                    "name": p.get("name", "Personal"),
                    "icon": p.get("icon", "person.crop.circle"),
                    "colorName": p.get("colorName", "indigo"),
                    "isDefault": bool(p.get("isDefault", idx == 0)),
                    "isActive": idx == 0,
                    "feedCount": feed_count,
                    "folderOrder": p.get("folderOrder") or [],
                }
            )
        return {"activeProfileId": out[0]["id"] if out else "default", "profiles": out, "mode": "offline-sqlite"}

    def list_feeds(self, args: dict[str, Any]) -> dict[str, Any]:
        profile, store = _resolve_store_path(args.get("profile"))
        if store is None:
            return {"error": "No local ChromaRSS SwiftData store found. Launch ChromaRSS once to initialize."}

        folder_filter = (args.get("folder") or "").strip().lower()
        with self._connect(store) as conn:
            rows = conn.execute(
                """
                SELECT f.ZFEEDURL, f.ZTITLE, f.ZSITEURL, f.ZFEEDDESCRIPTION, f.ZFOLDERNAME,
                       f.ZLASTUPDATED, f.ZCREATEDAT,
                       COUNT(a.Z_PK) AS totalArticles,
                       SUM(CASE WHEN COALESCE(a.ZISREAD, 0) = 0 THEN 1 ELSE 0 END) AS unreadCount
                FROM ZFEED f
                LEFT JOIN ZARTICLE a ON a.ZFEEDURL = f.ZFEEDURL
                GROUP BY f.Z_PK
                ORDER BY LOWER(COALESCE(f.ZTITLE, f.ZFEEDURL)) ASC
                """
            ).fetchall()

        feeds = []
        for r in rows:
            folder_val = r["ZFOLDERNAME"] or ""
            if folder_filter and folder_val.lower() != folder_filter:
                continue
            item: dict[str, Any] = {
                "feedURL": r["ZFEEDURL"],
                "title": r["ZTITLE"],
                "unreadCount": int(r["unreadCount"] or 0),
                "totalArticles": int(r["totalArticles"] or 0),
            }
            if r["ZSITEURL"]:
                item["siteURL"] = r["ZSITEURL"]
            if r["ZFEEDDESCRIPTION"]:
                item["description"] = r["ZFEEDDESCRIPTION"]
            if folder_val:
                item["folder"] = folder_val
            if r["ZLASTUPDATED"] is not None:
                item["lastUpdated"] = apple_ts_to_iso(r["ZLASTUPDATED"])
            if r["ZCREATEDAT"] is not None:
                item["createdAt"] = apple_ts_to_iso(r["ZCREATEDAT"])
            feeds.append(item)

        return {
            "profile": profile.get("name", "Personal"),
            "profileId": profile.get("id", "default"),
            "count": len(feeds),
            "feeds": feeds,
            "mode": "offline-sqlite",
        }

    def get_articles(self, args: dict[str, Any]) -> dict[str, Any]:
        profile, store = _resolve_store_path(args.get("profile"))
        if store is None:
            return {"error": "No local ChromaRSS SwiftData store found."}

        feed_url = (args.get("feed_url") or "").strip().lower()
        unread_only = bool(args.get("unread_only"))
        starred_only = bool(args.get("starred_only"))
        include_content = bool(args.get("include_content"))
        query = (args.get("query") or "").strip().lower()
        limit = max(1, min(int(args.get("limit") or 30), 200))

        with self._connect(store) as conn:
            rows = conn.execute(
                """
                SELECT a.ZUNIQUEKEY, a.ZFEEDURL, a.ZTITLE, a.ZLINK, a.ZAUTHOR, a.ZSUMMARY,
                       a.ZCONTENTHTML, a.ZPUBLISHEDAT, a.ZSORTDATE, a.ZISREAD, a.ZISSTARRED,
                       f.ZTITLE AS feedTitle
                FROM ZARTICLE a
                LEFT JOIN ZFEED f ON f.ZFEEDURL = a.ZFEEDURL
                ORDER BY COALESCE(a.ZSORTDATE, 0) DESC
                """
            ).fetchall()

        matched: list[dict[str, Any]] = []
        for r in rows:
            if feed_url and (r["ZFEEDURL"] or "").lower() != feed_url:
                continue
            is_read = bool(r["ZISREAD"])
            is_starred = bool(r["ZISSTARRED"])
            if unread_only and is_read:
                continue
            if starred_only and not is_starred:
                continue

            summary_text = html_to_text(r["ZSUMMARY"], max_length=600, preserve_paragraphs=False)
            if query:
                haystack = " ".join(
                    [
                        r["ZTITLE"] or "",
                        r["ZAUTHOR"] or "",
                        summary_text,
                        r["feedTitle"] or "",
                        r["ZLINK"] or "",
                    ]
                ).lower()
                if query not in haystack:
                    continue

            item: dict[str, Any] = {
                "uniqueKey": r["ZUNIQUEKEY"],
                "feedURL": r["ZFEEDURL"],
                "feedTitle": r["feedTitle"] or r["ZFEEDURL"],
                "title": r["ZTITLE"],
                "link": r["ZLINK"],
                "isRead": is_read,
                "isStarred": is_starred,
                "sortDate": apple_ts_to_iso(r["ZSORTDATE"]),
            }
            if r["ZAUTHOR"]:
                item["author"] = r["ZAUTHOR"]
            if summary_text:
                item["summary"] = summary_text
            if r["ZPUBLISHEDAT"] is not None:
                item["publishedAt"] = apple_ts_to_iso(r["ZPUBLISHEDAT"])
            if include_content:
                item["contentText"] = html_to_text(r["ZCONTENTHTML"] or r["ZSUMMARY"], max_length=8000, preserve_paragraphs=True)
            matched.append(item)
            if len(matched) >= limit:
                break

        return {
            "profile": profile.get("name", "Personal"),
            "profileId": profile.get("id", "default"),
            "count": len(matched),
            "articles": matched,
            "mode": "offline-sqlite",
        }

    def get_article_content(self, args: dict[str, Any]) -> dict[str, Any]:
        profile, store = _resolve_store_path(args.get("profile"))
        if store is None:
            return {"error": "No local ChromaRSS SwiftData store found."}

        article_key = (args.get("article_key") or "").strip()
        url = (args.get("url") or "").strip()
        if not article_key and not url:
            return {"error": "Provide either article_key or url."}

        with self._connect(store) as conn:
            if article_key:
                row = conn.execute(
                    """
                    SELECT a.*, f.ZTITLE AS feedTitle
                    FROM ZARTICLE a LEFT JOIN ZFEED f ON f.ZFEEDURL = a.ZFEEDURL
                    WHERE a.ZUNIQUEKEY = ? LIMIT 1
                    """,
                    (article_key,),
                ).fetchone()
            else:
                row = conn.execute(
                    """
                    SELECT a.*, f.ZTITLE AS feedTitle
                    FROM ZARTICLE a LEFT JOIN ZFEED f ON f.ZFEEDURL = a.ZFEEDURL
                    WHERE a.ZLINK = ? LIMIT 1
                    """,
                    (url,),
                ).fetchone()

        if row is None:
            return {"error": "Article not found in offline cache; start ChromaRSS bridge for live extraction."}

        text = html_to_text(row["ZCONTENTHTML"] or row["ZSUMMARY"], max_length=24000, preserve_paragraphs=True)
        out: dict[str, Any] = {
            "profile": profile.get("name", "Personal"),
            "engine": "offline-sqlite",
            "uniqueKey": row["ZUNIQUEKEY"],
            "title": row["ZTITLE"],
            "url": row["ZLINK"],
            "contentText": text,
        }
        if row["ZAUTHOR"]:
            out["author"] = row["ZAUTHOR"]
        if row["feedTitle"]:
            out["feedTitle"] = row["feedTitle"]
        if row["ZPUBLISHEDAT"] is not None:
            out["publishedAt"] = apple_ts_to_iso(row["ZPUBLISHEDAT"])
        return out

    def list_bookmarks(self, args: dict[str, Any]) -> dict[str, Any]:
        profile, store = _resolve_store_path(args.get("profile"))
        if store is None:
            return {"error": "No local ChromaRSS SwiftData store found."}

        tag_filter = (args.get("tag") or "").strip().lower()
        snippets_only = bool(args.get("snippets_only"))
        query = (args.get("query") or "").strip().lower()
        limit = max(1, min(int(args.get("limit") or 50), 200))

        with self._connect(store) as conn:
            rows = conn.execute(
                """
                SELECT ZID, ZURL, ZTITLE, ZSOURCENAME, ZSNIPPETTEXT, ZNOTE, ZTAGSSTORAGE, ZCREATEDAT
                FROM ZBOOKMARKITEM
                ORDER BY COALESCE(ZCREATEDAT, 0) DESC
                """
            ).fetchall()

        matched: list[dict[str, Any]] = []
        for r in rows:
            raw_tags = decode_tags(r["ZTAGSSTORAGE"])
            snippet = (r["ZSNIPPETTEXT"] or "").strip()
            is_snippet = bool(snippet)
            if snippets_only and not is_snippet:
                continue
            if tag_filter and not any(t.lower() == tag_filter for t in raw_tags):
                continue
            if query:
                haystack = " ".join(
                    [
                        r["ZTITLE"] or "",
                        r["ZURL"] or "",
                        r["ZSOURCENAME"] or "",
                        snippet,
                        r["ZNOTE"] or "",
                        " ".join(raw_tags),
                    ]
                ).lower()
                if query not in haystack:
                    continue

            raw_id = r["ZID"]
            try:
                bookmark_id = str(uuid.UUID(bytes=bytes(raw_id))) if raw_id else ""
            except Exception:
                bookmark_id = ""

            item: dict[str, Any] = {
                "id": bookmark_id,
                "url": r["ZURL"],
                "title": r["ZTITLE"],
                "tags": raw_tags,
                "isSnippet": is_snippet,
                "createdAt": apple_ts_to_iso(r["ZCREATEDAT"]),
            }
            if r["ZSOURCENAME"]:
                item["sourceName"] = r["ZSOURCENAME"]
            if snippet:
                item["snippetText"] = snippet
            if r["ZNOTE"]:
                item["note"] = r["ZNOTE"]
            matched.append(item)
            if len(matched) >= limit:
                break

        return {
            "profile": profile.get("name", "Personal"),
            "profileId": profile.get("id", "default"),
            "count": len(matched),
            "bookmarks": matched,
            "mode": "offline-sqlite",
        }


class ChromaRSSMCPServer:
    def __init__(self, allow_bridge: bool = True) -> None:
        self.allow_bridge = allow_bridge
        self.offline = OfflineSQLiteReader()

    def _call_live_bridge(self, rpc_payload: dict[str, Any]) -> dict[str, Any] | None:
        if not self.allow_bridge:
            return None
        endpoint, token = discover_bridge_config()
        if not endpoint or not token:
            return None

        data = json.dumps(rpc_payload).encode("utf-8")
        req = urllib.request.Request(
            endpoint,
            data=data,
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {token}",
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=15.0) as resp:
                if resp.status == 202:
                    return {}
                raw = resp.read().decode("utf-8")
                return json.loads(raw)
        except (urllib.error.URLError, TimeoutError, ValueError, OSError):
            return None

    def handle_message(self, msg: dict[str, Any]) -> dict[str, Any] | None:
        req_id = msg.get("id")
        method = msg.get("method")
        if not isinstance(method, str):
            if req_id is None:
                return None
            return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32600, "message": "Invalid Request"}}

        params = msg.get("params") or {}
        if method in {"notifications/initialized", "notifications/cancelled"}:
            return None

        if method == "initialize":
            req_proto = (params.get("protocolVersion") or "").strip() or PROTOCOL_VERSION
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "protocolVersion": req_proto,
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {"name": "chromarss", "version": "1.0.0"},
                    "instructions": (
                        "Use ChromaRSS tools to read profiles, feeds, unread/starred articles, "
                        "article full text, bookmarks, and snippets, or save bookmarks and subscriptions."
                    ),
                },
            }

        if method == "ping":
            return {"jsonrpc": "2.0", "id": req_id, "result": {}}

        if method == "tools/list":
            return {"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOL_DEFINITIONS}}

        if method == "tools/call":
            name = params.get("name")
            arguments = params.get("arguments") or {}
            if not isinstance(name, str) or not name:
                return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32602, "message": "Missing tool name"}}

            # Try forwarding directly to the running ChromaRSS HTTP MCP bridge first.
            live_resp = self._call_live_bridge(
                {
                    "jsonrpc": "2.0",
                    "id": req_id if req_id is not None else 1,
                    "method": "tools/call",
                    "params": {"name": name, "arguments": arguments},
                }
            )
            if isinstance(live_resp, dict) and "result" in live_resp:
                return {"jsonrpc": "2.0", "id": req_id, "result": live_resp["result"]}

            payload = self._execute_offline(name, arguments)
            is_error = isinstance(payload, dict) and "error" in payload
            return {
                "jsonrpc": "2.0",
                "id": req_id,
                "result": {
                    "content": [{"type": "text", "text": json.dumps(payload, indent=2, ensure_ascii=False)}],
                    "structuredContent": payload,
                    "isError": is_error,
                },
            }

        if req_id is None:
            return None
        return {"jsonrpc": "2.0", "id": req_id, "error": {"code": -32601, "message": f"Method not found: {method}"}}

    def _execute_offline(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        if name == "list_profiles":
            return self.offline.list_profiles()
        if name == "list_feeds":
            return self.offline.list_feeds(arguments)
        if name == "get_articles":
            return self.offline.get_articles(arguments)
        if name == "get_article_content":
            return self.offline.get_article_content(arguments)
        if name == "list_bookmarks":
            return self.offline.list_bookmarks(arguments)
        if name in {"save_bookmark", "subscribe_feed", "mark_articles_read"}:
            return {
                "error": (
                    f"Tool '{name}' requires ChromaRSS to be running with Settings -> AI & MCP Integration -> "
                    "Local MCP & AI Bridge enabled."
                )
            }
        return {"error": f"Unknown tool: {name}"}


def run_stdio_loop() -> int:
    server = ChromaRSSMCPServer()
    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except json.JSONDecodeError as exc:
            resp = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": f"Parse error: {exc}"}}
            sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
            sys.stdout.flush()
            continue

        if isinstance(msg, dict):
            resp = server.handle_message(msg)
            if resp is not None:
                sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
                sys.stdout.flush()
    return 0


if __name__ == "__main__":
    raise SystemExit(run_stdio_loop())
