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
uses it to limit how often one address may call. When you pass
`trackingAllowed: true` and the install has a link, it also keeps the address
and sends it with the install to the ad platforms you connect. iOS itself adds
the phone's language to each request, and Adinize does not use it.

## Apple's privacy answers

The package ships a privacy file for Apple, `PrivacyInfo.xcprivacy`. Xcode adds
it to the privacy report of your app. The file names one protected function,
`UserDefaults`, with Apple's reason CA92.1: the SDK keeps the install id and
whether the first launch is done, and only your app can read them.

If your app calls `firstLaunchLink()`, add these to your answers in App Store
Connect, under App Privacy:

- **Identifiers, Device ID**: the install id and the phone's network address.
  Purposes: Developer's Advertising or Marketing, Analytics, App Functionality.
- **Usage Data, Advertising Data**: the token of the tapped link, which Adinize
  uses to find the ad. Purposes: Developer's Advertising or Marketing,
  Analytics, App Functionality.
- **Usage Data, Product Interaction**: the app's first launch. Purposes:
  Developer's Advertising or Marketing, Analytics.
- **Other Data, Other Data Types**: `ios`, the iOS version and whether tracking
  is allowed. Purposes: Developer's Advertising or Marketing, Analytics, App
  Functionality.

Answer yes to both of Apple's questions for each one:

- **Linked to the user**: yes, because Adinize keeps them with the install id.
  It keeps the network address only when you pass `trackingAllowed: true`.
- **Used for tracking**: yes, whatever you pass as `trackingAllowed`. Once your
  backend sends the install id, Adinize reports the install to the ad platforms
  you connect. The report holds the install id, the launch time, `ios`, the iOS
  version and whether tracking is allowed. With `true`, Adinize also uses the
  token to add the ad click, and it adds the network address.

`link(for:)` sends the link's address. Adinize keeps nothing from that call, so
it adds nothing to this list.

Your app declares the tracking domain in its own `PrivacyInfo.xcprivacy`, with
the keys `NSPrivacyTracking` and `NSPrivacyTrackingDomains`. Here that is your
link domain. The package can't know it, so its own file leaves both keys out.
Read [Apple's page on tracking
domains](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacytrackingdomains)
first, because listing a domain changes how iOS treats calls to it.

You answer for your own app's privacy statement, including what your app and
your backend collect and send.

## Licence

MIT. See `LICENSE`.
