# Adinize for iOS

Opens your app on the screen an Adinize smart link names. It works when the
app is already installed, and on the app's first launch after someone taps a
link, installs the app and opens it.

You make the links in Adinize, on your own link domain such as
`go.example.com`. Adinize serves the file Apple reads to trust that domain.

## Install

Add the package in Xcode (File, Add Package Dependencies) with this
repository's address, or in `Package.swift`:

```swift
.package(url: "https://github.com/udin-io/adinize-swift.git", from: "0.1.0")
```

It needs iOS 13 or later and has no dependencies.

## Set up the link domain

1. In Adinize, open your pixel's App links page. Enter your Apple team ID,
   bundle ID and App Store ID, and your link domain.
2. Add the CNAME and TXT records the page shows, and press Check domain.
3. In Xcode, add the Associated Domains capability with
   `applinks:go.example.com`.

## Open a tapped link

```swift
import Adinize

let adinize = Adinize(linkDomain: "go.example.com")

func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    guard let url = userActivity.webpageURL else { return }
    Task {
        if let link = try await adinize.link(for: url) {
            router.open(link.path)   // such as "/product/42"
        }
    }
}
```

## Open the tapped screen at first launch

On an iPhone without the app, the link's page shows one "Get the app" button.
The tap copies the link and opens the App Store. At first launch,
`firstLaunchLink()` reads that link from the clipboard and asks Adinize for
its screen.

```swift
import AppTrackingTransparency

Task {
    let allowed = ATTrackingManager.trackingAuthorizationStatus == .authorized
    if let link = try await adinize.firstLaunchLink(trackingAllowed: allowed) {
        router.open(link.path)
    }
}
```

- It runs until it gets an answer. A failed call (offline, a busy server)
  throws and tries again at the next launch; after an answer it returns nil
  with no network call.
- Reading the clipboard shows iOS's paste prompt. Call it when your first
  screen explains why, such as "Continue where you left off?".
- It matches the click only through the copied link. It never matches a
  phone by its network address or model: Apple forbids that.
- Pass `trackingAllowed: true` only when the person allowed tracking in App
  Tracking Transparency. Adinize then reports the install to the ad
  platforms with its campaign. Otherwise the install is reported with no
  campaign. The SDK never asks for tracking itself.

## Keep the campaign on later events

`adinize.installId` is a random id kept until the app is deleted. Send it to
your backend, and pass it as `anon_id` and `visitor_id` with the events your
backend sends to Adinize. Those events then keep the campaign of the link
that brought the install.

## What the SDK sends

- The link's address, to read its screen: `GET https://<link domain>/_adinize/v1/links/<slug>`.
- At first launch: the install id, `ios`, the copied click's token, the iOS
  version and whether tracking is allowed: `POST https://<link domain>/_adinize/v1/installs`.

Each request carries the user agent `adinize-ios/0.1.0`, never the phone's
own. The server sees the phone's network address, as with any request, and
uses it only to limit how often one address may call.

## Licence

MIT. See `LICENSE`.
