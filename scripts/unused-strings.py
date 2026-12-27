#!/usr/bin/env python3
"""Lists the texts of Localizable.xcstrings that no code can show, or takes them out.

    scripts/unused-strings.py             # the keys, one per line
    scripts/unused-strings.py --remove    # out of the catalog and of L10n.swift

A key counts as used when its L10n accessor's name, or the key itself in quotes, is anywhere in the
app, its extensions, the kit or the tests, so one with an ordinary name can be kept for nothing but
never dropped by mistake. Keys built while the app runs are listed in BUILT_AT_RUN_TIME: a new
`L10n.tr(` on anything but a literal belongs there, and the script stops until it is.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CATALOG = ROOT / "App/BitChord/Resources/Localizable.xcstrings"
ACCESSORS = ROOT / "App/BitChord/Support/L10n.swift"
# File that builds keys while the app runs: the keys it can build.
BUILT_AT_RUN_TIME = {"App/BitChord/Features/Settings/SettingsInfo.swift": "settings_info_"}

catalog = json.loads(CATALOG.read_text(encoding="utf-8"))
accessors = ACCESSORS.read_text(encoding="utf-8")
names = {}
for match in re.finditer(r'static (?:var|func) `?(\w+)`?[^\n]*?\btr\("([^"]+)"\)', accessors):
    names.setdefault(match[2], set()).add(match[1])

words, literals = set(), set()
for folder in ("App", "BitChordKit"):
    for path in (ROOT / folder).rglob("*"):
        if path == ACCESSORS or path.suffix not in (".swift", ".plist", ".pbxproj") or ".build" in path.parts:
            continue
        code = path.read_text(encoding="utf-8")
        words.update(re.findall(r"\w+", code))
        literals.update(re.findall(r'"([^"\\\n]+)"', code))
        if re.search(r'L10n\.tr\((?!")', code) and str(path.relative_to(ROOT)) not in BUILT_AT_RUN_TIME:
            sys.exit(f"{path.relative_to(ROOT)} builds a key while the app runs: name it in BUILT_AT_RUN_TIME")

unused = {key for key in catalog["strings"]
          if key not in literals and not names.get(key, set()) & words
          and not key.startswith(tuple(BUILT_AT_RUN_TIME.values()))}

if "--remove" not in sys.argv:
    print("\n".join(sorted(unused)))
    sys.exit()

for key in unused:
    del catalog["strings"][key]
# As Xcode writes it: nothing sorted, an empty dictionary over two lines.
text = json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : "))
text = re.sub(r"^( *)(.*)\{\}", r"\1\2{\n\n\1}", text, flags=re.M)
CATALOG.write_text(text + ("\n" if CATALOG.read_text(encoding="utf-8").endswith("\n") else ""), encoding="utf-8")

kept, lines = [], accessors.split("\n")
for line in lines:
    match = re.match(r'    static (?:var|func) .*?\btr\("([^"]+)"\)', line)
    if match and match[1] in unused:
        while kept and kept[-1].startswith("    ///"):
            kept.pop()
        continue
    kept.append(line)
ACCESSORS.write_text("\n".join(kept), encoding="utf-8")
print(f"{len(unused)} texts taken out, {len(catalog['strings'])} left")
