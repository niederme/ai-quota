# Real logos and the generic mark

The App Store version uses AIQuota's own mark for both services. The owner's build and the direct Mac download show the services' logos. Both come from the same code.

| Build | How to make it | Service icons |
| --- | --- | --- |
| iPhone/iPad, for the owner | `python3 scripts/testflight.py release --for me` | Real Claude and OpenAI logos |
| iPhone/iPad, App Store | `python3 scripts/testflight.py release --for app-store` | Generic mark |
| Mac, direct download | `AIQuota-macOS` scheme, then `scripts/release.sh` | Real logos |
| Mac, TestFlight and App Store | `AIQuota-macOS-TestFlight` scheme | Generic mark |

Everything else is shared, so a fix lands in all four.

## What differs in the owner's iPhone and iPad build

- The Claude and OpenAI logos in the app and widgets.
- Lock Screen labels lead with the account's name or plan ("Work", "Pro"), since the logo already says which service it is.
- The sign-in share action is called "Copy Codex sign-in code".

## How the logos stay out of the App Store

- The artwork is in one place, `Branding/ServiceLogos.xcassets`. Views ask `ServiceMark` for a name and never name a logo themselves.
- The Mac store targets don't reference that catalog. The iOS targets exclude `ServiceLogos.*` in every configuration except `ReleasePersonal`, so forgetting to choose gives the generic mark.
- `scripts/testflight.py` opens the finished archive and stops if a store build contains a logo, or if the owner's build is missing one. `scripts/verify-mac-distribution.py` does the same for a built Mac app. `scripts/release.sh` runs it for the direct download; run it by hand for a store archive.
- `python3 scripts/tests/test_service_logos.py` checks the source and the Xcode project. `testflight.py` runs it before each archive. Run it yourself after `xcodegen generate`.

## How the owner's build stays out of App Review

`--for me` uploads with Apple's **TestFlight Internal Only** setting. Apple [says](https://developer.apple.com/help/app-store-connect/test-a-beta-version/add-internal-testers/) those builds can only go to internal tester groups and can't be submitted for external testing or to customers. They show "Internal" under the build number in App Store Connect. The upload command fails until Apple confirms that, and a missing answer counts as unconfirmed. External testing, unlike internal testing, can need Apple's beta review.

What this can't prevent:

- Archiving `AIQuota-iOS-Personal` in Xcode and choosing **App Store Connect** instead of **TestFlight Internal Only** in Organizer. That upload could be submitted. Use the script.
- Other internal testers getting it. A group with automatic distribution receives every build.

## Same app, not a second one

The owner's build has the same bundle identifiers, so accounts, saved readings and widgets carry over. The cost is that a phone holds one or the other, never both. A second app would need its own App Store Connect record, identifiers, app group and keychain groups, and a fresh sign-in and widgets.

Two things follow from sharing one app:

- **Order:** build numbers are shared and TestFlight offers the highest one. After an App Store upload, run `--for me` again so the owner's devices move back to the logos. Turning off Automatic Updates for AIQuota in TestFlight prevents a swap in between, but then each new build has to be installed by hand.
- **Version:** once Apple approves a version, it takes no more uploads under that number. Raise `MARKETING_VERSION` in `iOS/project.yml` before the next build of either kind.
