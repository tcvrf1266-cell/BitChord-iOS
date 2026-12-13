#!/usr/bin/env python3
"""Summarises a BitChord diagnostic log (Settings > Share diagnostic log) as a Markdown report.

    scripts/analyze-log.py bitchord_full_….log [more.log …] [--context 20] > report.md

What it reads is the app's own line format, `2026-12-13 15:01:11.846 W Category [videoId] text`,
with continuation lines indented by four spaces. It reports what a test run needs answered first:
how often playback stalled or stuttered, how long the main thread froze, where the audio came from
and at what quality, how many requests each addon (Muzo Data) was really sent, and, for every
problem the listener marked in the app, the lines around the mark.

Only the standard library; runs anywhere Python 3.9+ does.
"""
from __future__ import annotations

import argparse
import re
import statistics
import sys
from collections import Counter, defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta

LINE = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d{3}) ([DIWE]) (\S+) \[([^\]]*)\] ?(.*)$")
SEARCH_CREDIT = 0.25  # Muzo Data: each search costs a quarter credit; streams are free.


@dataclass
class Entry:
    at: datetime
    level: str
    category: str
    track: str
    text: str
    extra: list[str] = field(default_factory=list)

    @property
    def full(self) -> str:
        return "\n".join([self.text, *self.extra])

    def short(self, width: int = 220) -> str:
        text = self.text if len(self.text) <= width else self.text[: width - 1] + "…"
        return f"{self.at:%H:%M:%S} {self.level} {self.category} [{self.track}] {text}"


def parse(paths: list[str]) -> list[Entry]:
    entries: list[Entry] = []
    for path in paths:
        with open(path, encoding="utf-8", errors="replace") as handle:
            for raw in handle:
                raw = raw.rstrip("\n")
                match = LINE.match(raw)
                if match:
                    at = datetime.strptime(match.group(1), "%Y-%m-%d %H:%M:%S.%f")
                    entries.append(Entry(at, match.group(2), match.group(3), match.group(4), match.group(5)))
                elif entries and raw.startswith("    "):
                    entries[-1].extra.append(raw[4:])
    entries.sort(key=lambda e: e.at)
    return entries


def ms(values: list[float]) -> str:
    if not values:
        return "—"
    ordered = sorted(values)
    p90 = ordered[min(len(ordered) - 1, int(round(0.9 * (len(ordered) - 1))))]
    return f"median {statistics.median(ordered):.0f} ms · p90 {p90:.0f} ms · max {ordered[-1]:.0f} ms (n={len(ordered)})"


def find(pattern: str, entries: list[Entry], category: str | None = None) -> list[tuple[Entry, re.Match]]:
    compiled = re.compile(pattern)
    out = []
    for entry in entries:
        if category and entry.category != category:
            continue
        match = compiled.search(entry.text)
        if match:
            out.append((entry, match))
    return out


def section(title: str, lines: list[str]) -> str:
    return f"\n## {title}\n\n" + ("\n".join(lines) if lines else "_nothing_") + "\n"


