# ChromaRSS AI, MCP & OpenAPI Integration

ChromaRSS includes a local-first **MCP (Model Context Protocol) + OpenAPI 3.1** bridge so AI assistants (**Claude**, **Gemini CLI / Antigravity**, and **ChatGPT**) can read your feeds, unread/starred articles, full extracted article text, bookmarks, and highlighted snippets, as well as save new bookmarks, subscribe to feeds/RSSHub routes, and mark articles read.

---

## 1. Enable the Bridge Inside ChromaRSS

1. Open **ChromaRSS** on macOS or iOS/Simulator.
2. Go to **Settings -> AI & MCP Integration**.
3. Ensure **Local MCP & AI Bridge** is enabled (enabled by default on macOS; bound to `127.0.0.1:41937`).
4. Use **Copy Token**, **Copy Claude / Gemini MCP JSON**, or **Copy ChatGPT OpenAPI URL**.

When running, ChromaRSS writes connection metadata (with `0600` permissions) to:

```text
~/Library/Application Support/ChromaRSS/mcp-bridge.json
```

---

## 2. Claude Desktop / Claude Code

Add ChromaRSS to `~/.claude.json` (Claude Code) or `~/Library/Application Support/Claude/claude_desktop_config.json` (Claude Desktop):

```json
{
  "mcpServers": {
    "chromarss": {
      "command": "python3",
      "args": ["/ABS/PATH/TO/ChromaRSS/mcp/chromarss_mcp.py"]
    }
  }
}
```

Or via Claude Code CLI:

```bash
claude mcp add chromarss -- python3 /ABS/PATH/TO/ChromaRSS/mcp/chromarss_mcp.py
```

`chromarss_mcp.py` uses **zero third-party Python dependencies** (`>= 3.9` stdlib only). When ChromaRSS is open it forwards requests to the live HTTP bridge (supporting full Defuddle extraction and all write actions); when ChromaRSS is closed on macOS it automatically falls back to read-only SQLite access.

---

## 3. Gemini CLI / Antigravity

Add to `~/.gemini/settings.json` or `~/.gemini/antigravity/mcp_config.json`:

### Option A — Stdio Bridge (Recommended on macOS, includes offline fallback)

```json
{
  "mcpServers": {
    "chromarss": {
      "command": "python3",
      "args": ["/ABS/PATH/TO/ChromaRSS/mcp/chromarss_mcp.py"]
    }
  }
}
```

### Option B — Direct Streamable HTTP (`2025-03-26`)

```json
{
  "mcpServers": {
    "chromarss-http": {
      "url": "http://127.0.0.1:41937/mcp",
      "headers": {
        "Authorization": "Bearer YOUR_MCP_TOKEN"
      }
    }
  }
}
```

---

## 4. ChatGPT (Custom GPT Actions / Developer Tools)

ChromaRSS serves a live **OpenAPI 3.1** specification at:

```text
http://127.0.0.1:41937/openapi.json
```

For cloud ChatGPT Custom GPT Actions:

1. Expose your local bridge securely via HTTPS tunnel (for example, `cloudflared tunnel --url http://127.0.0.1:41937` or Tailscale Funnel).
2. Import `<tunnel-url>/openapi.json` into **Create GPT -> Actions -> Import from URL**.
3. Set **Authentication -> API Key -> Bearer**, paste your **Bearer Token** from ChromaRSS Settings.

---

## 5. Available Tools

| Tool | Read / Write | Description |
| --- | --- | --- |
| `list_profiles` | Read | List profiles, active profile, folder ordering, feed counts |
| `list_feeds` | Read | List subscribed RSS/RSSHub feeds with unread counts |
| `get_articles` | Read | Filter unread/starred/keyword articles across feeds |
| `get_article_content` | Read | Full plain-text content (runs Defuddle reader when live) |
| `list_bookmarks` | Read | Search saved bookmarks & highlighted snippets by tag/keyword |
| `save_bookmark` | Write | Save URL bookmark or snippet with tags & notes |
| `subscribe_feed` | Write | Subscribe to RSS/Atom/JSON URL or `rsshub://` route |
| `mark_articles_read` | Write | Mark article keys or an entire feed read/unread |

---

## 6. Install the Agent Skill

Copy `skills/chromarss` (or `.agents/skills/chromarss`) into your agent's global skills folder (`~/.claude/skills/chromarss` or `~/.gemini/skills/chromarss`) so the assistant knows when and how to combine these tools for morning briefings, snippet curation, and RSSHub subscriptions.
