# RevRag Embedded Monitoring Integration

## Scope

This document is a complete technical record of what has been integrated across:

- `revrag_monitoring` (Flutter demo app)
- `embed-flutter` (SDK)
- `revrag-core` (backend APIs + persistence)
- `revrag-ui` (platform route management UI)

It covers architecture, runtime behavior, route discovery, snapshot/screenshot pipeline, offline resiliency, manager route selection, allowlist visibility control, and verification performed.

---

## Executive Summary

The system now supports all core requirements for embedded monitoring in a dynamic, client-like integration model:

1. Extract meaningful UI component structure from Flutter widget tree.
2. Capture snapshots/screenshots with debounce and per-screen coalescing.
3. Respect platform enable/disable flags; queue locally when offline and retry latest payloads.
4. Discover routes dynamically from app runtime and publish to backend.
5. Expose APIs to fetch discovered and manual route catalogs.
6. List fetched routes in platform UI.
7. Update included (manager-selected) routes via workspace APIs.
8. Fetch included routes in SDK.
9. Show embed widget only on manager-selected routes (platform allowlist mode).

Additionally, the demo now includes more complex navigation patterns:

- multi-step flows
- drawer-based navigation
- bottom-tab shell navigation

These routes are discovered and prefetched/captured while staying on the welcome screen.

---

## Cross-Repo Architecture

## 1) Flutter Demo App (`revrag_monitoring`)

Primary responsibilities:

- Host app routes/screens
- Trigger semantic snapshot capture and screenshots
- Offstage prefetch of route components at startup
- Send user metadata events
- Simulate network conditions for testing queue behavior

Key files:

- `revrag_monitoring/lib/main.dart`
- `revrag_monitoring/lib/screen_capture_service.dart`
- tests under `revrag_monitoring/test/`

## 2) SDK (`embed-flutter`)

Primary responsibilities:

- Runtime route discovery from `MaterialApp`/`CupertinoApp`
- Route tracking from navigator events
- Debounced queueing and retry of widget-tree snapshots
- Platform allowlist fetch and route-based embed visibility

Key files:

- `embed-flutter/lib/src/discovery/material_app_route_discovery.dart`
- `embed-flutter/lib/src/managers/embed_route_manager.dart`
- `embed-flutter/lib/src/helpers/event_helper.dart`
- `embed-flutter/lib/src/embed.dart`
- `embed-flutter/lib/src/services/api_service.dart`

## 3) Backend (`revrag-core`)

Primary responsibilities:

- Persist route catalogs (discovered + manual)
- Workspace and by-agent route catalog APIs
- Update/merge/replace/clear manual catalogs

Key file:

- `revrag-core/app/modules/call/embedded_agent/routes/embedded_agent_routes.py`

## 4) Platform UI (`revrag-ui`)

Primary responsibilities:

- Fetch discovered/manual route catalogs
- Let managers save/remove/replace/clear included routes
- Present fetched route options and manual allowlist

Key files:

- `revrag-ui/src/hooks/service/agents/api/route-catalog.api.ts`
- `revrag-ui/src/components/templates/DeveloperRoutes.template.tsx`

---

## Runtime Data Flow

```text
Flutter app starts
  -> embedInitialize(flow, api key, base url)
  -> EmbedWidget mounts
  -> SDK discovers named routes from app shell
  -> SDK publishes discovered route catalog to backend

First visible screen capture (welcome)
  -> semantic JSON + screenshot
  -> debounced/queued widget_tree_snapshot event

Offstage prefetch (while staying on welcome)
  -> builds route widgets invisibly in overlay
  -> captures semantic JSON per route
  -> schedules screenshot + upload event

If network offline / upload fails
  -> payload remains in local queue (per screen key)
  -> retry timer / flush sends when online/live

Platform manager saves included routes
  -> manual route catalog updated via workspace API

SDK in allowlist mode
  -> fetchManagerIncludedRoutes(...)
  -> enable embed only on selected routes
```

---

## Detailed Feature Implementation

## A) Component Extraction (semantic tree)

Implemented in:

- `screen_capture_service.dart` via `buildSemanticScreenSnapshot(...)`

What is extracted:

- screen title
- buttons (labels, kind, enabled state)
- fields (labels, values, secure/redacted handling)
- checkboxes
- list-like content
- general texts

Result:

- JSON written per screen to app documents directory:
  - `.../Documents/screenstructure/<SCREEN>.json`

## B) Screenshot + Event Debounce + Coalescing

Key behavior:

- Screenshot capture remains event-based.
- Upload payload queue is debounced and coalesced by key:
  - key = `flow + screen`
- This ensures latest payload per screen supersedes previous pending one.

Implemented in:

- `embed-flutter/lib/src/helpers/event_helper.dart`
  - `widgetTreeSnapshotDebounceDuration`
  - `_widgetTreeSnapshotKey(screen, flow)`
  - queue + retry loop

Result:

- Avoids uploading every raw capture burst to backend.
- Maintains latest route/screen context.

## C) Platform Enable/Disable + Offline Queue

Enable/disable controls:

- `widget_tree_snapshot_enabled` (primary)
- `screen_capture_enabled` (legacy compatibility)

Offline handling:

- snapshot queue persisted locally
- retry timer flushes queued payloads when conditions recover
- explicit flush available (`flushWidgetTreeSnapshotQueue`)

Implemented in:

- `embed-flutter/lib/src/embed.dart`
- `embed-flutter/lib/src/helpers/event_helper.dart`

Demo verification helper:

- `_SnapshotNetworkDebugController` in `main.dart` can simulate online/offline.