def report(entries: list[Entry], context: int) -> str:
    out: list[str] = []
    if not entries:
        return "No BitChord log lines found.\n"
    starts = [e for e in entries if e.category == "App" and e.text.startswith("log started:")]
    out.append("# BitChord log report\n")
    out.append(f"- From {entries[0].at:%Y-%m-%d %H:%M} to {entries[-1].at:%Y-%m-%d %H:%M}, {len(entries)} entries, "
               f"{len(starts)} app launch(es) with the log on")
    for start in starts[-3:]:
        out.append(f"- {start.at:%Y-%m-%d %H:%M}: {start.text[len('log started: '):]}")
    levels = Counter(e.level for e in entries)
    out.append(f"- Levels: E {levels['E']}, W {levels['W']}, I {levels['I']}, D {levels['D']}")

    # Problems the listener marked
    marks = [e for e in entries if e.category == "Mark"]
    lines = []
    for mark in marks:
        lines.append(f"### {mark.at:%Y-%m-%d %H:%M:%S} — {mark.text}\n")
        window = [e for e in entries if e is not mark and abs((e.at - mark.at).total_seconds()) <= context
                  and (e.level in "WE" or e.category in ("Glitch", "Playback", "Health", "Network"))]
        lines.append(f"Lines within {context} s (warnings, errors, playback, health):\n")
        lines.append("```")
        lines.extend(e.short() for e in window[-40:]) if window else lines.append("(none)")
        lines.append("```\n")
    out.append(section(f"Problems you marked ({len(marks)})", lines))

    # Audio glitches
    lines = []
    stalls = find(r"^stall at ([\d.]+)s on deck", entries, "Glitch")
    stall_ends = [float(m.group(1)) for _, m in find(r"over after (\d+) ms", entries, "Glitch")]
    hiccups = find(r"^hiccup: (\d+) ms of audio not heard at ([\d.]+)s", entries, "Glitch")
    holds = find(r"stopped at [\d.]+s of [\d.]+s, the end of what has arrived", entries, "Playback")
    lines.append(f"- Stalls (buffer ran dry): **{len(stalls)}**; how long they lasted: {ms(stall_ends)}")
    lines.append(f"- Hiccups (audio not heard, no stall reported): **{len(hiccups)}**; "
                 f"audio lost: {ms([float(m.group(1)) for _, m in hiccups])}")
    lines.append(f"- Holds waiting for bytes of a copy still downloading: **{len(holds)}**")
    if not any(e.category == "Glitch" for e in entries):
        lines.append("- _This log predates stall/hiccup lines (added in builds after 2026-12-13): only holds are counted._")
    for entry, _ in (stalls + hiccups)[:15]:
        lines.append(f"  - {entry.short(180)}")
    fades = find(r"fade done: ([\d.]+) s \(([^)]*)\), longest step (\d+) ms, start latency (\d+) ms", entries)
    if fades:
        steps = [float(m.group(3)) for _, m in fades]
        lines.append(f"- Fades: {len(fades)}; longest gain step {ms(steps)}; start latency {ms([float(m.group(4)) for _, m in fades])}")
        rough = [e for e, m in fades if float(m.group(3)) > 80]
        for entry in rough[:5]:
            lines.append(f"  - rough fade (step over 80 ms): {entry.short(160)}")
    out.append(section("Audio glitches", lines))

    # Responsiveness and health
    lines = []
    freezes = [float(m.group(1)) for _, m in find(r"the main thread answered again after ([\d.]+)s", entries, "Health")]
    lines.append(f"- Main thread frozen 2 s or more: **{len(freezes)}**"
                 + (f" (longest {max(freezes):.1f} s, total {sum(freezes):.1f} s)" if freezes else ""))
    for entry, _ in find(r"the main thread answered again after", entries, "Health")[:8]:
        frame = next((x for x in entry.extra if "BitChord +" in x), None)
        lines.append(f"  - {entry.at:%H:%M:%S} {entry.text}" + (f" — in `{frame.split(' ', 3)[-1][:140]}`" if frame else ""))
    for label, pattern in [("Memory warnings", r"memory (warning|pressure (warning|critical))"),
                           ("Crashes in earlier runs", r"^crash in an earlier run"),
                           ("Hangs in earlier runs (MetricKit)", r"^hang in an earlier run"),
                           ("Thermal changes", r"^thermal state is now")]:
        found = find(pattern, entries, "Health")
        lines.append(f"- {label}: {len(found)}")
    footprints = [int(m.group(1)) for _, m in find(r"footprint (\d+) MB", entries, "Health")]
    if footprints:
        lines.append(f"- Memory footprint: up to {max(footprints)} MB")
    out.append(section("Responsiveness and health", lines))

    # Playback starts
    lines = []
    first_audio = [float(m.group(1)) for _, m in find(r"^first audio for \S+ (\d+)ms after it was asked for", entries, "Playback")]
    lines.append(f"- Time to first audio: {ms(first_audio)}")
    failed = find(r"resolving '.*' failed after (\d+)ms", entries, "Playback")
    lines.append(f"- Tracks that failed to resolve: {len(failed)}")
    for entry, _ in failed[:5]:
        lines.append(f"  - {entry.short(160)}")
    routes = Counter(m.group(1) for _, m in find(r"output latency \d+ms on (\w+)", entries, "Playback"))
    if routes:
        lines.append("- Outputs: " + ", ".join(f"{k} {v}" for k, v in routes.most_common()))
    out.append(section("Playback starts", lines))

    # Sources and quality
    lines = []
    youtube_won = find(r"YouTube won with (\S+)", entries, "Sources")
    ranked_won = find(r"a ranked source won with (\S+)", entries, "Sources")
    substituted = find(r"served by (.+?) over YouTube at (\S+)", entries, "Sources")
    codecs = Counter(m.group(1) for _, m in youtube_won + ranked_won) + Counter(m.group(2) for _, m in substituted)
    lines.append(f"- Races: YouTube first {len(youtube_won)}, a ranked source first {len(ranked_won)}; "
                 f"swapped to a ranked source after starting: {len(substituted)}")
    if codecs:
        lines.append("- Formats that ended up playing (race winners and substitutions): "
                     + ", ".join(f"{k} {v}" for k, v in codecs.most_common()))
    swaps = find(r"^upgrade swap at", entries, "PlaybackPolicy")
    lines.append(f"- Quality upgrade swaps (AAC → lossless while playing): {len(swaps)}")
    out.append(section("Sources and quality", lines))

    # Addons
    lines = []
    calls: dict[str, Counter] = defaultdict(Counter)
    call_re = re.compile(r"addon call (?:(failed|not sent) )?https?://([^/\s]+)/\*\*\*/([a-z]+)")
    for entry in entries:
        if entry.category != "Sources":
            continue
        match = call_re.search(entry.text)
        if not match:
            continue
        kind = match.group(1) or "answered"
        if kind == "failed" and "rate limiting" in entry.text:
            kind = "failed: rate limiting"
        elif kind == "failed":
            kind = "failed: other"
        calls[match.group(2)][(match.group(3), kind)] += 1
    for host, counter in sorted(calls.items()):
        searches_sent = sum(v for (call, kind), v in counter.items() if call == "search" and kind != "not sent")
        detail = ", ".join(f"{call} {kind} {v}" for (call, kind), v in sorted(counter.items()))
        lines.append(f"- **{host}**: {detail}")
        lines.append(f"  - searches that reached the server or failed on the way: {searches_sent} "
                     f"(at most ≈ {searches_sent * SEARCH_CREDIT:.2f} Muzo credits)")
        if counter.get(("search", "failed: rate limiting")) and not any(k == "not sent" for (_, k) in counter):
            lines.append("  - _Old log: lookups held back by a cooldown are logged like real refusals, so this overstates "
                         "what was sent. Newer builds log them as \"not sent\" and count real requests in the tallies line._")
    cooldowns = find(r"is rate limiting; left alone for (\d+) s", entries, "Sources")
    lines.append(f"- Cooldowns after a 429: {len(cooldowns)}")
    tallies = [e for e in entries if e.category == "Health" and e.text.startswith("tallies:")]
    if tallies:
        lines.append(f"- Latest tallies line ({tallies[-1].at:%Y-%m-%d %H:%M}): `{tallies[-1].text}`")
    out.append(section("Addons (Muzo Data and others)", lines))

    # Network
    lines = [f"- {e.at:%H:%M:%S} {e.text}" for e in entries if e.category == "Network"][:30]
    measured = [int(m.group(1)) for _, m in find(r"\((\d+) kbps measured\)", entries)]
    if measured:
        lines.append(f"- Connection speed measurements: min {min(measured)} kbps, max {max(measured)} kbps (n={len(measured)})")
    out.append(section("Network", lines))

    # Warnings by kind
    lines = []
    normalised = Counter()
    for entry in entries:
        if entry.level not in "WE":
            continue
        text = re.sub(r"'[^']*'", "'…'", entry.text)
        text = re.sub(r"\d+(\.\d+)?", "N", text)
        normalised[(entry.level, entry.category, text[:140])] += 1
    for (level, category, text), count in normalised.most_common(20):
        lines.append(f"- {count}× {level} {category}: {text}")
    out.append(section("Most frequent warnings and errors", lines))
    return "\n".join(out)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("logs", nargs="+", help="diagnostic log files (bitchord.log, bitchord.1.log, shared copies)")
    parser.add_argument("--context", type=int, default=20, help="seconds of log shown around each marked problem")
    args = parser.parse_args()
    sys.stdout.write(report(parse(args.logs), args.context))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
