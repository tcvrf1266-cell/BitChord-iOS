# BitChord Plus for TV

Our version of BitChord for Google TV, Android TV and Fire TV. It is the official TV app
([TeamBitChord/BitChord](https://github.com/TeamBitChord/BitChord), GPL-3.0) with the changes in
`patches/` on top. It has its own app id (`com.music.bitchord.tv.plus`) and signing key, so it
installs beside the official app and never replaces it.

It opens the phone's interface, the one our iPhone app is made after, and not the official TV
screens: `TvHomeActivity` turns on the remote control layer in `ui/remote` (arrows, OK, Back, and
OK held down for a menu). Only the first set-up and the sign-in are the TV's own screens.

| Path | What it is |
| --- | --- |
| `upstream.txt` | The official commit the patches apply to |
| `patches/*.patch` | Our changes, applied in name order |
| `prepare.sh` | Fetches that commit and applies the patches: the complete source of our app |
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

The TV workflow does it by itself: raise `versionCode` and `versionName` in `patches/0001` and push.
It needs the secrets `TV_KEYSTORE` (the keystore in base64) and `TV_KEYSTORE_PASSWORD`; without them
it builds and tests, and publishes nothing. `publish.sh` names the certificate it expects: the
key itself is only in those secrets and in its owner's own copy.

## A new official version

Put its commit in `upstream.txt`, run `prepare.sh`, fix the patch that no longer applies, and write
it again with `git diff`. New texts stay in English until they are added to `TvItalian.kt`.
