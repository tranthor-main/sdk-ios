# In-app messages and content cards

`TranthorInApp` shows the messages and content cards waiting for the person using your app. A **message** (modal, banner or full screen) appears by itself. **Content cards** sit in a list wherever you put it.

In-app messaging has to be turned on for your workspace.

## Set up

Add the `TranthorInApp` product, then create one instance after the SDK and keep it:

```swift
import TranthorInApp
import TranthorSDK

let sdk = try await TranthorSDK.configure(Configuration(
    writeKey: "<your write key>",
    identityTokenProvider: { userId in try await myBackend.tranthorToken(for: userId) }))
let inApp = await TranthorInApp(configuration: InAppConfiguration(
    allowedLinkPrefixes: ["myapp://", "https://shop.example.com/"]
), sdk: sdk)
```

It uses the SDK's host, write key, app ID and identity tokens, and follows whoever the SDK has signed in: `identify` and `reset` change the feed.

## Identity tokens

Reading a signed-in customer's feed always needs an **identity token**, whatever your workspace's verification mode: a JWT your server signs for that user ID. `TranthorInApp` uses the SDK's own tokens, from `Configuration.identityTokenProvider` or `identify(userId:identityToken:)` (see [Verified identity](../README.md#verified-identity), including how the SDK stores them). Without either, nothing is requested for a signed-in customer; anonymous visitors are still served. Never put the identity secret in an app.

When the server says a token has expired, the provider is asked for a new one and the request is sent once more; reports wait on the device until a token is accepted. Passing a new token to `identify` retries at once.

## Messages

Messages are shown one at a time, in the server's order, with `minimumIntervalSeconds` (30) between them. They wait while the app is not active, during a phone or VoIP call, before the first screen is up, and while an alert, share sheet or picker is open. Return `false` from `shouldShow` to hold one back, for example during checkout; it is offered again after the next fetch.

Calls are noticed with CallKit's `CXCallObserver`, so `TranthorInApp` links CallKit. It reads only whether a call is going on.

A message is drawn in its own window with its own colors, corner radius and font (the font only if your app has registered it):

| Format | Phone | iPad |
| --- | --- | --- |
| Modal | Sheet, or a centered dialog when the message asks for one | Form sheet |
| Banner | Top or bottom, touches elsewhere reach your app | Same, at most 600 pt wide |
| Full screen | Full screen with a close button | Same |
| HTML | Full screen, inside the safe area | Same |

Images load only over `https` (from `allowedImageHosts` when set), up to 5 MB, before the message shows. If one fails, the message shows without it, or is skipped if it has no text.

### HTML messages

A message your team designed in HTML is drawn in a web view that fills the screen inside the safe area. Its own scripts never run, links, forms and refreshes never navigate, and it keeps no cookies or storage. Images and fonts load over `https` only, from `allowedImageHosts` when set. Stylesheets from other servers load only from those hosts, and not at all when it is not set.

A button or link in it that opens something goes through `onAction` and `allowedLinkPrefixes` like any other. A button that only closes does not ask `onAction`, and a link the SDK considers unsafe, such as `http:` or `javascript:`, does nothing. If the message has no close control a finger can reach, the SDK adds one; it also appears after any tap that leaves the message open. The message is loaded before it is shown, for up to 10 seconds. If its web page crashes or the system ends it, the message is taken down; if the app was not in front, or has been in the background since, it is drawn again first, once each time. Its text does not follow Dynamic Type.

### Manual mode

With `autoDisplay: false` nothing is shown for you, and HTML messages are not sent. An app that leaves automatic display on can still find HTML messages in `fetchMessages()`; skip them, because the SDK shows them and does not expose their markup. Read `await inApp.fetchMessages()`, draw them yourself, and report what happened:

```swift
await inApp.reportShown(item.id)
await inApp.tap(item, button: button)           // reports, then handles the link
await inApp.dismiss(item.id, reason: .closeButton)
```

## Content cards

```swift
TranthorContentCardList(inApp: inApp)
```

The list shows pinned cards first, then newest. It reports a card shown after it has been half visible for a second, marks it read when tapped, dismisses it on a swipe, and refreshes on pull. `TranthorInAppStyle` overrides colors, corner radius and font.

To lay cards out yourself, read `await inApp.fetchCards()` or follow `await inApp.updates()`, draw each with `TranthorContentCardView`, and call `reportShown`, `tap` and `dismiss`. `snapshot.unreadCount` is for a badge.

## Taps and links

For a tap that goes somewhere (a button with a link, or an item with a tap link), your `onAction` is asked first. If it returns `.handled`, the SDK only records the tap. Otherwise the SDK opens a link only if it starts with one of `allowedLinkPrefixes`, which is **empty by default**. `javascript:`, `data:`, `file:` and `http:` links are never opened.

A button that only closes (such as "Not now") is recorded as **dismissed**, with the button's id, not as clicked, and `onAction` is not asked.

## When it talks to Tranthor

It fetches after `identify` and `reset`, when the app comes to the foreground, every 60 seconds while it stays there (longer if the server asks), a few seconds after a track event is delivered, and on `refresh()`. It never fetches on its own in the background; `refresh()`, `fetchMessages()` and `fetchCards()` do what you ask wherever you call them. A `429` or server error backs off; the response that in-app messaging is off stops it for an hour.

Reports are queued on disk and sent in batches, so they survive being offline: at most 500, for 7 days.

While the SDK is opted out, nothing is requested or kept. After `reset()`, the previous customer's cached items and unsent reports are removed.

## Accessibility

Modals and full screens take VoiceOver's focus and give it back; a banner is announced without taking it. The close button is labelled and at least 44 pt, escape dismisses, images use their alt text, text follows Dynamic Type up to 1.4x and scrolls, and Reduce Motion fades instead of sliding. A banner never closes by itself while VoiceOver is running.

## Privacy

`TranthorInApp` collects nothing beyond what the `TranthorSDK` privacy manifest already declares (user ID, device ID, product interaction).

## Try it with the example app

The example has an **In-app** button in its navigation bar. To run it against a Tranthor API on your Mac (port 3001):

1. In your workspace, turn in-app messaging on, and copy the write key.
2. To receive messages sent to a customer, create an identity secret (Settings, Authentication), then make a token:

   ```sh
   read -rs TRANTHOR_IDENTITY_SECRET && export TRANTHOR_IDENTITY_SECRET   # paste the secret
   scripts/mint-identity-token.py <userId> | pbcopy
   ```

3. `scripts/run-on-simulator.sh`, tap **In-app**, enter `http://localhost:3001`, the write key, the user ID and the token, and tap **Connect**.
4. Send an in-app message to that customer from Tranthor. It appears within a minute, or at once with **Refresh now**.

On an iPhone use your Mac's network address instead of `localhost`, and allow local network access. The example allows plain `http` to local addresses only.
