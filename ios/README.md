# OpenHome for iOS

The native client shares OpenHome's provider-neutral domain and API boundary.
It supports a remote center selected with its address and a human-readable,
short-lived activation code, plus installable
on-device provider adapters. The shared factory passes each adapter only its
provider-scoped Keychain session; credentials belong in Keychain and provider-specific
protocol values do not belong in this public target.

The app target owns navigation and account setup. The Live Activity extension
renders normalized dryer and vehicle state on the Lock Screen and Dynamic
Island. Center mode registers ActivityKit push tokens through the portable API;
direct mode refreshes state while the app has permitted execution time.

An activation code is short-lived and single-use. Every build supports the same
portable flow: scan a deployment-generated QR code or open its activation link;
manual recovery asks for the center address and short code. No deployment
address is embedded in the public client.
Native traffic reaches a non-interactive API origin protected by the
issued device bearer token. The Web origin may remain behind an identity proxy;
the server accepts its configured trusted identity header. These can be two
hostnames routing the same application and database, without coupling the core
protocol to a hosting vendor.

## Signing configurations

OpenHome keeps one implementation with two capability levels:

- `OpenHome Free` uses the `Debug-Free` and `Release-Free` configurations. It
  keeps local Live Activities but uses only app-local storage and does not
  request APNs tokens or register remote Live Activity updates. Its minimal
  entitlements support development signing with a Personal Team.
- `OpenHome Full` uses the `Debug-Full` and `Release-Full` configurations. It
  enables Push Notifications, shared App Group and Keychain storage, and remote
  Live Activity token registration for a paid Apple Developer team and release
  builds.

The repository never stores a Development Team. Load `IOS_DEVELOPMENT_TEAM`
from private machine configuration and pass it only to the build invocation:

```sh
xcodebuild -project OpenHome.xcodeproj \
  -scheme "OpenHome Free" \
  -configuration Debug-Free \
  -destination "generic/platform=iOS" \
  DEVELOPMENT_TEAM="$IOS_DEVELOPMENT_TEAM" \
  -allowProvisioningUpdates build
```

## Isolated gate UI integration test

The `OpenHome UI Tests` scheme exercises activation, visible opening feedback,
multi-door temporary-gate creation, per-door quotas, repeat copying,
entrance grouping, expiry/revocation and activity disclosure.
It requires a dedicated, initially unconfigured simulator. It refuses to open
doors unless its loopback activation has been consumed; never point it at a real
deployment or a simulator carrying user connections.

Build and start the tracked fake environment in one terminal:

```sh
cd web
npm run build:node
npm run test:ui-server
```

The fixture uses temporary state and a snapshot of generated build products,
binds only to loopback, and does not load real provider profiles. Its default
Web/test API is `http://127.0.0.1:4200/api/v1`. A different base port can be
selected with `OPENHOME_UI_FIXTURE_PORT`. Gate and grant requests traverse the
real application routes and storage; other modules use presentation fixtures.

From the repository root, choose an available simulator with the standard
`IOS_TEST_DESTINATION` argument and load the Team from private configuration:

```sh
xcodebuild -project ios/OpenHome.xcodeproj -scheme "OpenHome UI Tests" \
  -destination "$IOS_TEST_DESTINATION" \
  DEVELOPMENT_TEAM="$IOS_DEVELOPMENT_TEAM" CODE_SIGN_IDENTITY=- \
  OPENHOME_UI_FIXTURE_URL=http://127.0.0.1:4200/api/v1 test
```

Use normal simulator signing: an unsigned build may compile successfully but
cannot exercise Keychain-backed activation. A skipped fixture test is not a
passed integration test. Inspect the retained XCTest screenshots and runtime
results before delivery; this fixture does not verify physical opening or
current provider favorite policy.

## Dryer Live Activity

Foreground monitoring shares the dryer's view model across the app, so a run
started in another client appears without opening the dryer tab. Activities are
recovered from ActivityKit by resource identity; idle, finished, fault and off
states dismiss them immediately, including after relaunch. Progress and finish
time are estimates from the selected program and reported remaining minutes.
The progress bar and overlaid percentage use the same reported-state estimate
and update together. Activities show estimated finish time to the minute, with
no seconds countdown. Tapping an activity opens its module.

Free only synchronizes while the app can execute. It cannot receive APNs events
while closed. Full retains remote update/end support; remote push-to-start is
not implemented, and paid signing/delivery remains unverified on a Personal Team.

## Unlock sound

`OpenHome/Resources/unlock-click.wav` contains the user-selected unlock sample,
converted to mono 16-bit PCM at 22.05 kHz without trimming or changing its speed.
Both clients bundle this same sample and play it only after confirmed success.
The browser copy lives under `web/public/api/v1/guest-access/`; the asset test
checks that both copies match and contain audible PCM samples. Native playback
mixes with other audio and releases its audio session when the sample finishes.
