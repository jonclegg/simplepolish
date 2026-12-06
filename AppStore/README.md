# SimplePolish on the App Store

Everything the App Store submission needs that can live in the repo, plus the
steps only the account holder can do in App Store Connect.

```
AppStore/
  metadata/en-US/     name, subtitle, description, keywords, URLs, copyright (paste into App Store Connect)
  review-notes.txt    App Review Information > Notes
  screenshots/        iPhone 6.9" screenshots (1320 × 2868), in upload order, taken on the
                      iPhone 17 Pro Max simulator; Polish in 2-polished.png is real model output
scripts/release-appstore.sh   archive, export and upload
```

## What's already in the app

| Requirement | Where |
| --- | --- |
| Bundle IDs `com.jonclegg.SimplePolish`, `com.jonclegg.SimplePolish.Keyboard`, App Group `group.com.jonclegg.SimplePolish` | `project.yml`; already registered (the dev builds use them) |
| Export compliance: `ITSAppUsesNonExemptEncryption = false` | `project.yml` (app Info.plist) |
| Privacy manifests (UserDefaults, file sizes; no tracking, no data collected) | `App/PrivacyInfo.xcprivacy`, `Keyboard/PrivacyInfo.xcprivacy` |
| Asks before the first 1.8 GB download, with the size (guideline 4.2.3) | `SetupRows` in `App/SettingsView.swift` |
| The keyboard survives text boxes with no document ID (it crashed in Messages, which review would hit at once) | `optionalDocumentIdentifier` in `Keyboard/KeyboardModel.swift` |
| 1024 × 1024 icon, no alpha | `App/Assets.xcassets/AppIcon.appiconset` |
| Apple Distribution certificate | in this Mac's keychain (`Apple Distribution: Jonathan Clegg (22CTWHGWQQ)`) |

## Checklist: only Jon can do these

In order. Nothing here has been done yet.