## D) Dynamic Route Discovery

Implemented in SDK (no manual route registration required for standard route tables):

- scans `MaterialApp.routes` / `CupertinoApp.routes`
- includes `initialRoute`
- continues route discovery through navigator observer events

Implemented in:

- `embed-flutter/lib/src/discovery/material_app_route_discovery.dart`
- `embed-flutter/lib/src/embed.dart` (scan scheduling)
- `embed-flutter/lib/src/observers/embed_navigator_observer.dart`

## E) Route Catalog Persistence + APIs

Backend APIs implemented:

- `GET /embedded-agent/route-catalog/by-agent`
- `GET /embedded-agent/route-catalog/workspace`
- `POST /embedded-agent/route-catalog/workspace`
- `PUT /embedded-agent/route-catalog/workspace`
- `GET /embedded-agent/route-catalog/{app_user_id}`

Supports `catalog_kind`:

- `discovered`
- `manual`

Implemented in:

- `revrag-core/.../embedded_agent_routes.py`

## F) Platform UI Listing + Manager Route Selection

UI supports:

- list discovered routes
- list manual routes
- save single route
- save all fetched routes
- replace route set
- remove route
- clear all manual routes

Implemented in:

- `route-catalog.api.ts`
- `DeveloperRoutes.template.tsx`

## G) SDK Manager-Included Route Fetch + Allowlist Visibility

SDK fetches manual included routes:

- `fetchManagerIncludedRoutes(...)`

Embed visibility decision:

- with allowlist mode enabled (`usePlatformRouteAllowlist`), route manager enables widget only on included routes

Implemented in:

- `embed.dart` (`_applyPlatformRouteAllowlist`, `_shouldShowOnCurrentRoute`)
- `api_service.dart` (manager route fetch)

---

## Demo App Evolution (Client-Like Integration Mode)

Previous approach used external route metadata asset (`monitoring_routes_config.json`).

Current approach:

- no required route asset before startup
- runtime-first behavior aligned to client integrations
- route paths and mapping are in app route declarations
- labels are generated from paths where needed

This better represents real client onboarding:

- basic setup works without pre-provided route catalog file
- platform enriches behavior via discovered/manual catalogs

---

## Complex Navigation Added for Coverage

To stress real-world route discovery/capture, additional screens were integrated:

- analytics dashboard
- settings automation
- incident timeline
- drawer shell screen
- bottom tabs shell screen (with tab-specific capture labels)

This validates discovery and capture beyond simple push-only flows.

---

## Offstage Prefetch Design

Goal:

- stay on welcome screen
- still capture connected route components immediately

How:

- insert `OverlayEntry` with `Offstage(offstage: true)`
- build target route widget subtree invisibly
- run semantic snapshot capture on built subtree
- remove overlay entry

Result:

- user remains on welcome
- JSON/screenshots for other routes are generated at startup

Known caveats:

- routes requiring runtime-only arguments/context may produce partial capture unless context is provided

---

## Verification Performed

## Automated

- `flutter test` suite in `revrag_monitoring` passes after changes.
- route coverage checks include drawer and tabs routes.

## Runtime / Manual (performed repeatedly)

- fresh reset of generated artifacts
- launch app and remain on welcome
- verify logs show:
  - discovered route count
  - offstage JSON captures for connected screens
  - route catalog publish success
- verify files created in:
  - `.../Documents/screenstructure/*.json`
  - `.../Documents/ss/*.png`

Observed route discovery count in latest runs:

- `10` named routes (including drawer/tabs routes)

Observed generated JSON examples:

- `WELCOME_SCREEN.json`
- `FORM_SCREEN.json`
- `BANNER_SCREEN.json`
- `CHECKOUT_SCREEN.json`
- `FORM_SUBMIT_SUCCESS_SCREEN.json`
- `ANALYTICS_SCREEN.json`
- `SETTINGS_SCREEN.json`
- `TIMELINE_SCREEN.json`
- `DRAWER_SHELL_SCREEN.json`
- `TABS_SHELL_SCREEN*.json`

---

## Requirement Traceability Matrix

| Requirement | Status | Where Implemented |
|---|---|---|
| Fetch component structure | Done | `screen_capture_service.dart` |
| Snapshot + debounce/coalesce | Done | `event_helper.dart` queue/debounce |
| Platform enable/disable | Done | `embed.dart` config flags |
| Offline local queue + retry | Done | `event_helper.dart` persistent queue |
| Fetch app routes dynamically | Done | `material_app_route_discovery.dart` + observer |
| Store discovered routes in DB | Done | backend route catalog services/APIs |
| API list routes | Done | `embedded_agent_routes.py` |
| API update included routes | Done | `POST/PUT /route-catalog/workspace` |
| Fetch manager included routes | Done | `api_service.dart` `fetchManagerIncludedRoutes` |
| Show widget only on selected routes | Done | `embed.dart` allowlist flow |

---

## Operational Notes

- For new client integrations, mandatory pre-shared route JSON is no longer required for baseline behavior.
- Route discovery quality depends on named routes and navigator metadata.
- Allowlist behavior depends on valid manual catalog rows in backend and `usePlatformRouteAllowlist` mode.
- Snapshot upload behavior can be tested locally with offline simulation and queue flush controls.

---

## Future Hardening (Optional)

- Add E2E test covering manual allowlist visibility assertions route-by-route.
- Add SDK telemetry counters for queue depth, drop/coalesce count, retry attempts.
- Add health endpoint/observability dashboard for route-catalog freshness.
- Support richer dynamic-route extraction patterns for `onGenerateRoute` heavy apps.

