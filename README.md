<h1><img src="Branding/logo.svg" alt="FeedBar" width="360"></h1>

A small native macOS menu bar reader for RSS 2.0, RSS 1.0 (RDF), Atom and JSON Feed, with WidgetKit
widgets for the desktop and Notification Center.

- **Menu bar app** (no Dock icon): latest headlines, unread state, feed management, polite polling.
  Add a feed by its address or by a website's address, and import or export OPML subscription lists.
- **Widgets** in four sizes: headlines for all feeds or one feed, with Refresh, paging and Mark All
  Read buttons. Clicking a headline opens it in your browser and marks it read.
- **Site icons** next to feed names, in the app and in widgets.

Requires macOS 14 or later. No third-party dependencies.

## Setup

```sh
brew install xcodegen                                      # if missing
cp Config/Local.xcconfig.example Config/Local.xcconfig     # if missing
```

Edit `Config/Local.xcconfig`:

```
DEVELOPMENT_TEAM = ABCDE12345     # your Apple Developer team ID
BUNDLE_ID_PREFIX = com.yourname   # app = com.yourname.feedbar, widget = com.yourname.feedbar.widget
```

The App Group shared by the app and the widget is `$(TeamIdentifierPrefix)$(BUNDLE_ID_PREFIX).feedbar`
(for example `ABCDE12345.com.yourname.feedbar`). It needs a real `DEVELOPMENT_TEAM` to work at run time.

Then generate the project (re-run after changing `project.yml` or the xcconfig) and open it:

```sh
xcodegen generate
open FeedBar.xcodeproj
```

`FeedBar.xcodeproj` and `Config/Local.xcconfig` are git-ignored; `App/Info.plist`, `Widget/Info.plist`
and the `.entitlements` files are generated from `project.yml` too, but kept in git.

The app icon is `App/AppIcon.icon`, an Icon Composer document (open it with Icon Composer, which ships
with Xcode); Xcode also builds the icon for macOS 14 and 15 from it. `Branding/` holds the logo
(`logo.svg`), the chocolate bar on its own (`mark.svg`) and a 1024 px rendering of the app icon
(`icon.png`).

## Build and test

```sh
# Compile-only check (unsigned):
xcodebuild -project FeedBar.xcodeproj -scheme FeedBar -destination 'platform=macOS,arch=arm64' \
  -configuration Debug build CODE_SIGNING_ALLOWED=NO

# Signed build, as Xcode's Run does (uses DEVELOPMENT_TEAM from Config/Local.xcconfig):
xcodebuild -project FeedBar.xcodeproj -scheme FeedBar -destination 'platform=macOS,arch=arm64' \
  -configuration Debug -allowProvisioningUpdates build

# Unit tests for the shared core (offline; fixtures and a URLProtocol stub, no network):
swift test --package-path Packages/FeedKit
```

Signed builds need no provisioning profile. The sandbox, network, user-selected-file and App Group
entitlements are all allowed for a development signature, and macOS authorizes the App Group because its
identifier starts with the signing team's ID.

The build is warning-free under Swift 6 strict concurrency. `platform=macOS` alone also works; xcodebuild
then notes that it picked the first of several matching destinations.

## Run

1. Select the **FeedBar** scheme and run it from Xcode (signed with your team).
2. The menu bar shows a radio-waves icon. On first launch with no feeds, Settings opens on the **Feeds**
   tab: paste a feed address and press Add. FeedBar fetches it once to validate it. `feed://` URLs and
   addresses without a scheme work too. A website's address works as well: FeedBar adds the feed the page
   links to, or asks which one when it links several. **Import…** and **Export…** read and write OPML
   files, the format other feed readers use.
3. Add widgets: right-click the desktop → **Edit Widgets…** → FeedBar. Configure a widget (right-click →
   **Edit "FeedBar"**) to show one feed or only unread items.

**Settings → General:** refresh interval (15, 30 or 60 minutes, default 30), launch at login, mark
articles read when opened (default on), unread count in the menu bar.

## How it works

```
Packages/FeedKit   models · parser · fetcher · FeedStore · WidgetState · FeedRefresher   (swift test)
Shared/            AppGroup · FeedEntity/SelectFeedIntent · widget button intents · formatting
App/               AppModel · RefreshScheduler · StorePresenter · URL handling · views
Widget/            Provider (AppIntentTimelineProvider) · family views
```

- **Store.** One JSON file, `feedbar-store.json`, in the App Group container. The app and the widget
  extension both write it: the widget's buttons mark items read and refresh. Every change is a
  read-modify-write inside a single `NSFileCoordinator` write, saved atomically. A file that can't be
  decoded is moved aside as `feedbar-store.corrupt-<timestamp>.json`, and the store starts empty.
