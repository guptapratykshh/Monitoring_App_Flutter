# RevRag Monitoring Demo — Capabilities

A Flutter demo app that showcases **silent, non-intrusive monitoring** of user activity using the `embed_flutter` SDK.

---

## Core Capabilities

### 1. Silent Widget Tree Logging
- Recursively walks the entire Flutter widget tree on every screen.
- Captures widget type, `Text` content, and live `TextField` values.
- Logs the full tree to the debug console without any UI disruption.
- Triggered on: screen entry, heartbeat, scroll events, and user interactions.

### 2. Silent Screenshot Capture
- Captures screenshots in the background using the `screenshot` package.
- Saves PNG snapshots to the app's local documents directory.
- Does not interrupt or alter the user's experience at any point.
- Falls back gracefully on web (no-op) and when capture is disabled.

### 3. Burst-Safe Capture Queue
- Incoming capture requests are queued to prevent overlapping operations.
- A 120 ms burst delay smooths rapid back-to-back triggers (e.g. fast typing).
- Ensures sequential, non-concurrent screenshot execution at all times.

### 4. Heartbeat Monitoring
- Each screen fires a recurring snapshot every **8 seconds** while it is visible.
- Heartbeat captures include widget tree + screenshot, labelled `reason: heartbeat`.
- Timer is automatically cancelled when the screen is disposed.

### 5. Scroll Activity Tracking
- `NotificationListener` intercepts `ScrollUpdate`, `Overscroll`, and `UserScroll` events.
- Each scroll event triggers a debounced activity snapshot on the active screen.

### 6. RevRag Embed SDK Integration
- `embedInitialize` — initialises the SDK with an API key and flow name on app start.
- `embedEvent(USER_DATA)` — sends user identity and metadata after the first frame.
- `embedEvent(WIDGET_TREE_SNAPSHOT)` — sends tree + screenshot path to the RevRag backend on every snapshot.
- `EmbedNavigatorObserver` — tracks route changes automatically via the Navigator.
- `EmbedWidget` — wraps the entire app to enable the floating embed UI overlay.

### 7. Environment-Driven Configuration
- `REVRAG_EMBED_API_KEY` — injects the API key at build time (defaults to a test key).
- `REVRAG_DEMO_START_ROUTE` — overrides the initial route (defaults to `/welcome`).
- `REVRAG_DEMO_AUTOFILL` — auto-fills all form fields for automated demo runs.

### 8. Debug Status Overlay
- Visible only in `kDebugMode`.
- Shows the latest snapshot path, screen name, reason, timestamp, and total count.
- Includes a one-tap "Copy path" button that writes the path to the clipboard.

---

## Screens

| Route | Screen | Monitored Events |
|---|---|---|
| `/welcome` | Welcome Screen | Screen entry, heartbeat, button taps |
| `/form` | Registration Form | Screen entry, heartbeat, every keystroke, checkbox toggle, submit |
| `/banner` | Rich Content Banner | Screen entry, heartbeat, scroll events |
| `/checkout` | Payment & Checkout | Screen entry, heartbeat, every keystroke, coupon apply, pay button |

---

## Packages Used

| Package | Purpose |
|---|---|
| `provider` | App-wide state management (`StructureProvider`) |
| `screenshot` | Silent in-app screenshot capture |
| `path_provider` | Resolves the local documents directory for saving snapshots |
| `path` | Cross-platform file path construction |
| `embed_flutter` | RevRag SDK — events, navigator observer, embed widget |

---

## Data Flow

```
User Action / Timer
      │
      ▼
StructureProvider.requestActivitySnapshot()
      │
      ▼
Capture Queue  ──► 120ms burst delay
      │
      ▼
captureTreeAndScreenshot()
   ├── logWidgetTree()        → debug console
   ├── captureScreenSilently() → local PNG file
   └── embedEvent(WIDGET_TREE_SNAPSHOT) → RevRag backend
```
