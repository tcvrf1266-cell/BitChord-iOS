# BitChord for TV

Our version of BitChord for Google TV, Android TV and Fire TV. It is the official TV app
([TeamBitChord/BitChord](https://github.com/TeamBitChord/BitChord), GPL-3.0) with the changes in
`patches/` on top. It has its own app id (`com.music.bitchord.tv.plus`) and signing key, so it
never replaces the official app, where that one is installed. The name on the screen is "BitChord".

It opens the phone's interface, the one our iPhone app is made after, and not the official TV
screens: `TvHomeActivity` turns on the remote control layer in `ui/remote` (arrows, OK, Back, and
OK held down for a menu). Only the first set-up and the sign-in are the TV's own screens.

| Path | What it is |
| --- | --- |
| `upstream.txt` | The official commit the patches apply to |
| `patches/*.patch` | Our changes, applied in name order |
| `prepare.sh` | Fetches that commit and applies the patches: the complete source of our app |
| `../BitChordKit/Tests/SourcesTests/Fixtures/same_recording.json` | Which two rows are the same song: the cases the iPhone, the TV and the computer all answer in their own tests. `prepare.sh` copies it. Add a case there when a wrong song plays on any of them |
| `screens.sh` | Opens the app in an emulator and takes pictures of the main screens |
| `publish.sh` | Signs the APK with our key and adds it to the `tv` release |

## Build

```bash
tv/prepare.sh /tmp/bitchord-tv
cd /tmp/bitchord-tv
CI=1 ./gradlew :tv:testPlusDebugUnitTest :tv:assemblePlusRelease
```

It needs JDK 21 and an Android SDK with `platforms;android-37.0`. Without `keystore.properties` the
APK is signed with the debug key and can't update an installed copy.

## Publish

The TV workflow does it by itself: raise `versionCode` and `versionName` in the last patch (`tv/build.gradle.kts`) and
merge into `main`. Any merge that leaves the number alone is built and tested, and publishes nothing.
To try a branch, start the workflow on it by hand: it never publishes from there. Each version leaves
a tag, `tv-v2.0.21`, on the commit it was built from.
The version is 2.0.x like on every device: the third number is this app's own.
Say what is new, in Italian, at the top of `release-notes.md`: the app shows it with the update.
It needs the secrets `TV_KEYSTORE` (the keystore in base64) and `TV_KEYSTORE_PASSWORD`; without them
it builds and tests, and publishes nothing. `publish.sh` names the certificate it expects: the
key itself is only in those secrets and in its owner's own copy.

## A new official version

Put its commit in `upstream.txt`, run `prepare.sh`, fix the patch that no longer applies, and write
it again with `git diff`. New texts stay in English until they are added to `TvItalian.kt`.
