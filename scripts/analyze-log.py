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
MARK_CONTEXT_CATEGORIES = ("Glitch", "Playback", "Automix", "Activation", "Health", "Network", "Player")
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


def hiccup_cause(hiccup: Entry, entries: list[Entry], window: float = 3.0) -> str:
    """What happened in the few seconds before a hiccup: a crossfade handoff, a seek, a new track."""
    before = [e for e in entries if 0 <= (hiccup.at - e.at).total_seconds() <= window and e is not hiccup]
    if any(e.category == "Playback" and e.text.startswith("handoff at") for e in before):
        return "crossfade handoff"
    if any(e.category == "Playback" and e.text.startswith("tempo back from") for e in before):
        return "tempo set back after a blend"
    if any(e.category == "Playback" and "at a seek to" in e.text for e in before):
        return "seek"
    if any(e.category == "Playback" and e.text.startswith("clock started") for e in before):
        return "track start"
    return "nothing logged"


def latest_build(entries: list[Entry]) -> list[Entry]:
    """The entries from the first launch of the build the log ends with (header text after 'log started:')."""
    starts = [e for e in entries if e.category == "App" and e.text.startswith("log started:")]
    if not starts:
        return entries
    build = starts[-1].text.split(" · ")[0]
    first = next(e for e in starts if e.text.split(" · ")[0] == build)
    return [e for e in entries if e.at >= first.at]


AUDIT = re.compile(
    r"^audit (\S+)->(\S+): (plain|lyric-safe \w+) · lost (\d+) ms \(out (\d+), dropped (\d+) · in (\d+), skipped (\d+)\)"
    r" · overlap (\d+) ms · evidence (\S+)/(\S+)(.*)$"
)


def automix_audit(entries: list[Entry]) -> list[str]:
    """Scorecard of Automix transitions: lost sung milliseconds and overlapping voices, per transition.

    Pass (lyric-safe promise): 0 ms lost and 0 ms of two voices at once. Plain Automix makes no such
    promise; its lines are the baseline to compare lyric-safe against.
    """
    planned: list[tuple[Entry, re.Match]] = []
    for entry, match in find(AUDIT.pattern, entries, "Automix"):
        pair = (match.group(1), match.group(2))
        if planned and (planned[-1][1].group(1), planned[-1][1].group(2)) == pair:
            planned[-1] = (entry, match)
        else:
            planned.append((entry, match))
    if not planned:
        return []
    # Plans are logged every time they change (and for songs that were skipped before their
    # transition came); a transition that played has a "handoff at" line for the incoming song.
    # Score the last plan logged before each handoff, within the arm lead plus a margin.
    audits = [(e, m) for e, m in find(AUDIT.pattern, entries, "Automix")]
    played: list[tuple[Entry, re.Match]] = []
    for handoff in (e for e in entries if e.category == "Playback" and e.text.startswith("handoff at")):
        before = [(e, m) for e, m in audits if m.group(2) == handoff.track
                  and 0 <= (handoff.at - e.at).total_seconds() <= 900]
        if before and (not played or played[-1][0] is not before[-1][0]):
            played.append(before[-1])
    lines: list[str] = [f"- Plans logged: {len(planned)}; transitions that played (matched to a handoff): {len(played)}. "
                        "Scored below: the ones that played."]
    if not played:
        lines.append("- No handoff matched an audit line: scoring every plan instead.")
        played = planned
    for mode in sorted({m.group(3).split(" ")[0] for _, m in played}):
        rows = [(e, m) for e, m in played if m.group(3).startswith(mode)]
        known = [(e, m) for e, m in rows if (m.group(10), m.group(11)) != ("none", "none")]
        passed = [r for r in known if int(r[1].group(4)) == 0 and int(r[1].group(9)) == 0]
        lost = [int(m.group(4)) for _, m in known]
        overlap = [int(m.group(9)) for _, m in known]
        verdict = ""
        if mode == "lyric-safe":
            verdict = " — **PASS**" if len(passed) == len(known) else " — **FAIL**"
        lines.append(f"- **{mode}**: {len(rows)} transitions, {len(known)} with lyrics or vocal-model evidence; "
                     f"keeping every word and no two voices at once: {len(passed)}/{len(known)}{verdict}")
        if known:
            lines.append(f"  - words lost per transition: {ms(lost)}; total {sum(lost)} ms")
            lines.append(f"  - voices overlapping per transition: {ms(overlap)}")
        if mode == "lyric-safe":
            choices = Counter(m.group(3).split(" ", 1)[1] for _, m in rows)
            lines.append("  - plans used: " + ", ".join(f"{k} {v}" for k, v in choices.most_common()))
        for entry, match in [r for r in known if r not in passed][:10]:
            lines.append(f"  - {entry.at:%H:%M:%S} {match.group(1)}→{match.group(2)}: lost {match.group(4)} ms "
                         f"(out {match.group(5)}, after the fade {match.group(6)}; in {match.group(7)}, skipped by the cue "
                         f"{match.group(8)}), overlap {match.group(9)} ms, evidence {match.group(10)}/{match.group(11)}")
    shifts = find(r"^lyrics timing (\S+): voice heard ([+-]\d+\.\d+) s", entries, "Automix")
    if shifts:
        lines.append(f"- Lyrics found off the voice and widened: {len(shifts)} "
                     f"(shifts: {', '.join(m.group(2) + ' s' for _, m in shifts[:10])})")
    return lines


