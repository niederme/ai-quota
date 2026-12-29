# iOS development guide

The iPhone and iPad app is on the [App Store](https://apps.apple.com/app/id6760764285), with betas in TestFlight. For features and availability,
see the [project README](../README.md#ios).

- [Build and test](#build-and-validation)
- [Multiple accounts](#multiple-accounts)
- [Anonymous usage analytics](#anonymous-usage-analytics)
- [TestFlight releases](#testflight-release-workflow)
- [Remaining work](../docs/roadmap.md#ios)
- [Planned Shortcuts and App Intents](../docs/roadmap.md#app-intents-backlog-mac--ios)
- [Historical build and validation notes](HISTORY.md)
- [iOS v1 pause checkpoint and next steps](docs/IOS_V1_HANDOFF.md)

Commands below run from the repository root. The Mac app is the design reference
for typography, colors, materials, and gauge proportions.

## Project and identities

The native launch screen places the standalone gauge arcs, enlarged round
indicators, and sparkle directly on the app's adaptive purple gradient. There is
no rounded-square icon backing. `App/SplashScreen.storyboard` uses transparent
`LaunchArtwork` and full-screen `LaunchBackground` PNG assets.

The approved foreground is exported from [Figma icon-1](https://www.figma.com/design/cja43k0cJmCFUnGctkDuJ2/AIQuota?node-id=502-17), including its glass highlights and shading. Export details and the transparent master are in `Design/Splash`. Both appearances use the approved artwork unchanged.

`python3 scripts/generate-ios-splash.py` rebuilds only the adaptive gradient backgrounds. It preserves the Figma artwork.

To also refresh the native Icon Composer onboarding images, run:

```sh
DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer bash scripts/export-ios-launch-icon.sh
```

There is no added timer or network gate. Xcode generates the app's system icon
renditions from `AIQuota/AppIcon.icon`; obsolete app-icon and launch-tile asset
catalog entries have been removed.

Open [`AIQuota.xcodeproj`](../AIQuota.xcodeproj) from the repository root and select the `AIQuota-iOS` scheme.

`AIQuota-iOS-Personal` builds the same targets with the real service logos.

The scheme builds `AIQuota-iOS`, the `AIQuotaWidget-iOS` widget extension, and
the `AIQuotaCopySignInCode-iOS` action extension, and runs `AIQuota-iOSTests`. Shared iOS models and networking live in
[`Packages/MobileAccessCore`](../Packages/MobileAccessCore). The `iOS/project.yml`
file is included by the root spec; it is not a standalone project.

| Configuration | App identifier | Widget identifier |
| --- | --- | --- |
| Debug | `com.niederme.AIQuota` | `com.niederme.AIQuota.mobilewidget` |
| Release | `com.niederme.AIQuota` | `com.niederme.AIQuota.mobilewidget` |

Release belongs to the same App Store Connect app as macOS. Preserve the existing
App Group, shared Keychain groups, and legacy `aiquota-probe` URL scheme so updates
retain connections and widget routing. Debug and Release use the same identifiers,
so running from Xcode replaces the TestFlight app instead of installing a second
copy. The old prototype installation can be removed separately. The iOS app uses
the Mac's native Icon Composer asset.


## Multiple accounts

Version 2.0 supports more than one Codex or Claude account. Guided setup can
connect several accounts per service, and **Settings → Accounts** adds, renames,
and removes them. One account per service is the widget default, chosen with
**Use as widget default**; names appear on overview cards and in widget choices.
Drag cards on the overview to reorder them. Removing an account clears only its
local connection and saved usage.

Notifications are configured per account, with one editable usage threshold
(90% by default) and a reset reminder that can be off, near the limit, or
every reset. The Mac app shares the same
threshold model.

Overview cards, the alerts list, the demo banner, and the refresh/settings
capsule share one translucent surface with a glassy edge, so cards and
controls read as one family. In dark it is accent 6% with a white 14% line on top
and a white 8% hairline, over the plum wash. In light it is white 35% with a white
hairline, a brighter top line and a soft plum shadow, over the base with two soft
accent glows along the top (the 2.0 site's light theme). Reduce Transparency makes
the surface opaque; Increase Contrast strengthens the edge. On the iPhone Duo the
refresh/settings buttons are plain system toolbar buttons in the side rail, which iOS
places under the clock and status on its own glass pill; the rail only takes
system-styled buttons. The capsule's and rail's glyphs take the accent, lifted to #D77EF7 in dark so they stay crisp. Cards
have 24pt corners, the Mac dial geometry, and an 8pt gap. The list fades only at edges
where more content is hidden. Accessibility text sizes stack the dial above the
details; accounts still open their service sheets when tapped.

The app root requests visible native system overlays, including the Home
indicator. iOS controls their final visibility: iOS 26 can still hide the Home
indicator despite this preference. This is independent of the overview's scroll
mask; the app does not render a replacement gesture pill.

Cards at least 600pt wide use a 160pt dial beside the details and history.
Wide cards use 22pt headings, 15pt supporting text, 20pt padding, and a 40pt
column gap. Supporting text is higher contrast, and cards without history center
the details beside the dial. The page title and controls align with the centered
720pt content column in both connected and demo dashboards. Narrow windows retain native
navigation; accessibility text sizes retain the stacked layout.

Each Codex card shows at least 52 weeks (one year, like the Mac) of activity built from Codex's
server-side daily history, without a title or month labels. Its light, dark,
zero, and missing states match the Mac palette. Claude does not report daily
history, so Claude cards have no graph. The graph sits below the summary in
compact cards and below the details in wide cards. It fills the available width
with square cells capped at 9pt, adding earlier week columns when needed. The
current week remains rightmost; unreported dates remain dim missing-data cells.

Pixel intensity uses each account's recorded, nonzero days from the preceding
90 completed UTC calendar days. The 50th, 80th, and 95th percentiles separate four
active shades, with the brightest reserved for usage above the 95th percentile.
The Mac app, iOS app, and widget graphs share this rule regardless of how many
weeks they display. Missing and zero days do not train the scale, and today's
incomplete count does not move it. Sparse histories use the available completed
days; without any, active pixels stay in the quietest shade. As the baseline
changes, historical colors may change; exact counts remain unchanged.

## Anonymous usage analytics

The iOS app shares the Mac `AnalyticsClient` and Firebase Analytics Core dependency.
Consent defaults to off when no saved choice exists, persists across launches,
and can be changed in Settings →
Privacy or the final guided-setup screen. Both use the Mac consent copy and privacy
policy link. Reset All Settings revokes consent before clearing accounts. Demo
mode suspends collection and its consent controls are temporary.

Custom events mirror Mac: `app_launched`, `app_active` (once per UTC day),
`analytics_enabled`, `onboarding_completed`, `service_connected`,
`service_disconnected`, and overview `manual_refresh`. Parameters contain only
app version, platform, connected service names/count, setup state, and event
context. The shared client tags every custom event with `platform: ios` or
`platform: macos`, and sets it as a default for future Firebase SDK events,
allowing both apps to share a Firebase registration. These are custom event
parameter values, not GA4's built-in Platform or Device category labels. Older
Mac versions do not send this tag; users need a release with the updated client.
Credentials, account identifiers, quota readings, and error messages are never
passed to analytics. IDFA support, IDFV collection, ad personalization, and
automatic screen reporting are disabled. Widgets do not link Firebase.
The app privacy manifest declares product interaction, a random installation
identifier, coarse location derived by Firebase from masked IP addresses, and SDK
diagnostics for analytics, without linking to an account or advertising tracking.
See [Firebase's data disclosure documentation](https://support.google.com/analytics/answer/10285841).

### Local configuration and delivery checks

For collection in Debug or Release builds, place the Firebase Apple app configuration for
`com.niederme.AIQuota` at `iOS/Resources/GoogleService-Info.plist` in the checkout
or worktree being built. The build copies
it into the app when present and removes any stale bundled copy when absent.
The file is gitignored and optional for local/open-source builds. It must belong to the intended Firebase reporting app; do not substitute
an unrelated plist or the Mac Measurement Protocol secret. Without the file,
events are no-ops. To verify delivery, use Firebase DebugView on a configured
build with `-FIRAnalyticsDebugEnabled`, explicitly opt in, and exercise setup and
Settings. Inspect a custom event's `platform` parameter for `ios`. After testing,
disable sharing and run with `-FIRAnalyticsDebugDisabled` to leave debug mode;
do not leave the debug-enabled argument in a shared scheme. Local tests validate
consent and event payloads with an injected transport and do not establish
delivery to Firebase.

### GA4 platform reporting and historical data

As of September 22, 2026, Mac and iOS share the existing **AIQuota** Firebase
registration and the **aiquota** GA4 property under **nieder.me**. The event-scoped
custom dimension **App Platform** has been created for the event parameter
`platform`. Use its `macos` and `ios` values for newly tagged events. A separate
Firebase project or GA4 property is not needed for this setup.

Historical Mac events have not been rewritten or imported with platform tags.
Built-in Platform, Operating system, and Device category labels do not reliably
identify these older Mac events. Filtering only for `App Platform = macos` is
therefore not a complete historical Mac report.

The January 1–September 21, 2026 Events report was verified to contain **1,299
events**. Attempts to include this history using the new dimension, including
`contains (not set)` and `does not contain ios`, returned no data. Removing the
temporary comparisons restored the historical report; no working combined
comparison was saved. Retest after the new dimension becomes available in
processed reports before relying on it. Missing platform values must not be
assumed to mean Mac indefinitely, since they can also include untagged iOS test
or SDK events. The combined historical and newly tagged Mac report remains
unresolved.

### Verified implementation status

[PR #67](https://github.com/niederme/ai-quota/pull/67) was merged on September 22,
2026. Validation covered 64 iOS unit tests, the guided-setup UI test, 7 analytics
tests after platform tagging, 4 Mac consent tests, and the Mac TestFlight target
build. Configured iOS debug delivery was separately verified with Firebase HTTP
204 responses, `platform: ios` in debug logs, and visible `app_launched` and
`app_active` events in DebugView. Collection-off behavior was checked in SDK
logs, and the diagnostic session was returned to off.

This establishes implementation and debug delivery, not release availability or
a validated historical platform report. No TestFlight or Mac release was shipped
as part of PR #67.

## Codex reset announcements

The overview shows a dismissible notice above a connected Codex account when the
[Codex Resets public API](https://codex-resets.com/api/docs) reports a current
announcement or hint sourced to a `thsottiaux` X post. Explicit announcements,
possible resets, and banked reset credits have different wording. Each notice
opens Codex Resets in an in-app browser for attribution and details. The copy is
“Codex usage reset announced,” “Codex usage may reset soon,” or “Codex reset credit
announced,” depending on the source. Historical averages and probabilities never
trigger a notice or appear in the UI. Announcements and limit forecasts share one flat account surface with 24pt
corners, SF Symbols, and an inset separator. Announcement rows come first.
Each row has its own circular dismiss control (44pt hit target) and native
trailing swipe action. iPad wide layouts use larger type; accessibility sizes
use the compact layout with scaled text. Dismissal respects Reduce Motion. Existing notices
show a skeleton while usage or the announcement feed refreshes; unknown or
ineligible announcements do not create placeholder cards. The Codex detail sheet
places a discreet **Check Codex resets** link directly below **Account and
connection**, using the same secondary style. It is always available, including
when the overview shows an announcement, and opens the live `codex-resets.com`
site in the in-app browser. A disappearing notice is not confirmation that the
account quota reset.

The app checks the public status endpoint at most every 15 minutes while active,
honors rate-limit backoff, and sends no account credentials. Notices disappear on
fetch failure or after the source data is 30 minutes old. A scheduled announcement
stays visible past its promised time while a fresh feed still lists it as scheduled;
it disappears when the feed confirms a matching reset, removes/cancels the event,
or the user dismisses it. Hints expire at their reported deadline, with a 72-hour
maximum age. Feed status does not establish that a particular account reset.
Dismissal persists for that announcement and clears with Reset All Settings.
This feature does not change quota readings or schedule notifications.

## Authentication and recovery

Codex primarily signs in through an isolated in-app ChatGPT web session. This
supports organization SSO flows that reject Codex device authorization. After
ChatGPT reports a valid session, AIQuota stores the access token, account
identifier, expiry, and session renewal credential in the shared Keychain used by
the app and widget. The temporary WebKit data store is not persisted, and the
widget's access-only compatibility payload excludes both refresh and web-session
renewal credentials.

Device-code sign-in remains available as a fallback. The user may need to enable
device-code authorization on the ChatGPT website under Security and login. The settings button opens
`https://chatgpt.com/#settings/Security` externally via the system URL handler.
The user verified that link in regular Safari; it opened only the homepage in the
in-app browser. The corresponding control may not appear in the ChatGPT iOS app.
The Codex intro prepares and displays a device code. Only tapping **Copy code and
continue** copies it and opens the sign-in modal; preparing a code never launches
the browser automatically. Closing and reopening the same attempt retains its
`SFSafariViewController`, supporting system-browser Apple sign-in, Google sign-in,
and passkeys. Copying the code first lets users paste it even when the keyboard
hides Safari's toolbar. The toolbar action displays the code and the Share menu
offers another copy action. The toolbar extension is a non-UI action with haptic
and accessibility feedback, so copying does not open a blank confirmation modal.
Safari owns the fallback's website credentials and cookies; clearing AIQuota's
connection does not clear Safari's website session. The isolated ChatGPT web-sign-in
session is discarded when its sheet closes; its saved Keychain credential is
removed by disconnect or Reset All Settings.
Closing, copying, and reopening the same attempt have been exercised on the
owner's phone. Face ID, every provider login variant, and the non-UI copy action
still require end-to-end device coverage before release.

Claude uses the existing browser authorization and PKCE grant. The in-app browser
captures a matching HTTPS callback so the user normally does not paste a code.
Safari and manual `code#state` entry remain available when an SSO page cannot
complete in the in-app browser. State must match the current attempt, which
expires after 15 minutes. The app
requests `org:create_api_key user:profile`; it does not request inference scope,
create API keys, send prompts, purchase credits, or redeem resets.

Account connection opens in a sheet from onboarding, Settings, or service details,
with the sign-in browser presented above it. For both Codex and Claude, successful
sign-in and the initial usage check dismiss the connection flow and return to the
updated originating screen. A prior connection does not auto-dismiss a newly opened
account sheet, and failed attempts remain available for retry. Closing the account
sheet returns to its origin without dismissing Settings or onboarding.

These connections use first-party public client identities, not an AIQuota provider
registration. Technical success and TestFlight availability do not establish
provider authorization or App Store approval.

Both app and widgets use one shared Keychain authority and a cross-process lease
around renewal and persistence. Rotated credentials are saved even if the subsequent
usage request fails. Reconnect retains the old credentials and reading until a new
sign-in succeeds. Disconnect explicitly removes the local connection and reading;
it does not revoke authorization at the provider.

Reset All Settings also clears shared refresh cooldowns, saved failure states,
notification preferences, and the reset-banner dismissal. Models return to fresh
setup messaging. A widget refresh after reset cannot recreate a reconnect warning
when credentials are absent. Browser-owned website sessions and system notification
permission are outside the app's local settings reset.

Claude errors distinguish sign-in, renewal, and usage requests. A known
`invalid_grant` renewal response requests reconnection; other HTTP 400 responses
are not assumed to mean expired credentials. Raw response bodies and tokens are
never shown. The original build-7 HTTP 400 did not record its stage, so its cause
was subsequently narrowed to `invalid_scope`; build 13 omits the refresh scope
and the owner confirmed a successful renewal. Continue longer-running field tests.


## Refresh and cached readings

Opening the app checks for fresh usage, with a 15-second automatic-refresh guard.
Settings offers Auto/1/5/10/30 minutes while the app is active. Auto uses five minutes
normally and one minute at 85% usage or above. Unlike the Mac policy, it does not
track changing usage or Mac activity. iOS controls background widget delivery;
a requested five-minute timeline refresh is not a guaranteed interval.

App and widgets preserve the last successful reading and its original timestamp
after failures. Old readings retain normal Lock Screen styling. Reading age and
errors remain available in the app and accessibility descriptions. Missing windows
stay unavailable; no reset is inferred merely because an expected reset time passes.

Quota cards and the reset banner use skeleton loading states. Circular close and
chevron symbols retain circular placeholders, native symbol size, and alignment.
The loading banner disables its actions and is exposed to accessibility as an
updating state.

Shared diagnostic records cover attempts, results, and timeline handoff. They do
not measure when someone looks at a widget or prove exactly when iOS displayed an entry.
There is no CloudKit relay, Mac activity signal, or credential sync in this release.


## Account metadata

Codex plan and balance come from its usage response. Credits convert to USD at
25 credits per dollar, matching the Mac implementation. Foreground refresh also
attempts the credit-usage-events endpoint for monthly spending with a five-second
timeout. Failure leaves quota intact and optional spending absent. Widgets do not
make that additional request.

Claude prefers structured spend using its supplied currency exponent, otherwise
using extra_usage values in the response's native units. Unknown currency is
shown as credits. Claude's plan comes from a separate account-profile lookup on
each successful usage refresh, using the app's browser-connected account. No CLI
installation or local CLI credentials are required. The profile is not cached
independently: upgrades and downgrades replace the previous plan, while failed,
malformed, or unknown profiles show “Not reported” and preserve the quota reading.
Claude balance is not exposed and is not inferred. Optional fields remain backward-compatible with old caches.
The owner has observed Codex metadata and Claude usage credits on the phone;
availability across other plans needs further validation.


## Build and validation

Run from the repository root with the installed Xcode:

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --package-path Packages/MobileAccessCore

DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild \
  -project AIQuota.xcodeproj \
  -scheme AIQuota-iOS \
  -destination 'platform=iOS Simulator,name=AI Quota Access Check' test
```

Choose an available simulator if that local device is absent. Keep signing enabled
for hosted Keychain tests; disabling it causes storage failures.

Home Screen widgets draw their opaque full-color fill in the content layer;
the WidgetKit container is transparent so its system material treatment does not
add a glossy gradient. Tinted/vibrant modes and background removal omit that fill.
Widget content scales from the approved 158×158, 338×158 and 338×354 canvases to
preserve the dial and inset proportions across device widget sizes.
Compact widget labels default to **Codex** or **Claude**. Enable **Use account
names** in a widget's configuration to use the longer account label instead.
This applies to Home Screen tiles and Lock Screen labels; account selection
and the full account identity in accessibility descriptions are preserved.
Tapping any widget opens the app overview, including individual account tiles
and all Lock Screen widgets.
The rectangular single-account Lock Screen widget copies the styling in
October 22's `a82fbdb`: 14pt regular service title, 14pt medium usage/reset
text, 60pt dial frame, 2pt gap and the historical 1pt final-row offset.
Its dial geometry remains independent of Home Screen/circular widgets.
Multi-account widgets default to **App order**, matching the overview's saved
account order across sizes. Leave **Accounts** empty to include all accounts,
or select a subset; the subset follows the same app order. Drag overview cards
or use **Settings → Account order** to move accounts, including across services.
Saving an actual order change requests a refresh of the Accounts widgets; iOS
controls when the new timeline appears.

Optional **Closest to a limit** sorts by the highest reported usage, with ties
following app order. **Selection order** retains the widget's selected list.
Existing stored `closestToLimit` and `asListed` choices keep their behavior;
`asListed` is now labeled Selection order. An existing widget that saved the old
default may need **Edit Widget → Order → App order** once. Account IDs and saved
subsets remain unchanged, including reconnect entries for removed selections.
Apple owns the widget editor and its collection controls; the app's reorder
screen provides move handles and accessibility actions independently of those
system controls. Compact budget captions show the two amounts on separate lines
while accessibility descriptions keep the full spent/limit explanation.

**Accounts · Two rows** is an additional large Home Screen widget. Its single
surface contains two horizontal account rows, each with a full dial, service,
plan/account label, reset details, and available Codex history. It shows the first
two accounts in the configured order, with each row opening that account. Choose
a Codex and a Claude account in Edit Widget to show one of each service. Existing
Account and Accounts widgets keep their layouts and saved configuration.

Widget account choices begin with Codex or Claude. A real friendly label or
email is added only when multiple connections need distinguishing. Generic
numbered account labels and opaque identifiers stay hidden. If saved metadata
cannot distinguish connections, the picker prompts “Name in AIQuota”; it keeps
their distinct internal identities and existing selections.

`WidgetHostedLayoutFlowTests` captures all three Account sizes through SpringBoard,
using the app's demo data. Run it only on a dedicated English-language simulator
whose name begins with `AIQuota Integration Check`; it changes that simulator's
Home Screen. The widget unit target also checks all six Account/Accounts layouts
at reference and larger host sizes.

## TestFlight release workflow

There are two builds, and `release` and `archive` make you name one:

- `--for me`: the owner's own build, with the real Claude and OpenAI logos. It goes
  up as **TestFlight Internal Only**, which Apple won't accept for App Review.
- `--for app-store`: the generic mark. This is the only build to submit for review.

See [real logos and the generic mark](../docs/service-logos.md).

From the active worktree, run `python3 scripts/testflight.py release --for me`, or
`python3 scripts/testflight.py release --for app-store --wait 0`.
The command checks App Store Connect for this iOS version, advances and synchronizes
all app/widget build settings, archives, and uploads. With `--wait 0`, it checks
processing status once and exits without polling for internal TestFlight availability.
For routine deploys, report the upload result and let the owner test via TestFlight;
do not run follow-up availability checks unless requested. Omitting `--wait 0`
opts into waiting up to ten minutes. Leave it out for `--for me`: that command fails
until Apple confirms the build is internal only, and says how to check again. The command never submits an App Store or external beta review.
Review and test changes before running it. Python 3, `cryptography`, and XcodeGen are required. iOS version/build settings live in
`iOS/project.yml`; the script updates only iOS targets in the shared project.

Credentials come from `ASC_KEY_ID`, `ASC_ISSUER_ID`, and optional `ASC_KEY_PATH`,
or the existing local `~/.appstoreconnect/sendmoi.env` configuration. Override that
file with `ASC_ENV_FILE`. Credentials are never written into the repository.

Other commands:

- `python3 scripts/testflight.py preflight`: read-only live build-number check.
- `python3 scripts/testflight.py archive --for app-store`: number and archive without uploading.
- `python3 scripts/testflight.py upload --run /absolute/release/directory`: upload a completed, unsubmitted archive.
- `python3 scripts/testflight.py status --run /absolute/release/directory --wait 0`: check Apple processing and internal beta availability without rebuilding/uploading.

Release records and logs live in `~/Library/Logs/AIQuota/TestFlight/`; archives live
in Xcode's standard Archives directory so Organizer can find them. The printed
release directory is the value for `--run`. A shared Git lock prevents concurrent
script runs across worktrees. Upload preserves the selected build number rather
than letting export silently renumber it.

If upload fails or is interrupted, use `status` first. The record deliberately
blocks another upload attempt because delivery may already have occurred. Inspect
the upload log and App Store Connect before manually recovering an ambiguous run.
A processing timeout preserves the release record and can be followed with `status`.
Failed archives can be rebuilt by a new release command, using a new build number.


Use a command-local `PATH=/usr/bin:/bin:/usr/sbin:/sbin` for distribution. Apple's
rsync can otherwise launch a Homebrew subprocess that rejects its extended-attributes
option, producing Organizer's **Copy failed** error. An archive need not be rebuilt
for that packaging error.

Xcode may also report a missing Apple account token. Reauthenticate the account for
Organizer uploads, or use an existing authorized App Store Connect API key through
xcodebuild's authentication options. Never place keys or tokens in this repository.


The app declares app-local UserDefaults access with CA92.1 in
`PrivacyInfo.xcprivacy`. App Store privacy answers are a separate submission task.

The browser toolbar action uses a bundled action extension with a separate Keychain
access group containing only the current device code and its expiry. Account tokens
are not accessible to that extension. Codes expire after 15 minutes and are cleared
when the sign-in attempt ends. The TestFlight script validates both bundled extensions.

## Allowance-first service details

Codex and Claude detail sheets begin with the provider and reported plan, a native
gauge, and each reported allowance's used percentage and reset time. The purple
card grows with its content and stacks at accessibility text sizes. Missing
windows are omitted; missing readings and unconfirmed resets are explicit.
Refresh retains existing values, with allowance freshness updating every 30 seconds.
Codex model/app breakdowns have separate history freshness and saved/unavailable
states. Nonzero extra usage appears below allowance; zero usage remains hidden.
Account access, native sheet controls, and the Codex reset link remain available.
This first pass does not introduce a new daily history chart.

## Free plans and variable allowance windows

The overview, service details, widgets, and alert copy use each returned window's
actual duration. A sole weekly or monthly allowance occupies the primary gauge;
missing windows are omitted rather than displayed as zero. Long-range reset
estimates include a calendar date. The persisted `weekly` field and notification
preference keys are retained for compatibility, but the long-window field can
also contain a monthly allowance.

A free Codex account was observed returning 4% usage while its provider dashboard
showed a monthly allowance with 96% remaining. A free Claude account was also tested: the current Claude Code authorization
flow stops at a provider page requiring Max or Pro. Free Claude accounts therefore
cannot connect through this flow. Supporting a single Claude quota window in the
model does not bypass that provider restriction.

Single-window gauges use a wider track and compact duration labels (`m` for a
monthly allowance), while reset text and accessibility labels retain the full
meaning. The overview omits daily history until positive usage is reported. It
starts at the first usage day within the returned 30-day range and fills fixed
slots from left to right, preserving subsequent zero days and unreported gaps.

## Codex analytics detail

Round 05 replaces the repeated detail rings with reported allowance progress
rows and separate 7/30-day usage-credit cards. Daily totals, model attribution,
and app attribution use the existing daily history feed. A category opens its
own trend; chart selection and expandable daily readings expose day values.
Missing dates and missing attribution remain unavailable rather than zero.
Quiet refresh retains values and quota/history freshness remain independent.

The Settings reference's weekly feature-period history, plugin calls, skills,
and message counts have no verified feed in this integration and are omitted.
Usage credits include plan usage; monetary extra usage remains separate and
zero spending is hidden. Claude detail is unchanged by this iteration.

## Demo and App Review access

Choose **Try demo** from the welcome screen or Settings to explore labeled sample usage, Codex history, provider details, and widgets without signing in. **Exit demo** restores the normal account flow. Samples are generated in memory and do not overwrite saved accounts or usage. Guided Setup remains available in demo mode with separate, temporary progress. See [App Review access](docs/APP_REVIEW_ACCESS.md) for the live test-mailbox and Google backup-code instructions.

## Quota pace forecasts

The live iPhone/iPad overview shows an eligible before-reset warning beneath reset
announcements, using the same on-device estimator as Mac. It uses the current
quota reading and existing service-provided daily history. Forecasting does not
collect or persist quota observations, add network requests, or use an LLM.
The existing graph cache remains a snapshot of service history. Upgrades delete
the former pace-observation store and preserve only current-window dismissals.

Codex weekday patterns use 28 complete provider UTC days, with the latest week
held out to check whether weekday weighting beats a simple average. Each person's
pattern can favor any days, including weekends. Missing days remain unknown.
Daily history cannot identify working hours or night shifts: partial days are
conservatively bounded rather than assigned an assumed hourly schedule. This can
suppress a warning when there is too little complete-day evidence before reset.
Tokens/credits supply relative timing weights, never a conversion to quota percent.

Without a reliable matching daily pattern, a clearly labelled period-average
estimate uses the current reading and actual provider window duration. Five-hour
windows always use that average. A verified identity, known plan, fresh reading,
and real reset are required; budget-only monthly responses with no period duration
are omitted. Personal Claude quotas currently use the average because available
Enterprise daily spend is organization-scoped. Warnings require projected usage
at least 10% beyond the allowance; no exact exhaustion time is claimed.

This can work on first installation when the provider period is already underway:
at least 30 minutes for a five-hour window or one day for a weekly/monthly window.
Dismissal lasts for that account's current reset window. Reconnect/removal clears
its dismissal preferences. Account identities and histories never mix.
