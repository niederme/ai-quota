# AIQuota

Native apps for monitoring AI coding quota on Mac, iPhone, and iPad. Track
[OpenAI Codex](https://openai.com/codex) and [Claude Code](https://claude.ai)
with paired gauges for five-hour and seven-day allowances.

AIQuota 2.1 is available now: get it for iPhone, iPad, and Mac on the
[App Store](https://apps.apple.com/app/id6760764285), or
[download it directly for Mac](https://github.com/niederme/ai-quota/releases/latest/download/AIQuota.zip).
More at [aiquota.app](https://aiquota.app).

[![Download on the App Store](https://img.shields.io/badge/App%20Store-iPhone%20%C2%B7%20iPad%20%C2%B7%20Mac-black?logo=apple)](https://apps.apple.com/app/id6760764285)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black?logo=apple)
![iOS 17+](https://img.shields.io/badge/iOS%20%26%20iPadOS-17%2B-black?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6.0-orange?logo=swift)

![AIQuota 2.0 on Mac and iPhone, with a card for each connected Codex and Claude account](marketing/readme-hero.png)

## Features

- See Codex and Claude usage together, or connect just the service you use.
- Keep work accounts alongside your own: AIQuota supports enterprise accounts
  from your company, and more than one account per service. Rename accounts and
  reorder their cards. Signing in to an account that is already connected adds nothing.
- See Claude's Fable-only weekly limit beside the five-hour and seven-day
  allowances, on cards, widgets, and the Lock Screen.
- Follow up to a year of Codex activity in a daily heatmap on each Codex account.
- Get a dismissible notice when Codex announces or hints at a usage reset.
- Check reset times, plan information, and available spending or credit details.
- Keep usage visible with widgets and alerts at a usage threshold you choose
  (90% by default).
- Get started with guided onboarding and choose how often usage refreshes.
- Use it in English, German, French, Spanish, Brazilian Portuguese, Japanese, or
  Korean, in System, Light, or Dark appearance.
- See when a reading was last updated and when an account needs attention.

Available quota windows and account details depend on what each provider reports.
Background widget updates are scheduled by the operating system.

## Mac

AIQuota lives in the menu bar, with a sheet of account cards, desktop widgets,
and alerts. Requires macOS 15 (Sequoia) or later and an account with access to Codex
or Claude Code, including supported enterprise accounts.

Get it from the [Mac App Store](https://apps.apple.com/app/id6760764285), which
keeps it up to date for you. To install the direct download instead, which
updates itself:

1. Download `AIQuota.zip` from the [latest release](https://github.com/niederme/ai-quota/releases/latest).
2. Unzip and move **AIQuota** to Applications.
3. Launch AIQuota and follow guided setup to connect your accounts.

The menu-bar sheet shows a card for each connected account, with its dial,
reset times, and (for Codex) the one-year activity graph. The sheet is
translucent plum glass that lets the desktop show through, with a purple glow
and a bright rim on its edge, and adapts to light and dark appearance. Captions
on it are near-white in dark and deep plum in light so they stay readable over
any desktop; purple stays on the rings. The menu
bar itself shows gauges for the first two accounts by default; open an account
in Settings to choose whether its gauge appears there. Drag accounts in
**Settings → Accounts** to reorder their cards. Opening a Codex card shows its
daily, by-model and by-app usage charts, for every connected Codex account.
A Claude card shows credits used this month once there are any.

Settings has four panes: **General** (launch at login, refresh interval, updates,
privacy, troubleshooting, and reset), **Accounts**, **Notifications**, and
**About**. On Mac, usage alerts follow the original connection for each service.

On Mac, the Claude account's **Reuse Claude Code Keychain credentials** toggle in
**Settings → Accounts** is an
optional, default-off shortcut to Claude Code's saved sign-in. AIQuota only reads
it when access is available without a macOS permission prompt. If access is
unavailable, use Claude sign-in in AIQuota. Turning reuse off prevents subsequent
use of credentials cached from that Keychain item. Existing file-based credentials
and web sessions are unaffected. This setting does not change iPhone/iPad sign-in.

Desktop widgets include small single-service gauges, medium single-service or
paired layouts, and a large two-service overview. The paired and large widgets
let you choose which Codex and which Claude account they show in Edit Widget;
left empty, they show your first account of each. The Accounts widgets show
up to four accounts you choose in Edit Widget (medium and large), or two
accounts with their reset times (large). If a widget stays stale after
an update, removing and re-adding it can clear its cached state.

## iOS

AIQuota for iPhone and iPad is on the
[App Store](https://apps.apple.com/app/id6760764285). It requires iOS or iPadOS 17
or later.

The app includes independent Codex and Claude sign-in, multiple accounts per
service, guided onboarding, Home Screen and Lock Screen widgets, refresh
controls, and per-account alerts. In **Settings → Accounts** you can add, rename,
and remove accounts and pick the widget default; drag cards on the overview to
reorder them. Each Codex card includes a full-width one-year activity heatmap
that matches the Mac palette.
Codex sign-in uses one **Copy code and continue** action and retains the browser
when you close and reopen the same attempt. **Reset All Settings** clears local
connections, cached usage, and preferences so setup starts fresh.

A dismissible notice highlights current Codex reset announcements and hints,
with details from [Codex Resets](https://codex-resets.com/) opening in the app.
These notices are separate from your account's actual quota and do not send
notifications. Cards share the same Liquid Glass treatment and show skeletons
while refreshing.

Connections are stored on the device. Device testing continues for session
recovery, background refresh, accessibility, and notification delivery.
The native launch screen places the icon’s standalone artwork on a light/dark purple gradient.
See the [iOS v1 handoff](iOS/docs/IOS_V1_HANDOFF.md) for the saved next steps.

## Understanding usage

The outer gauge shows the five-hour window when reported; the inner gauge shows
the weekly window. Unreported values remain unavailable rather than appearing as
zero usage.

When Claude reports a Fable-only weekly limit, it appears as a thin track
inside the seven-day ring, with a tick at its cap. Once Fable is the closest
limit, the dial and captions name it, and the seven-day alert covers it too.

Claude usage credits are shown separately from plan allowances. AIQuota displays
the reported monthly spending total without inventing a breakdown by model or
usage type. Account details vary by provider and plan.

## Development

The apps share an Xcode project with separate Mac and iOS schemes.

- [Build from source and release the Mac app](docs/development.md)
- [iOS development, testing, and TestFlight releases](iOS/README.md)
- [Website previews and deployment](docs/website-development.md)
- [Roadmap and validation priorities](docs/roadmap.md)
- [Design references and HTML prototypes](prototypes/README.md)
- Design systems for the [apps](https://github.com/niederme/design-systems/tree/main/aiquota-app-design-system) and the [website](https://github.com/niederme/design-systems/tree/main/aiquota-website-design-system), kept in the design-systems repo and used in Claude Design

## Localization

The Mac app, iOS app and widgets ship in English plus German (`de`), French
(`fr`), Spanish (`es`), Brazilian Portuguese (`pt-BR`), Japanese (`ja`) and
Korean (`ko`). English is the source language. Never translate AIQuota,
Claude, Claude Code, Codex, ChatGPT, OpenAI, Anthropic or plan names.

### String Catalogs

Every user-facing string lives in a String Catalog (`.xcstrings`). Edit the
catalogs in Xcode, or keep Xcode's JSON formatting when you edit them by script.

| Catalog | Covers |
| --- | --- |
| [`AIQuota/Resources/Localizable.xcstrings`](AIQuota/Resources/Localizable.xcstrings) | Mac app |
| [`AIQuotaWidget/Resources/Localizable.xcstrings`](AIQuotaWidget/Resources/Localizable.xcstrings) | Mac widgets |
| [`iOS/App/Localizable.xcstrings`](iOS/App/Localizable.xcstrings) | iOS app |
| [`iOS/Widget/Localizable.xcstrings`](iOS/Widget/Localizable.xcstrings), [`InfoPlist.xcstrings`](iOS/Widget/InfoPlist.xcstrings) | iOS widgets and the widget extension's display name |
| [`iOS/CopySignInCode/Localizable.xcstrings`](iOS/CopySignInCode/Localizable.xcstrings) | Copy Sign-In Code action |
| [`Packages/AIQuotaKit/.../Localizable.xcstrings`](Packages/AIQuotaKit/Sources/AIQuotaKit/Resources/Localizable.xcstrings) | Shared Mac strings: reset captions, notifications, budgets |
| [`Packages/MobileAccessCore/.../Localizable.xcstrings`](Packages/MobileAccessCore/Sources/MobileAccessCore/Resources/Localizable.xcstrings) | Shared iOS strings: reset captions, widget text, Codex reset banner |
| [`marketing/AppStoreScreenshots.xcstrings`](marketing/AppStoreScreenshots.xcstrings) | App Store screenshot headlines and descriptions (not built into the app) |

Writing strings:

- Use `String(localized:)` (with `bundle: .module` in the Swift packages, which
  both declare `defaultLocalization: "en"`) and give every string a translator
  comment that says where it appears and how much room it has.
- Format dates, amounts and currencies with Foundation format styles and the
  user's locale, never a fixed English pattern. Use catalog plural variants
  instead of building "1 day" / "2 days" in code.
- Window keys (`5h`, `7d`) and monthly keys (`28d`, `30d`, `31d`) stay English
  in code as identifiers. Show them through `WindowKeyText`
  ([MobileAccessCore](Packages/MobileAccessCore/Sources/MobileAccessCore/WindowKeyText.swift)),
  which localizes them at display time.

When you add or change a string, build the scheme in Xcode so it extracts the
string into the catalog, then add all six translations before merging.
`xcodebuild -exportLocalizations` doesn't work on the full project, because the
Store targets share product names with the direct-distribution ones.
Untranslated keys fall back to English at runtime. The catalogs are the
translation memory: reuse an existing translation of a term before writing a
new one.

### Translating with Lochness

[Lochness](https://github.com/ronyfadel/lochness) looks strings up in Apple's
own macOS and iOS translations, so standard terms (Settings, Sign In, Widgets,
Lock Screen) match the system. For the launch it matched Apple's wording for
720 of 791 strings; the rest were translated by hand. Apple's wording is a
suggestion, not a rule: "Working", "Weekly" and "Credits" mean something
different in AIQuota than in Apple's strings.

It runs on a Mac only: it builds a local database from the Mac's own system
translations and the installed iOS simulator runtime. Set the languages on the
first scan; to change them later, purge and scan again.

```bash
pipx install git+https://github.com/ronyfadel/lochness
sudo xcodebuild -runFirstLaunch      # after an Xcode update, or simctl hangs
lochness scan --langs de-DE,fr-FR,es-ES,pt-BR,ja-JP,ko-KR
lochness suggest iOS/App/Localizable.xcstrings -p iOS -l de,fr,es,pt-BR,ja,ko --only-missing -o suggestions.json
lochness check AIQuota/Resources/Localizable.xcstrings -p macOS -l de,fr,es,pt-BR,ja,ko
lochness status                      # where the database is and how big it is
lochness purge                       # delete the database when you're done
```

The database is about 0.6 GB for these six languages and lives in
`~/Library/Application Support/lochness/`. Nothing from it ships in the app, so
purge it between translation passes and scan again next time.

### Checking layouts

German and French run longest, and Japanese and Korean wrap differently, so
check new UI in all six languages before merging. Run a scheme with
`-AppleLanguages "(de)" -AppleLocale de_DE` (or set the App Language in the
scheme's Run options). The smallest screens to check are iPhone SE and the
outer display of a foldable iPhone. Widgets, dials and the onboarding bottom bar
are the tightest spots.

### Website

[aiquota.app](https://aiquota.app) is in the same seven languages. Edit
the English pages only, then run `python3 scripts/build-site-translations.py`;
the translations are in `scripts/site-translations/<lang>.json`, keyed by the
English text. See [Website previews and deployment](docs/website-development.md).

### App Store screenshots

Screenshot copy comes from
[`marketing/AppStoreScreenshots.xcstrings`](marketing/AppStoreScreenshots.xcstrings);
text that appears inside the app comes from the shipping catalogs above.
New screenshot translations stay marked `needs_review` in that catalog until a
reviewer signs off. Check German headlines for long words, and break Japanese
and Korean headlines by hand, never inside a word. The
[App Store artwork guide](marketing/App%20Store/README.md) covers the Figma
frames, locale folders, and export checks for screenshots and promotional artwork.

## Anonymous usage analytics

Optional usage sharing is off by default. **Share anonymous usage data** appears
in Settings (General → Privacy on Mac, Privacy on iOS) and guided setup, with matching consent copy on Mac and
iOS. It reports app activity and setup events without sending prompts,
credentials, account identifiers, or quota readings. iOS demo activity is excluded,
and Reset All Settings revokes consent.

The iOS integration and shared `ios` / `macos` event tags were merged in
[PR #67](https://github.com/niederme/ai-quota/pull/67). iOS delivery was verified
in Firebase DebugView on September 22, 2026; this verification did not ship an
app release. The changes shipped to users with AIQuota 2.0.

Historical Mac events remain intact but are not retroactively platform-tagged.
A combined historical and newly tagged Mac report remains unresolved. See the
[analytics setup and reporting notes](iOS/README.md#anonymous-usage-analytics)
for configuration, validation, and reporting limitations.

## Support

Report problems or request features in [GitHub Issues](https://github.com/niederme/ai-quota/issues).
For downloads and release notes, visit [aiquota.app](https://aiquota.app).

## License

MIT with [Commons Clause](https://commonsclause.com). Free to use, modify, and
distribute. Commercial or proprietary use is not permitted.
