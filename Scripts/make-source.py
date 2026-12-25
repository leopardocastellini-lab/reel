#!/usr/bin/env python3
"""Writes the source file SideStore reads to offer updates: make-source.py <owner/repo> <version> <ipa> <output>"""
import datetime, json, os, sys

repo, version, ipa, output = sys.argv[1:5]
date = datetime.date.today().isoformat()
url = f"https://github.com/{repo}/releases/download/v{version}/Reel.ipa"
size = os.path.getsize(ipa)
notes = f"Reel {version}"
json.dump({
    "name": "Reel", "identifier": f"app.reel.source.{repo.split('/')[0].lower()}", "subtitle": "Your films, offline",
    "apps": [{
        "name": "Reel", "bundleIdentifier": "app.reel.library", "developerName": repo.split("/")[0], "subtitle": "Offline library for films and series",
        "localizedDescription": "Keeps the films and series you choose on this device, so they play without internet.",
        "iconURL": f"https://raw.githubusercontent.com/{repo}/main/App/Resources/Assets.xcassets/AppIcon.appiconset/icon.png",
        "tintColor": "#74D3C1", "version": version, "versionDate": date, "versionDescription": notes, "downloadURL": url, "size": size,
        "versions": [{"version": version, "date": date, "localizedDescription": notes, "downloadURL": url, "size": size, "minOSVersion": "17.0"}],
        "appPermissions": {"entitlements": [], "privacy": {}},
    }],
    "news": [],
}, open(output, "w", encoding="utf-8"), indent=2)