- **Shared defaults.** The App Group's `UserDefaults` suite (`WidgetState`) holds the refresh interval,
  the time of the last successful refresh of all feeds, and each widget configuration's page.
- **Polling.** Each feed has a `nextFetchAt`, never sooner than the refresh interval. RSS `<ttl>` and
  `Cache-Control: max-age` can push it later (by up to two hours). After failures it backs off:
  `min(15 min × 2^failures, 6 h)`, never sooner than the interval, and later still if the server sent
  `Retry-After` on a 429 or 503. Requests are conditional (`If-None-Match` / `If-Modified-Since`), so a
  `304` costs almost nothing. A `301`/`308` updates the stored feed URL. Responses are capped at 5 MB,
  and at most four feeds are fetched at once. Only the Refresh buttons ignore `nextFetchAt`.
- **No double polling.** A refresh first claims the feeds it is about to fetch: under the store's write
  lock, it moves their `nextFetchAt` two minutes ahead. The app and several widgets refreshing at the same
  time therefore never fetch a feed twice. A fetch cut off by a deadline counts as a poll, since the
  server may have seen it.
- **Offline.** "Not connected to the Internet" isn't counted as a feed failure, so the feed stays due. The
  app skips automatic refreshes while the network is down and checks as soon as it's back.
- **Items and read state.** Re-fetching an item keeps its read state. Each feed keeps at most 100 items,
  and read items older than 30 days are dropped once they've left the feed. Items that are already older
  than 30 days when first seen arrive read: that covers an old backlog, and an item that was dropped and
  reappears. A truncated or empty document never causes items to be dropped, and a truncated one isn't
  cached (its validators are discarded).
- **App.** `RefreshScheduler` runs an `NSBackgroundActivityScheduler` check every 5 minutes (20%
  tolerance, utility QoS) and fetches the feeds that are due. Waking from sleep and the network coming
  back also trigger a check (debounced, still respecting `nextFetchAt`).
- **Widgets.** The provider reads the store and returns one entry, reloaded after one refresh interval.
  If the app's last full refresh is older than two intervals, the app probably isn't running, so the
  provider first refreshes the configured feeds itself (best effort, 8-second deadline). Views never
  touch the network. Each row uses the most detailed layout that fits the space WidgetKit gives it (two
  lines, one line, or title and time side by side), because widget sizes vary between Macs. Times are
  relative to when the entry was built, so they can lag by up to one interval. Self-updating date text
  (`Text(.currentDate, format: .reference(to:))`) isn't used: WidgetKit can't measure it, and with
  `.fixedSize()` it can leave the whole widget blank.
- **Keeping everything in sync.** Every snapshot the app shows passes through one place. That place
  ignores loads older than what's on screen, and reloads widget timelines when something visible changed:
  new or updated items, read state, feed names or error state, the feed list. For a refresh this is the
  same as `RefreshResult.changed`. The app also reloads widgets once stale data becomes fresh again.
  Widget buttons run App Intents in the widget extension, and WidgetKit reloads the tapped widget
  afterwards. The app watches the store with an `NSFilePresenter`, so the popover updates immediately and
  the other widgets are reloaded too.
- **Adding feeds.** When an address turns out to be a web page, FeedBar reads the page's
  `<link rel="alternate">` tags for RSS, Atom and JSON Feed. Comment feeds are listed last.
- **OPML.** Import adds the listed feeds that aren't subscribed yet; folders are flattened. A feed's name
  from the file becomes its custom name, and is dropped on the first fetch if it matches the feed's own
  title. Export writes OPML 2.0 with each feed's display name and site.
- **Site icons.** After each refresh, the app looks for missing icons and checks existing ones weekly. It
  reads the site's `apple-touch-icon` or `<link rel="icon">`, falling back to `/favicon.ico`, and stores a
  PNG of at most 64 px in a `Favicons` folder next to the store. The widget reads these files
  synchronously while it builds its timeline. Sites without a usable icon are asked again after a day.
- **URLs.** Widgets talk to the app through `feedbar://open?item=<percent-encoded id>` (open the article,
  and mark it read unless *Mark articles as read when opened* is off) and `feedbar://app` (open FeedBar).
  Unknown URLs are logged and ignored.

## Debugging

- **Logs.** Both processes log to one subsystem, your app's bundle id (for example
  `com.yourname.feedbar`), with categories `fetch`, `parse`, `store`, `widget` and `app`. In Console.app,
  filter on `subsystem:com.yourname.feedbar` and enable *Action → Include Info/Debug Messages*. From a
  terminal:

  ```sh
  log stream --level debug --predicate 'subsystem == "com.yourname.feedbar"'
  ```

  At launch the app logs where its store lives (`Store: …`). Each refresh logs a one-line summary:
  fetched, ok, failed, new, and whether anything visible changed.
