# FeedBar

A macOS menu bar RSS/Atom/JSON Feed reader with WidgetKit widgets (desktop and Notification Center).

> Work in progress — see the phases in the implementation spec.

## Build

```sh
brew install xcodegen                                      # if missing
cp Config/Local.xcconfig.example Config/Local.xcconfig     # if missing; edit for signed builds
xcodegen generate
xcodebuild -project FeedBar.xcodeproj -scheme FeedBar -destination 'platform=macOS' \
  -configuration Debug build CODE_SIGNING_ALLOWED=NO
```

Shared logic lives in the local Swift package `Packages/FeedKit`:

```sh
swift test --package-path Packages/FeedKit
```
