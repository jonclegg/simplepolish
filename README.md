# SimplePolish

An iPhone keyboard with two buttons:

- **Record** turns what you say into clean text and types it.
- **Polish** cleans up everything in the text box, typed with any keyboard.

**Undo** takes back the last Record or Polish. Everything runs on the phone.

## How it works

- **Record:** iOS doesn't let a keyboard use the microphone, so Record opens
  the SimplePolish app, which starts recording. Tap Stop, then tap ◀ in the
  top-left corner to go back. The app turns the speech into text with
  Parakeet V3 (the Mac app's default speech model), cleans it up with
  S1-mini by Superwhisper, and the keyboard types the result.
- **Polish:** the keyboard reads the whole text box, cleans it up with
  S1-mini, and replaces it. It runs inside the keyboard, which iOS kills past
  about 177 MB of memory, so the model is memory-mapped and loaded only while
  Polish runs.

On first launch the app downloads both models, about 1 GB in all: Parakeet
from our CloudFront mirror, and S1-mini from HuggingFace (pinned to one
commit, checked against its SHA-256).

## Build

```bash
xcodegen generate
open SimplePolish.xcodeproj
```

Run the `SimplePolish` scheme on a phone. Then add the keyboard: Settings >
General > Keyboard > Keyboards > Add New Keyboard > SimplePolish, and turn on
Allow Full Access so it can read the models the app downloaded.

Tests: `RecordPipelineTests` runs a spoken clip through Parakeet and S1-mini in
the simulator.

## Cleanup log

Each cleanup writes `start` and `done` (or `failed`) with the memory in use to
`cleanup-log.txt`. A `start` with no `done` means iOS killed it. The app copies
the log into its Documents when it opens; pull it with:

```bash
xcrun devicectl device copy from --device <device id> --domain-type appDataContainer --domain-identifier com.jonclegg.SimplePolish --source Documents/cleanup-log.txt --destination .
```
