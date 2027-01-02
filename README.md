<div align="center">

<img src="ChromaRSS/Assets.xcassets/AppIcon.appiconset/AppIcon-128.png" width="96" height="96" alt="ChromaRSS Icon" />

# ChromaRSS

**The native iOS & macOS RSS reader with real Chrome Extensions, built-in MCP for AI agents, and zero cloud lock-in.**

[![iOS 18.4+](https://img.shields.io/badge/iOS-18.4%2B-000000?logo=apple)](https://developer.apple.com)
[![macOS 15.4+](https://img.shields.io/badge/macOS-15.4%2B-000000?logo=apple)](https://developer.apple.com)
[![Swift 6](https://img.shields.io/badge/Swift-6.0-F05138?logo=swift&logoColor=white)](https://swift.org)
[![WKWebExtension](https://img.shields.io/badge/Extensions-WKWebExtension%20MV2%2FMV3-4285F4?logo=googlechrome&logoColor=white)](#features)
[![MCP + OpenAPI 3.1](https://img.shields.io/badge/AI-MCP%20%2B%20OpenAPI%203.1-10A37F)](#connect-your-ai-agent)
[![Local-First](https://img.shields.io/badge/Privacy-Local--First-22C55E)](#features)

[Demo](#-demo) · [Why ChromaRSS](#-why-chromarss) · [Features](#-features) · [AI & MCP](#-connect-your-ai-agent) · [Quick Start](#-quick-start)

</div>

---

## Demo

<div align="center">
<table>
  <tr>
    <th align="center">Product Tour (Stream → Reader → Bookmarks → Heatmap → MCP)</th>
    <th align="center">Live Chrome Extension (Inline Bilingual ZH ⇄ EN)</th>
  </tr>
  <tr>
    <td align="center"><img src="https://raw.githubusercontent.com/Kitatine/ChromaRSS/docs/pr-screenshots/readme-tour.gif" width="290" alt="ChromaRSS Tour GIF" /></td>
    <td align="center"><img src="https://raw.githubusercontent.com/Kitatine/ChromaRSS/docs/pr-screenshots/readme-bilingual-demo.gif" width="290" alt="ChromaRSS Bilingual Extension GIF" /></td>
  </tr>
</table>

<img src="docs/screenshots/05-inoreader-workspace.png" width="92%" alt="ChromaRSS macOS & iPad 3-Column Workspace" />
</div>

---

## Why ChromaRSS?

Desktop Chrome extensions don't run on iOS, and most modern readers lock you into a subscription cloud. **ChromaRSS** pairs a fast, native SwiftUI + SwiftData RSS engine with WebKit's new **`WKWebExtensionController`** — so your favorite extensions (like **Immersive Translate**), your AI agents, and your data all live together on-device.

| Capability | ChromaRSS | Traditional iOS RSS | Web / Electron Readers |
|---|:---:|:---:|:---:|
| Native SwiftUI / SwiftData speed | **Yes** | Yes | No |
| **Real Chrome Extensions on iOS** (`.crx`/`.zip`, MV2/MV3) | **Yes** | No | No |
| **Built-in local MCP + OpenAPI 3.1** for AI agents | **Yes** | No | Rarely |
| Cross-source dedup, `commentsURL` & native RSS auto-discovery | **Yes** | Partial | Partial |
| `rsshub://` with automatic public mirror failover | **Yes** | No | Partial |
| Local-first + bounded iCloud Drive backups (zero account) | **Yes** | Cloud sync | Account required |

---

## Features

- **Real Chrome Extensions on iOS & macOS (`WKWebExtensionController`)** — One-tap install **Immersive Translate** (with GitHub Releases fallback), or load any Chrome Web Store URL, `.crx`, or `.zip` (pure-Swift CRX2/CRX3 + ZIP extractor with Zip-Slip protection). Ships with a built-in **`bilingual-helper` v2.0** extension for instant ZH ⇄ EN inline translation.
- **Immersive Reader & Authenticated Full Text** — Bundled **Defuddle** high-fidelity extractor, sign-in-once persistent `WKWebsiteDataStore` sessions for member/paywalled sites, 12-hour scroll & feed resume (`~86 KB` worst-case RAM), and native `Save Snippet` in the selection edit menu.
- **High-Signal Stream & Fast Triage** — Strips tracking params (`utm_*`, `ref`, etc.), folds cross-source duplicates while preserving source provenance and `commentsURL` discussion badges, auto-converts proxy URLs to official native RSS/Atom, supports `rsshub://` with public mirror failover, and offers **one-tap `Read All`** with a 4-second undo window in Stream.
- **AI-Ready Local MCP + OpenAPI 3.1 Bridge** — Exposes 8 tools (`list_profiles`, `list_feeds`, `get_articles`, `get_article_content`, `list_bookmarks`, `save_bookmark`, `subscribe_feed`, `mark_articles_read`) over `127.0.0.1:41937` with Bearer auth, plus a zero-dependency Python `stdio` server and cross-platform Agent Skill.
- **Bookmarks, Selection Snippets & Reading Heatmap** — Bookmark a page or select up to 20,000 characters and choose **Save Snippet** to keep just the selection. Add tags and a note, then open **Bookmarks** in the sidebar to filter pages and snippets by one or more tags. The reading heatmap tracks current and longest streaks by default. Bulk **Mark All Read** leaves it unchanged.
- **Multi-Profile Workspaces & Bounded Storage Hygiene** — Isolated profiles (with **Editor's Pick** onboarding, custom avatars, drag-to-reorder groups, and shared extensions), adaptive **iPhone Duo** layout, rolling **≤ 5 snapshots / ≤ 5 MB** local & optional iCloud Drive auto-backups, and automatic cache/HTML retention caps so app storage never balloons.

---

## Connect Your AI Agent

Enable **Settings → AI & MCP Integration** inside ChromaRSS, then wire up Claude Desktop, Claude Code, Gemini CLI, or ChatGPT Actions using the bundled zero-dependency server ([`mcp/chromarss_mcp.py`](mcp/chromarss_mcp.py)) and skill ([`skills/chromarss/SKILL.md`](skills/chromarss/SKILL.md)):

```json
{
  "mcpServers": {
    "chromarss": {
      "command": "python3",
      "args": ["/path/to/ChromaRSS/mcp/chromarss_mcp.py"]
    }
  }
}
```

> Works live against the in-app HTTP bridge when ChromaRSS is open, and falls back to read-only SwiftData SQLite access on macOS when closed. See [`mcp/README.md`](mcp/README.md) for OpenAPI 3.1 / Custom GPT Actions setup.

---

## Quick Start

**Requirements:** Xcode 16.3+ · iOS 18.4+ or macOS 15.4+

```bash
git clone https://github.com/Kitatine/ChromaRSS.git
cd ChromaRSS
open ChromaRSS.xcodeproj
```

1. Create a gitignored `ChromaRSS/LocalSigning.xcconfig` with your Apple Team ID (optional — keeps `project.pbxproj` clean):
   ```xcconfig
   DEVELOPMENT_TEAM = YOUR_TEAM_ID
   ```
2. Select the **ChromaRSS** target, pick your iPhone/iPad (iOS 18.4+) or Mac, and press **Run (`Cmd+R`)**.

On iPhone, swipe right from the left edge of **Stream** to open the sidebar. Expand a group and swipe either way on a feed to reveal its actions.

Try the first-run guide or open **Settings → Replay Quick Guide** to practice reading, translating, saving selections, and using the sidebar. Practice bookmarks and tags disappear when you exit. You can also open the [iPhone 15 interactive preview](docs/iphone15.html) locally in a browser. It includes sample translations and mobile page previews.

See the [onboarding design principles](docs/design-principles.md) for the interaction decisions behind the guide.

<details>
<summary><b>Architecture & Tests</b></summary>

```text
ChromaRSS/
├── Packages/ChromaRSSCore/       # Pure-Swift package: RSS/Atom/JSON parser, OPML, discovery, dedup, backup/storage codecs, heatmap, CRX/ZIP unpacker
├── ChromaRSS/
│   ├── App/                      # Entry point, RootTabView, DrawerOverlayHost
│   ├── Design/                   # Liquid Glass / Frosted / Solid tokens & Canvas background
│   ├── Models/                   # Unified SwiftData models (Feed, Article, BookmarkItem) + AppSettings
│   ├── Services/                 # ProfileManager, FeedSyncService, ExtensionManager, LocalReaderServer, LocalMCPServer, Backup & Storage maintenance
│   ├── Views/                    # Stream, Bookmarks, Library, NativeArticleReaderView, InoreaderDrawerView, Settings, Heatmap
│   └── BundledExtensions/        # Built-in MV3 bilingual-helper v2.0.0
├── mcp/                          # Zero-dependency Python stdio MCP server + tests
├── skills/chromarss/             # Cross-platform Agent Skill
└── scripts/generate_xcodeproj.py # Deterministic Xcode project generator
```

```bash
# Run pure-Swift core unit tests (80 tests)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/ChromaRSSCore

# Run Python MCP server tests
python3 -m unittest mcp/test_chromarss_mcp.py -v

# Verify the embedded presets, stories, and bilingual helper against the app
python3 scripts/sync_iphone_preview.py --check

# Exercise the interactive preview with Node 22, playwright-core, and Chrome
node --test scripts/test_reading_guide.cjs

# Regenerate ChromaRSS.xcodeproj after adding/removing Swift files
python3 scripts/generate_xcodeproj.py
```

</details>

<details>
<summary><b>Full Screenshot Gallery</b></summary>

| Isolated Stream & Groups | Live Immersive Translate | Chrome Plugin Studio |
| :---: | :---: | :---: |
| ![Stream](docs/screenshots/01-feeds.png) | ![Extension Browser](docs/screenshots/02-extension-browser.png) | ![Plugins](docs/screenshots/03-extension-manager.png) |

| Library Bento & Management | Multi-Profile & Avatars | Glass Style Studio & Settings |
| :---: | :---: | :---: |
| ![Library](docs/screenshots/04-library-bento.png) | ![Profiles](docs/screenshots/06-profiles-avatars.png) | ![Settings](docs/screenshots/07-settings-glass.png) |

</details>
