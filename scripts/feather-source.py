#!/usr/bin/env python3
"""Prints the Feather/AltStore source for the test build that Build IPA publishes.

usage: feather-source.py <version> <ISO date> <size in bytes> <IPA URL> <icon URL> <note>
"""
import json
import sys

version, date, size, url, icon, note = sys.argv[1:7]
app = {
    "name": "BitChord",
    "bundleIdentifier": "com.music.bitchord",
    "developerName": "BitChord",
    "subtitle": "Test build",
    "localizedDescription": note,
    "iconURL": icon,
    "tintColor": "#E0245E",
    "version": version,
    "versionDate": date,
    "versionDescription": note,
    "downloadURL": url,
    "size": int(size),
    "versions": [{
        "version": version,
        "date": date,
        "size": int(size),
        "downloadURL": url,
        "localizedDescription": note,
    }],
}
source = {
    "name": "BitChord test builds",
    "identifier": "com.music.bitchord.testsource",
    "apps": [app],
    "news": [],
}
print(json.dumps(source, indent=2))