def karaoke_report(entries: list[Entry]) -> list[str]:
    """The karaoke slider: which engine played the voice, how fast the separation ran, and whether
    it was busy when a glitch happened (its windows beside the Glitch lines)."""
    lines: list[str] = []
    settled = find(r"^karaoke slider at ([+-]\d+\.\d+) \((.+)\)$", entries, "Player")
    windows = find(r"^karaoke: voice ready (\d+)–(\d+) s \(window (\d+) in ([\d.]+) s, app CPU ([\d.]+) s", entries, "Karaoke")
    used = find(r"^karaoke engines this song: separated voice ([\d.]+) s, instant ([\d.]+) s", entries, "Player")
    trouble = [e for e in entries if e.category == "Karaoke" and e.level in ("W", "E", "WARN", "ERROR", "warning", "error")]
    paused = find(r"^karaoke: separation (paused \(.+\)|resumed|stopped \(.+\))", entries, "Karaoke")
    aligned = find(r"^karaoke: alignment with the player ([+-]\d+) frames \(([+-]?[\d.]+) ms\), match ([\d.]+)", entries, "Karaoke")
    unclear = find(r"^karaoke: alignment unclear \(best ([+-]\d+) frames, match ([-\d.]+)\)", entries, "Karaoke")
    stored = find(r"stored at (\d+) Hz, (\d+) MB for the song", entries, "Karaoke")
    sources = find(r"^karaoke: separating (the voice from \d+ s of )?(\S+) \(", entries, "Karaoke")
    if not (settled or windows or used or trouble):
        return lines
    # "Rapido engine" up to 1.11.137, "separated voice" since there are two models.
    separated = sum(1 for _, m in settled if m.group(2).startswith(("Rapido", "separated voice")))
    lines.append(f"- Slider let go {len(settled)} times: separated voice {separated}, instant engine {len(settled) - separated}")
    for entry, match in settled[:12]:
        lines.append(f"  - {entry.at:%H:%M:%S} {match.group(1)}: {match.group(2)}")
    if windows:
        walls = [float(m.group(4)) for _, m in windows]
        music = sum(float(m.group(2)) - float(m.group(1)) for _, m in windows)
        cpus = [float(m.group(5)) for _, m in windows]
        lines.append(f"- {len(windows)} windows separated, {music:.0f} s of music: {ms([w * 1000 for w in walls])} each "
                     f"(realtime x{music / max(sum(walls), 0.01):.1f}), app CPU {sum(cpus) / len(cpus):.1f} s per window")
        # Two threads until the voice is well ahead, then one (from the build after 1.11.209).
        by_threads: dict[int, list[tuple[float, float]]] = {}
        for _, m in find(r"^karaoke: voice ready .+ in ([\d.]+) s, app CPU ([\d.]+) s.*, threads (\d+)\)", entries, "Karaoke"):
            by_threads.setdefault(int(m.group(3)), []).append((float(m.group(1)), float(m.group(2))))
        for count, taken in sorted(by_threads.items()):
            lines.append(f"  - on {count} thread{'s' if count > 1 else ''}: {len(taken)} windows, {sum(w for w, _ in taken) / len(taken):.2f} s each, "
                         f"app CPU {sum(c for _, c in taken) / len(taken):.1f} s")
    if used:
        stem = sum(float(m.group(1)) for _, m in used)
        instant = sum(float(m.group(2)) for _, m in used)
        share = 100 * stem / (stem + instant) if stem + instant > 0 else 0
        lines.append(f"- Off centre: separated voice {stem:.0f} s, instant {instant:.0f} s ({share:.0f}% on the separated voice)")
    models = Counter(m.group(1) for _, m in find(r"\((Rapido|Alta qualita) engine, model on CPU[;)]", entries, "Karaoke"))
    if models:
        lines.append("- Model: " + ", ".join(f"{name} {count}" for name, count in models.items()))
    for entry, _ in find(r"high-quality model|^karaoke model:", entries, "Karaoke")[:8]:
        lines.append(f"  - {entry.short(200)}")
    if sources:
        lines.append(f"- Separation read from: {', '.join(sorted({m.group(2) for _, m in sources}))}")
    if stored:
        lines.append("- Voice kept: " + ", ".join(f"{m.group(1)} Hz / {m.group(2)} MB" for _, m in stored[:8]))
    for entry, _ in find(r"^karaoke: (reading the song|the song's stretches)", entries, "Karaoke")[:12]:
        lines.append(f"  - {entry.short(200)}")
    for entry, _ in find(r"^karaoke: the player's times moved", entries, "Player")[:8]:
        lines.append(f"- {entry.short(160)}")
    shown = Counter(m.group(1) for _, m in find(r"^karaoke: shown above the slider: (.+)$", entries, "Karaoke"))
    if shown:
        lines.append("- Shown above the slider: " + ", ".join(f"{name} {count}x" for name, count in shown.most_common()))
    # The voice plays only once it is confirmed in step with the player (else it is heard twice).
    if aligned or unclear:
        offsets = [float(m.group(2)) for _, m in aligned]
        lines.append(f"- Alignment with the player: {len(aligned)} confirmed"
                     + (f" (offsets {', '.join(f'{o:+.1f} ms' for o in offsets[:10])}; "
                        f"lowest match {min(float(m.group(3)) for _, m in aligned):.3f})" if aligned else "")
                     + f", {len(unclear)} unclear")
        for entry, _ in unclear[:5]:
            lines.append(f"  - ⚠️ {entry.short(160)}")
    for entry, _ in paused[:10]:
        lines.append(f"  - {entry.short(160)}")
    for entry in trouble[:10]:
        lines.append(f"- ⚠️ {entry.short(200)}")
    # A glitch while a window was being separated: the window ends at its log line and began
    # its wall time earlier.
    glitches = [e for e in entries if e.category == "Glitch"]
    busy = []
    for glitch in glitches:
        for entry, match in windows:
            began = entry.at.timestamp() - float(match.group(4))
            if began <= glitch.at.timestamp() <= entry.at.timestamp():
                busy.append(glitch)
                break
    lines.append(f"- Glitch lines while a window was being separated: {len(busy)} of {len(glitches)}")
    for entry in busy[:5]:
        lines.append(f"  - {entry.short(160)}")
    return lines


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
    levels = Counter(e.level for e in entries)
    out.append(f"- Levels: E {levels['E']}, W {levels['W']}, I {levels['I']}, D {levels['D']}")

    # Launches, how the previous run ended, and the audio session
    lines = []
    launches = [e for e in entries if e.category == "App"
                and (e.text.startswith("log started:") or e.text.startswith("previous run's last line"))]
    if len(launches) > 12:
        lines.append(f"- {len(launches) - 12} earlier launch lines left out")
    for entry in launches[-12:]:
        lines.append(f"- {entry.at:%m-%d} {entry.short(260)}")
    session = [e for e in entries if e.category == "Playback" and re.search(
        r"^(audio interruption|audio route changed|media services were)", e.text)]
    for entry in session[:40]:
        lines.append(f"- {entry.at:%m-%d} {entry.short(200)}")
    if len(session) > 40:
        lines.append(f"- … and {len(session) - 40} more audio-session lines")
    out.append(section("Launches and audio-session events", lines))

    # Problems the listener marked
    marks = [e for e in entries if e.category == "Mark"]
    lines = []
    for mark in marks:
        lines.append(f"### {mark.at:%Y-%m-%d %H:%M:%S} — {mark.text}\n")
        window = [e for e in entries if e is not mark and abs((e.at - mark.at).total_seconds()) <= context
                  and (e.level in "WE" or e.category in MARK_CONTEXT_CATEGORIES)]
        lines.append(f"Lines within {context} s (warnings, errors, playback, automix, health):\n")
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
    back = find(r"^playhead went back ([\d.]+) s", entries, "Glitch")
    lines.append(f"- Playhead went back while playing, no seek asked (seconds heard twice): **{len(back)}**")
    for entry, _ in back[:10]:
        lines.append(f"  - {entry.short(180)}")
    if not any(e.category == "Glitch" for e in entries):
        lines.append("- _This log predates stall/hiccup lines (added in builds after 2026-12-13): only holds are counted._")
    for entry, _ in (stalls + hiccups)[:15]:
        lines.append(f"  - {entry.short(180)}")
    if hiccups:
        causes = Counter(hiccup_cause(entry, entries) for entry, _ in hiccups)
        lines.append("- What came just before each hiccup (3 s): "
                     + ", ".join(f"{cause} {count}" for cause, count in causes.most_common()))
    tempo = find(r"^tempo back from [\d.]+ to [\d.]+ in one change: (-?\d+) ms of the song lost", entries, "Playback")
    if tempo:
        lines.append(f"- Tempo set back after a blend: {len(tempo)}; song lost each time: {ms([float(m.group(1)) for _, m in tempo])}")
    quiets = find(r"^quiet: ", entries, "Glitch")
    lines.append(f"- Quiet stretches (deck turned down with no fade running): **{len(quiets)}**")
    for entry, _ in quiets[:5]:
        lines.append(f"  - {entry.short(180)}")
    traces = find(r"^handoff trace", entries, "Playback")
    for entry, _ in traces[:3]:
        lines.append(f"  - trace: {entry.short(400)}")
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

    # Voice, remote controls and Control Center: what the listener asked from outside the app
    lines = []
    voice = [e for e in entries if e.category == "Voice"]
    lines.append(f"- Siri and voice requests: {sum(1 for e in voice if e.text.startswith('Siri asked'))}")
    for entry in voice[:20]:
        lines.append(f"  - {entry.at:%m-%d} {entry.short(220)}")
    remote = find(r"^remote command: (\w+)", entries, "Playback")
    if remote:
        lines.append("- Remote commands (lock screen, headphones, steering wheel, CarPlay): "
                     + ", ".join(f"{k} {v}" for k, v in Counter(m.group(1) for _, m in remote).most_common()))
    controls = [e for e in entries if e.category == "Controls"]
    if controls:
        lines.append(f"- Control Center actions: {len(controls)}")
    car = find(r"car '([^']*)', (\d+) Hz, io buffer (\d+) ms, output latency (\d+) ms", entries, "Playback")
    if car:
        units = Counter(m.group(1) for _, m in car)
        lines.append("- Car head units: " + ", ".join(f"'{k}' {v}×" for k, v in units.most_common())
                     + f"; output latency {ms([float(m.group(4)) for _, m in car])}")
    lasted = [float(m.group(1)) for _, m in find(r"^audio interruption ended.* lasted (\d+) s", entries, "Playback")]
    if lasted:
        lines.append(f"- Interruptions that ended: {len(lasted)}; how long they lasted: {ms([x * 1000 for x in lasted])}")
    resumed = find(r"^the car's audio came back after (\d+) s; (resuming|staying paused)", entries, "Playback")
    for entry, _ in resumed[:10]:
        lines.append(f"  - {entry.short(160)}")
    out.append(section("Voice, remote controls and the car", lines))

    # Hi-Res check verdicts
    spectral = [e for e in entries if e.category == "SpectralCheck"]
    if spectral:
        out.append(section("Hi-Res check", [f"- {len(spectral)} verdicts"] + [f"  - {e.short(200)}" for e in spectral[:10]]))

    # Automix: what each transition did to the words (the audit line, one per measured plan; the
    # last one for a pair before the next pair starts is the plan that played)
    out.append(section("Automix: words kept or lost", automix_audit(entries)))

    # Karaoke slider: engine in use, separation speed and its CPU next to glitches
    out.append(section("Karaoke", karaoke_report(entries)))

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
    parser.add_argument("--all", action="store_true",
                        help="report every build in the files (default: only the build the log ends with)")
    args = parser.parse_args()
    entries = parse(args.logs)
    sys.stdout.write(report(entries if args.all else latest_build(entries), args.context))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
