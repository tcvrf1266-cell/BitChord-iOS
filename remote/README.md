# What the apps read from here

`youtube.json` holds what YouTube changes now and then, so that a change doesn't need a new version
of every app. The apps read it from `main`, keep the last good copy, and use the values they carry
when it is missing or wrong. **A merge into `main` reaches every installed app**, so change one thing
at a time and only after trying it.

| Key | What it is |
| --- | --- |
| `format` | The shape of the file. Apps leave a number they don't know alone, so raise it only for a shape they can't read |
| `moods` | YouTube Music's id for each mood, by its English name. The daily check (`scripts/check-services.py`) says when one has changed, with the new value |
| `streamClients` | Not there: the iPhone, iPad and Mac app asks YouTube for songs in its own order. When YouTube refuses the first ones, a list such as `[{"id": "ios_producer", "version": "0.148.1"}, {"id": "visionos"}]` puts those first at the next launch. The ids are in `StreamClientProfile.swift`; the others follow in their order, and a version counts only if it is newer than the app's |
| `pcClients` | Not there: the same for the Windows app, with names alone, such as `["YTMUSIC", "VISIONOS"]`. A listener who is signed in keeps the app's order |
