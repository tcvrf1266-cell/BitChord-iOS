# What the apps read from here

`youtube.json` holds what YouTube changes now and then, so that a change doesn't need a new version
of every app. The apps read it from `main`, keep the last good copy, and use the values they carry
when it is missing or wrong. **A merge into `main` reaches every installed app**, so change one thing
at a time and only after trying it.

| Key | What it is |
| --- | --- |
| `moods` | YouTube Music's id for each mood, by its English name. The daily check (`scripts/check-services.py`) says when one has changed, with the new value |