- **Widget.** Run the **FeedBarWidget** scheme. Xcode asks for the host app and opens the WidgetKit
  Simulator; the scheme preselects the `FeedBarWidget` kind and the medium family (change
  `_XCWidgetFamily` in the scheme to try other sizes). The widget only shows data when the App Group
  works, so sign both targets with your team. Xcode previews of all four sizes, using sample data, are
  in `Widget/FeedBarWidgetBundle.swift`.
- **Where data lives.** `~/Library/Group Containers/<App Group id>/feedbar-store.json`, site icons in the
  `Favicons` folder beside it, plus the App Group defaults suite for `WidgetState`. To start over, quit
  FeedBar and delete the file and the folder.
- **Unsigned or misconfigured builds.** If the App Group container can't be used, the app keeps working
  with a private store (in its own container, or `~/Library/Application Support/FeedBar` when it isn't
  sandboxed). The popover then shows a warning, because widgets can't see that data: they show "FeedBar
  data unavailable".

## Manual checklist

1. Set `DEVELOPMENT_TEAM` and `BUNDLE_ID_PREFIX` in `Config/Local.xcconfig`, run `xcodegen generate`, then
   run the FeedBar scheme from Xcode.
2. Add 3–4 real feeds, for example `https://hnrss.org/frontpage` (RSS), `https://xkcd.com/atom.xml` (Atom)
   and `https://www.jsonfeed.org/feed.json` (JSON Feed). Add a website too (`https://daringfireball.net`
   finds its feed; `https://xkcd.com` offers a choice), and a broken one such as `https://example.com/nope`
   to see the error state. Export the list with **Export…** and import it again with **Import…**: nothing
   new is added. Site icons appear next to feed names shortly after a refresh.
3. Right-click the desktop → Edit Widgets → add FeedBar in each size; configure one for a single feed and
   one with *Unread Only*.
4. Verify:
   - clicking a headline opens the browser and marks it read, in the popover and in every widget;
   - Refresh, ‹ ›, and Mark All Read work;
   - the widgets look right on a focused and an unfocused desktop (vibrant), in Notification Center,
     and with a tinted or clear widget style (accented);
   - after quitting the app, widgets still show cached data and refresh on their own (best effort).
5. Debug the widget with the FeedBarWidget scheme (WidgetKit Simulator), and filter Console.app by the
   subsystem.

## Deviations from the spec

