---
name: chromarss
description: Read, search, summarize, bookmark, and manage RSS/RSSHub feeds, unread articles, and highlighted snippets in ChromaRSS via MCP or OpenAPI.
---

# ChromaRSS Agent Skill

Use this skill whenever the user asks about their RSS feeds, unread or starred articles, RSSHub subscriptions, saved bookmarks, or highlighted text snippets stored in ChromaRSS.

## Available Capabilities

ChromaRSS exposes 8 tools over the `chromarss` MCP server (and matching `/api/*` OpenAPI endpoints):

- `list_profiles`: Check available profiles (Personal, Work, etc.) and active profile ID.
- `list_feeds`: List subscribed RSS/Atom/JSON and `rsshub://` feeds, unread counts, and folders.
- `get_articles`: Filter recent articles (`unread_only`, `starred_only`, `feed_url`, `query`, `limit`).
- `get_article_content`: Retrieve clean plain-text content for an `article_key` or `url` (`fetch_full: true` triggers live Defuddle reader extraction).
- `list_bookmarks`: Query saved bookmarks and highlighted snippets (`tag`, `snippets_only`, `query`).
- `save_bookmark`: Save a webpage or highlighted snippet with normalized tags and notes.
- `subscribe_feed`: Subscribe to a URL or `rsshub://` route inside an optional folder.
- `mark_articles_read`: Mark specific `article_keys` or an entire `feed_url` as read/unread.

## Core Workflows

### 1. Morning Briefing / Unread Digest
1. Call `list_profiles` only if the user mentions multiple workspaces or a non-default profile.
2. Call `get_articles(unread_only=True, limit=30)`.
3. Group highlights by topic or feed, citing article titles, feed names, and direct URLs.
4. For deep questions on 1–3 standout items, call `get_article_content(article_key=..., fetch_full=True)` instead of guessing from short summaries.
5. Only call `mark_articles_read` after confirming with the user (unless they explicitly asked to summarize and mark read).

### 2. Research Saved Bookmarks & Snippets
1. Call `list_bookmarks` with `tag`, `snippets_only`, or `query`.
2. Preserve exact snippet quotes (`snippetText`) separately from the user's personal `note` and tags when synthesizing insights.

### 3. Curate / Save Takeaways & Bookmarks
1. Call `save_bookmark(url=..., title=..., snippet=..., note=..., tags=[...])`.
2. Reuse existing lowercase tag conventions visible in `list_bookmarks` when possible.

### 4. Subscribe to Feeds & RSSHub Routes
1. When the user gives a site URL or RSSHub path (for example `rsshub://github/trending/daily`), call `subscribe_feed(url=..., folder=...)`.
2. If ChromaRSS is closed on macOS and returns an offline write error, instruct the user to open ChromaRSS and enable **Settings -> AI & MCP Integration -> Local MCP & AI Bridge**.