1. **Agreements.** [App Store Connect](https://appstoreconnect.apple.com) >
   Business: accept the latest Program License Agreement if a banner asks.
   A free app needs no Paid Apps agreement, bank or tax forms.
2. **Create the app record.** Apps > + > New App: platform iOS, name
   `SimplePolish` (if taken, try `SimplePolish: Dictate & Fix`), primary
   language English (U.S.), bundle ID `com.jonclegg.SimplePolish`, SKU
   `simplepolish-ios`, full access. The keyboard needs no record of its own;
   it ships inside the app.
3. **EU trader status.** App Store Connect asks whether you are a trader under
   the EU Digital Services Act before the app can be sold in the EU. A free
   app with no business behind it can declare non-trader; declaring trader
   publishes your address and phone number on the EU store page.
4. **App Information:** category Productivity (secondary Utilities);
   content rights: "does not contain, show or access third-party content";
   age rating questionnaire: answer **None / No** to everything (no
   user-generated content, no web browsing, no messaging, no ads, no gambling,
   no medical content), which gives **4+**.
5. **Pricing and Availability:** Free, all countries (or leave out the EU if
   you'd rather not answer step 3).
6. **App Privacy:** Privacy Policy URL from `metadata/en-US/privacy_url.txt`,
   then Get Started > "No, we do not collect data from this app". The
   nutrition label then reads **Data Not Collected**. (The one-time model
   download sends only the ordinary request a web browser would, and the app
   keeps nothing from it.)
7. **Version 1.0 page:** paste the files in `metadata/en-US/`
   (promotional text, description, keywords, support and marketing URLs,
   copyright), drop in the screenshots from `screenshots/iphone-6.9/` in
   filename order, and under App Review Information turn **Sign-in required
   off**, add your contact details, and paste `review-notes.txt` into Notes.
8. **Make an App Store Connect API key** for uploads, if neither key in
   `~/.appstoreconnect/private_keys/` is one: Users and Access > Integrations >
   Team Keys > +, role App Manager. Note the Key ID and the Issuer ID shown
   above the list.
9. **Say go** for the upload (below). Then, once the build has processed:
   pick it under Build on the 1.0 page, answer the export compliance question
   if asked (it won't be, the Info.plist already says no), and **Add for
   Review > Submit**.

The wooten-labs.com pages these URLs point at (`/simplepolish/`,
`/simplepolish/privacy/`, `/simplepolish/support/`) returned 404 on
2026-12-05. They must be live before submitting: App Review opens both.

## Upload (after Jon says go)

```bash
./scripts/release-appstore.sh export
```

Archives Release and builds the App Store `.ipa` locally. Xcode creates the
two App Store provisioning profiles (app and keyboard) in the developer
account here; `archive` alone only uses the development profiles the dev
builds already made. A clean way to check
signing before uploading anything.

```bash
ASC_KEY_ID=<key id> ASC_ISSUER_ID=<issuer id> ./scripts/release-appstore.sh upload
```

Uploads to App Store Connect. Run it from an up-to-date `main` (the script
refuses other branches). The build shows under TestFlight once Apple
processes it (10–30 minutes, with an email). Install it from TestFlight on a
phone first; it's the exact binary review gets. The build number is main's commit
count, so each upload must come from a newer commit on main; bump `MARKETING_VERSION`
in `project.yml` for each version after 1.0 is released.

## Where review is likely to push back

Ranked by how likely each is to cause a rejection, with what the notes already
say about it.

1. **The keyboard opens the app to record** (guideline 4.4.1: keyboards must
   not "launch other apps besides Settings"). It opens only its own app, only
   when you tap Record, because keyboards can't use the microphone. Other
   dictation keyboards on the store work the same way, and `review-notes.txt`
   explains it. The way the keyboard opens the app (walking the responder
   chain to `UIApplication`) is a common pattern but not an official API. If
   review rejects it, the fallback is a Record button that tells you to open
   SimplePolish yourself.
2. **The keyboard does nothing without Full Access** (4.4.1: keyboards should
   "remain functional without requiring full access"). Every action needs the
   models in the shared App Group, which iOS only allows with Full Access. The
   keyboard says how to turn it on and keeps the next-keyboard key. If review
   insists, the fix is code work: let the keyboard type a plain letter layout
   without Full Access.
3. **The keyboard has no letter keys** (4.4.1: "provide keyboard input
   functionality"). Record and Polish type text into the field, which is the
   keyboard's input. The same fix as 2 would answer this too.
4. **The 1.8 GB download** (4.2.3). Handled: the app now shows the size and
   waits for a tap before downloading.
5. **iPad.** The app is iPhone-only, but review sometimes runs iPhone apps on
   an iPad. Nothing iPhone-specific should break there; worth one look on an
   iPad simulator before submitting.

## Mac App Store: keep the Mac app as a direct download

**Recommendation: don't put the Mac app in the Mac App Store now.** Keep
notarized direct downloads (`Mac/scripts/release-macos.sh`).

Every Mac App Store app must run in the App Sandbox. The Mac app works by
watching the keyboard everywhere and typing into other apps:

- It catches the dictation key with an *active* event tap
  (`HotkeyMonitor.swift`, `.defaultTap`), which swallows the key so the other
  app doesn't see it. A sandboxed app can use a *listen-only* tap (with the
  Input Monitoring permission), but not one that swallows keys.
- It reads the caret position and the focused text field in other apps
  through the Accessibility API (`CaretLocator.swift`) and pastes by posting
  ⌘V (`TextInserter.swift`). Posting keystrokes can work in the sandbox since
  macOS 10.15, but App Review decides case by case whether to allow
  Accessibility use, and apps that drive other apps are often turned away.
- Its model folders, WhisperKit and FluidAudio caches would move into the
  sandbox container, and it would need the network entitlement.

So a Mac App Store version means reworking the hotkey and the insert path,
then risking a rejection over Accessibility anyway. The iPhone app gets the
store presence; the Mac app's download link can sit on the same wooten-labs.com
page.
