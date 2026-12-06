# ChromaRSS

A native **iOS 18.4+ & macOS 15.4+** RSS/Atom/JSON Feed subscriber with a built-in **`WKWebView` + `WKWebExtensionController`** in-app browser — so you can install and run real Chrome extensions (`.crx` / `.zip` Manifest V2 & V3, including **Immersive Translate**) directly on every article without leaving the app.

![ChromaRSS Mobile Showcase](docs/screenshots/showcase.png)

![ChromaRSS Inoreader 3-Column Workspace](docs/screenshots/05-inoreader-workspace.png)

## Why ChromaRSS?

On iOS, standalone Google Chrome does not support desktop Chrome extensions, and `SFSafariViewController` does not expose Safari Web Extensions inside third-party apps. Starting in **iOS 18.4** (and macOS 15.4), Apple's WebKit added native `WKWebExtension` / `WKWebExtensionController` APIs. ChromaRSS pairs a local SwiftData RSS reader with an embedded multi-tab browser wired directly to `WKWebExtensionController`.

## Features

- **Multi-Profile Workspaces & Custom Avatars**
  - Create **blank Profiles** (0 feeds, 0 folders — no forced starter feeds) or switch between completely isolated reading workspaces
  - Backed by separate per-profile SwiftData SQLite stores so feeds, folders, read states, and the same RSS URL stay 100% isolated across Profiles
  - Customize each Profile with a **custom photo from Photos or Files** (auto-cropped square avatar), SF Symbol icon, and Accent color
  - Installed **Chrome extensions stay shared across all Profiles**, keeping your Immersive Translate setup and login intact everywhere
- **Feed Groups / Folders & Direct Management**
  - Filter both Stream and Library views by individual **Group / Folder** (`Tech`, `Foreign Language`, or custom groups) without mixing feeds
  - Create/edit groups (`ManageGroupSheet`), move feeds across groups, and unsubscribe/delete feeds directly from `⋯` menus, Edit mode, or swipe actions
- **Glass UI & Reading Style Studio**
  - Switch live between **Liquid Glass**, **Frosted Glass**, and **Classic Solid** card materials with 5 Accent Tints (`Indigo`, `Ocean`, `Emerald`, `Coral`, `Plum`), Light/Sepia/Dark/System themes, and Magazine / Cards / Compact layouts
- **Local RSS, Atom, & JSON Feed Engine (`ChromaRSSCore`)**
  - Parses RSS 2.0, RSS 1.0 (RDF), Atom 1.0, and JSON Feed 1.1
  - Automatic feed discovery from website URLs (`<link rel="alternate">` + common feed endpoints)
  - OPML 2.0 import & export per Profile
  - Starter feed presets (including Japanese & French feeds for testing translation plugins)
- **In-App Chrome-Extension Browser (`WKWebExtensionController`)**
  - **One-Tap Install Immersive Translate** from Chrome Web Store with automatic **GitHub Releases `.zip` fallback**, HTTP/3 QUIC retry hardening, and MV3 `background.service_worker` → iOS Event Page normalization
  - Install any Chrome extension from a **Chrome Web Store URL / Extension ID**, a **direct `.crx`/`.zip` URL**, or **Files (`.zip` / `.crx`)**
  - Pure-Swift **CRX2/CRX3 unwrapper** + **Deflate/Stored ZIP extractor** with Zip-Slip path traversal protection
  - Persistent `chrome.storage` across launches via stable `WKWebExtensionContext.uniqueIdentifier`
  - Multi-tab support, compact bottom toolbar (`Popup` + `Translate` triggers), popup sheets, and extension options/login pages (`webkit-extension://`)
- **Built-in Starter Extension (`Bilingual Reader Helper`)**
  - Ships bundled inside `ChromaRSS.app` as a ready-to-test MV3 extension with a floating `文A` button, paragraph bilingual callouts, popup UI, and `chrome.storage.local` persistence

## Installing Immersive Translate

1. Open the **Plugins** tab in ChromaRSS and tap **One-Tap Install Immersive Translate** (or `+` to install any `.crx` / `.zip` Chrome extension).
2. ChromaRSS automatically downloads, normalizes MV3 background scripts for iOS `WKWebExtension`, and grants website permissions so translation activates immediately (with automatic GitHub Releases fallback if Chrome Web Store is unreachable).
3. Open any foreign-language article — it launches directly inside the extension browser with Immersive Translate's floating widget, native **Popup**, and **Translate** button ready in the bottom toolbar.

## Architecture

```text
ChromaRSS/
├── Packages/ChromaRSSCore/       # Pure-Swift package (RSS/Atom/JSON parser, OPML, discovery, CRX2/3 + ZIP unpacker)
├── ChromaRSS/
│   ├── App/                      # App entry point, RootTabView, screenshot harness
│   ├── Design/                   # Liquid Glass, Frosted Glass, Classic Solid tokens & Canvas orbs
│   ├── Models/                   # SwiftData Feed & Article models + AppSettings
│   ├── Services/                 # ProfileManager, FeedSyncService, ExtensionManager (WKWebExtensionControllerDelegate), BrowserSession
│   ├── Views/                    # Stream, Library Bento, Manage Profiles/Groups sheets, Extension Browser/Manager, Settings
│   └── BundledExtensions/        # Built-in MV3 Bilingual Reader Helper extension
└── scripts/generate_xcodeproj.py # Deterministic Xcode project generator
```

## Building & Running

### Requirements
- Xcode 16.3+ (iOS 18.4 SDK / macOS 15.4 SDK)
- An iPhone or iPad running **iOS 18.4+** (or an iOS 18.4+ Simulator runtime, or macOS 15.4+)

### Steps
1. Open `ChromaRSS.xcodeproj` in Xcode.
2. Select the **ChromaRSS** target → **Signing & Capabilities** → choose your Apple ID Development Team (for running on your iPhone/iPad).
3. Select your iPhone/iPad (iOS 18.4+) or Mac and press **Run (`Cmd+R`)**.

### Regenerating `.xcodeproj` & Running Core Unit Tests
```bash
# Run pure-Swift unit tests
cd Packages/ChromaRSSCore
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test

# Regenerate ChromaRSS.xcodeproj after adding/removing Swift files
python3 scripts/generate_xcodeproj.py
```

## Screenshots

| Isolated Profile Stream & Groups | Live Immersive Translate (`v1.36.1`) | Chrome Plugin Studio |
| :---: | :---: | :---: |
| ![Stream](docs/screenshots/01-feeds.png) | ![Extension Browser](docs/screenshots/02-extension-browser.png) | ![Plugins](docs/screenshots/03-extension-manager.png) |

| Library Bento & Feed Management | Multi-Profile & Custom Avatars | Glass Style Studio & Settings |
| :---: | :---: | :---: |
| ![Library](docs/screenshots/04-library-bento.png) | ![Profiles](docs/screenshots/06-profiles-avatars.png) | ![Settings](docs/screenshots/07-settings-glass.png) |
