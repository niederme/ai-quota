# App Store Connect listing copy

Text for the App Store Connect product page, one file per language. Each field is a code block you can copy straight into App Store Connect, with its length against Apple's limit.

| Language | App Store Connect language | iOS | macOS |
| --- | --- | --- | --- |
| English (`en`) | English (U.S.) | [en.md](iOS/en.md) | [en.md](macOS/en.md) |
| German (`de`) | German | [de.md](iOS/de.md) | [de.md](macOS/de.md) |
| French (`fr`) | French | [fr.md](iOS/fr.md) | [fr.md](macOS/fr.md) |
| Spanish (`es`) | Spanish (Spain) | [es.md](iOS/es.md) | [es.md](macOS/es.md) |
| Brazilian Portuguese (`pt-BR`) | Portuguese (Brazil) | [pt-BR.md](iOS/pt-BR.md) | [pt-BR.md](macOS/pt-BR.md) |
| Japanese (`ja`) | Japanese | [ja.md](iOS/ja.md) | [ja.md](macOS/ja.md) |
| Korean (`ko`) | Korean | [ko.md](iOS/ko.md) | [ko.md](macOS/ko.md) |

File names follow the app's String Catalogs. The English file is the source. Change it first, then update every translation.

## Platforms

Name and Subtitle live under App Information and are shared by the iOS and macOS listings. Promotional Text, Description and Keywords belong to each platform's version. The `iOS` folder holds the iPhone and iPad copy, and `macOS` holds the Mac copy, which leads with the menu bar and desktop widgets and leaves out demo mode and the Lock Screen. Keep the shared Name and Subtitle identical in both folders.

App Review Information (sign-in, contact and notes) is not localized and stays out of this repository.

## Limits

| Field | Limit |
| --- | --- |
| Name | 30 characters |
| Subtitle | 30 characters |
| Promotional Text | 170 characters |
| Description | 4,000 characters |
| Keywords | 100 bytes, comma-separated, no spaces |

Keywords are counted in UTF-8 bytes, the stricter reading. A Japanese or Korean character takes 3 bytes, so those lists hold about 35 characters. Words that already appear in the Name or Subtitle are left out of Keywords, because the App Store indexes them already.

## Terminology

Translations reuse the wording of the shipping String Catalogs and the [campaign catalog](../AppStoreScreenshots.xcstrings) used on the localized screenshots. Examples: German uses “du”, “Account”, “Kontingent” and “Mitteilungen”; Spanish and Portuguese use “cuota” and “cota”; Portuguese uses “renovação” for a reset; Japanese uses 利用枠 for the allowance; Korean uses 사용 한도 and 초기화. AIQuota, Claude, Codex, OpenAI and Anthropic are never translated.

The app's Spanish follows Spain (“Ajustes”, “Mantén pulsada”), so the Spanish file goes in Spanish (Spain). The listing avoids Spain-only words, so the same text can also be pasted into Spanish (Mexico) for Latin American storefronts.

## Where a limit forced a trade-off

- **German Name**: “AIQuota – Claude- & Codex-Nutzung” is 33 characters. The listing uses “AIQuota für Claude & Codex” and puts “Nutzung” in Keywords.
- **Spanish and Portuguese Names** use a colon instead of the dash to fit 30 characters: “AIQuota: uso de Claude y Codex”, “AIQuota: uso do Claude e Codex”.
- **Subtitles**: German, Spanish and Portuguese are shorter than the screenshot headline. Spanish and Portuguese read “Your limit, without losing the rhythm”.
- **Promotional Text**: on iOS, French, Spanish and Portuguese say “widgets” without naming the Home Screen and Lock Screen, and German says “Mitteilungen” without “Push”. On macOS, French and Spanish say “widgets” without “desktop”.
- **“Clear and tinted appearances”** is translated descriptively. A native speaker should check it against iOS's own labels for those widget styles.