| Spec | Implementation | Why |
|---|---|---|
| Scheduler `interval` = refresh setting | The activity checks every 5 min (±20%); each feed is fetched once its `nextFetchAt` has passed, and that is never sooner than the setting. | `tolerance` is a grace period on both sides of the nominal fire date, so an activity scheduled at exactly the interval often fires a little before feeds are due and skips them, stretching polling to ~1.5× the setting. With the short check, polling happens within ~5 min of the setting and is never faster. |
| First launch shows the popover; `feedbar://app` opens the popover | Both open **Settings → Feeds** (with the address field focused when there are no feeds). The popover still shows its empty state with an *Add Feed…* button. | SwiftUI has no API to open a `MenuBarExtra` window. The usual workaround, clicking the status item's button, doesn't work on current macOS: SwiftUI's status button has no target/action, and status items are hosted out of process. `feedbar://app` allows "popover/settings", so it uses Settings. |
| Settings opened via `SettingsLink` + `NSApp.activate` | `OpenSettingsAction` (the programmatic form of `SettingsLink`) after `NSApp.activate()`. The menu bar label performs it for URL and first-launch requests, because it is the only view that is always alive. | The app has to activate itself and preselect a tab before the window opens; `SettingsLink` can't run code first. |
| `Feed` fields as listed | Adds `ttlMinutes`. | RSS `<ttl>` must still apply after a `304`, when there's no document to read it from. |
| Page state key = feed id or `all` | The key also encodes *Unread Only* (`all+unread`, `<uuid>+unread`). Page selections expire after 15 minutes. Only large and extra-large widgets, which have paging controls, use it. | Unread-only and regular widgets list different items. Without expiry, a widget left on page 3 would hide new headlines indefinitely. |
| `ChangePageIntent(direction:configKey:)` | Adds `currentPage`. | The stored page can be out of range after items disappear (the provider clamps it), so the next page is computed from the page the user actually saw. |
| Refresh button in the medium header | Large and extra-large headers have it too. | Consistency. |
| Intents don't call `reloadTimelines` | They don't. The app reloads the *other* widgets when a widget's change is visible. | WidgetKit reloads only the tapped widget, so other widgets (e.g. a single-feed one) would show outdated read state. |
| — | `NSAllowsArbitraryLoads` in both Info.plists. | Feed addresses come from the user, and many feeds are still served over plain HTTP. |
| Log subsystem = app bundle id | A `FeedBarLogSubsystem` Info.plist key (set to `$(BUNDLE_ID_PREFIX).feedbar` in both targets). | The widget extension has its own bundle id. |
| — | Item and site links are accepted only as `http(s)`. RSS 1.0 `rdf:about` is used as the item's guid. Untitled items (micro-posts) use the start of their text as title. HTML entities and stray `&` are repaired before XML parsing. Malformed XML keeps the complete items read before the error. Documents that declare XML entities are rejected. | A feed can't plant `file:` or `javascript:` links for the app to open, and entity expansion can't tie up a CPU for minutes. The rest is robustness with real feeds. |
| New items are unread | Items already older than 30 days when first seen arrive read. | Retention drops old read items once they leave a feed. If such an item reappears, for example after a truncated download, it would otherwise come back unread. It also keeps an old backlog from flooding the unread count when subscribing. |
| — | A shorter refresh interval applies after each feed's next fetch; a longer one applies at once. | Moving fetches earlier could poll sooner than a server's `max-age` allows, and `max-age` isn't stored. |
| `feedbar://open` marks read | It marks read unless *Mark articles as read when opened* is off. | That setting describes opening an article, wherever the click came from. |
| Configured feed resolved through `EntityQuery` | `entities(for:)` returns a "Removed Feed" entity for ids that no longer exist. | Otherwise a widget configured for a removed feed would quietly switch to all feeds instead of saying the feed is gone. |
| — | Backoff counts the current failure, so the first retry is after 30 min. `Retry-After` is honored for up to 24 h. | Interpretation of `2^failures`; avoids absurd hints. |
| `<ttl>` and `max-age` as lower bounds for `nextFetchAt` | Honored for up to 2 h. | A feed that asks to be read once a day (CERT-EU's advisories send `<ttl>1440</ttl>`) is still checked every two hours. |
| — | The popover also has *Mark All Read*. | Mirrors the widget button. |
| Optional unread badge (also listed in Phase 6) | Implemented with the other General settings in Phase 3. | It's one of the General settings in §7. |
| Discovery: `<link rel="alternate">` with the three feed types | Also accepts `application/rdf+xml` (RSS 1.0) and `rel="feed"`. Plain `application/json` is ignored. One linked feed is added directly; several are offered in a picker. | WordPress links its REST API as `application/json` on every page, and that isn't a feed. |
| — | The app gets the `com.apple.security.files.user-selected.read-write` entitlement and declares the `org.opml.opml` file type. | The sandboxed app needs them for the OPML open and save panels. |
| Favicons loaded synchronously by the widget | The provider reads the PNGs while building the entry and passes the bytes to the views. On macOS 15+, icons are desaturated in tinted and clear widget styles. | The views stay free of I/O. Desaturated icons look better than a solid tint. |

## Verification status

- `swift test --package-path Packages/FeedKit`: 128 tests pass. They cover all fixture formats, date
  variants, HTML to text, identity, merge and retention, scheduling math, the store (including
  concurrent writers and corrupt files), the fetcher against a stubbed `URLProtocol` (200, 304, 301,
  308 → 307, 429, 503, 404, oversize, timeout, cancellation, offline, malformed headers), and the
  refresher (deadlines, overlapping refreshes, offline, truncated and empty documents). Phase 6 added
  tests for feed discovery, OPML parsing, export and import, the favicon store, and image normalization
  and icon lookup.
- Discovery and site icons were also run against live sites. daringfireball.net resolved to its feed,
  xkcd.com and jsonfeed.org offered a choice, example.com reported that it has no feed, and real icons
  were stored as 64 px PNGs.
- An independent review of FeedKit and of the app and widget found several defects, and they have been
  fixed. The worst was a crash on a malformed `Cache-Control` header. Others were read items coming back
  unread, double polling by overlapping refreshes, backoff piling up while offline, and widget rows
  overflowing small widgets. Each FeedKit fix has a regression test.
- The Debug build of both targets is warning-free.
- An unsigned build was run on macOS 27. Real RSS, Atom and JSON feeds were fetched, a 404 feed recorded
  its error and backoff, `feedbar://` URLs were handled, and Settings opened. A coordinated write from
  another process, standing in for a widget button, made the app reload and request a widget-timeline
  reload.
- Widget layouts for every family and state were checked by rendering the views off-screen, in light and
  dark mode and clipped to several plausible widget sizes and margins. Placing real widgets needs a
  signed build, so the manual checklist above is still to do.
