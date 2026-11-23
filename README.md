# SimplePolish

An iPhone keyboard with two buttons:

- **Record** turns what you say into clean text and types it.
- **Polish** cleans up everything in the text box, typed with any keyboard.

**Undo** takes back the last Record or Polish. The app keeps a **History** of
every Record and Polish, with the before and after. Everything runs on the
phone.

## How it works

- **Record:** iOS doesn't let a keyboard use the microphone, so Record opens
  the SimplePolish app, which starts recording. Tap Stop, then tap ◀ in the
  top-left corner to go back. The app turns the speech into text with
  Parakeet V3 (the Mac app's default speech model) and hands it to the
  keyboard, which cleans it up with S1-mini by Superwhisper and types it.
- **Polish:** the keyboard reads the whole text box, cleans it up with
  S1-mini, and replaces it.

Cleanup always runs on the GPU, about 3 s for a paragraph on an iPhone Air.
On the CPU, S1-mini took 21 s, 15 s of it just loading. iOS refuses GPU work
from an app in the background, and after Record the app is in the background,
so the keyboard does the cleanup. iOS kills a keyboard past about 177 MB of
memory, so the model is memory-mapped, its working memory is sized to each
text, and it's loaded only while it runs.

On first launch the app downloads both models, about 1 GB in all: Parakeet
from our CloudFront mirror, and S1-mini from HuggingFace (pinned to one
commit, checked against its SHA-256). Then Core ML prepares Parakeet for the
phone, which is slow the first time. The setup screen shows each step.

## Build

```bash
xcodegen generate
open SimplePolish.xcodeproj
```

Run the `SimplePolish` scheme on a phone. Then add the keyboard: Settings >
General > Keyboard > Keyboards > Add New Keyboard > SimplePolish, and turn on
Allow Full Access so it can read the models the app downloaded.

## Tests

- `SimplePolishUITests` drives the real app and keyboard from a fresh
  install: setup finishes, the keyboard turns on in Settings, Polish and Undo
  in the app's Try box, Record from the keyboard in Reminders, and History.
  For Record, debug builds swap the recording for a bundled spoken clip when
  `SIMPLEPOLISH_TEST_AUDIO` is set, so nothing is played out loud. Run it on a
  fresh simulator, or on a phone that is unlocked.
- `RecordPipelineTests` runs the spoken clip through Parakeet and S1-mini.
- `PolishTimingTests` checks a paragraph cleans up in under 5 s.

```bash
xcodebuild -project SimplePolish.xcodeproj -scheme SimplePolish -destination 'id=<device id>' -allowProvisioningUpdates test
```

## Log

The app and keyboard write each step, with timings and memory, to
`simplepolish-log.txt`. A cleanup `start` with no `done` means iOS killed it.
The app copies the log into its Documents when it opens; pull it with:

```bash
xcrun devicectl device copy from --device <device id> --domain-type appDataContainer --domain-identifier com.jonclegg.SimplePolish --source Documents/simplepolish-log.txt --destination .
```
