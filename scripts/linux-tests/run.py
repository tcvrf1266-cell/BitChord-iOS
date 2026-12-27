#!/usr/bin/env python3
"""Builds the parts of BitChordKit that need no Apple framework on Linux and runs their tests.

    scripts/linux-tests/run.py                                    # everything (about a minute once built)
    scripts/linux-tests/run.py Lyrics                             # one module
    scripts/linux-tests/run.py SourcesTests.AddonSourceTests      # one class
    scripts/linux-tests/run.py --build | --no-build               # only one half

Bend/ holds tests that only run here: the parsers read bent copies of their fixtures (Bend.swift).

Needs Swift 6.2 for Linux (swift.org) on the PATH or in SWIFT. Nothing reaches the network while
the tests run: each module is run in a network namespace of its own where that is allowed, and
KIT_OFFLINE=1 says the caller has already cut it off. A test that crashes or hangs is named and
the rest go on. What is left to the Mac, and why, is in config.py.
"""
import glob
import os
import re
import shutil
import subprocess
import sys
import time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
KIT = os.path.join(HERE, "..", "..", "BitChordKit")
WORK = os.environ.get("KIT_WORK", os.path.join(HERE, "..", "..", ".derived-linux"))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
from config import CUT_TESTS, FROM_LINE, MODULES, REPLACE, SKIP_FILES, SKIP_TESTS, UP_TO_LINE  # noqa: E402


# --- preparing the sources ---------------------------------------------------------------------

def off_main(text):
    """XCTest on Linux can't call a main-actor test: each gets a plain async one that calls it."""
    out, main, pending = [], False, False
    for line in text.split("\n"):
        declaration = re.match(r"^(@MainActor\s+)?(?:(?:final|private|public)\s+)*(?:class|extension)\s", line)
        if declaration:
            main = pending or bool(declaration[1])
        if line.strip():
            pending = line.startswith("@MainActor") and line.strip() == "@MainActor" or (pending and line.startswith("@"))
        test = re.match(r"^(    )(@MainActor\s+)?func (test\w+)\(\)[^{]*\{(.*)$", line)
        own = bool(test and test[2])
        if test and out and out[-1].strip() == "@MainActor":
            out.pop()
            own = True
        if test and (main or own):
            line = (f"    nonisolated func {test[3]}() async throws {{ try await main_{test[3]}() }}\n"
                    f"    @MainActor func main_{test[3]}() async throws {{{test[4]}")
        out.append(line)
    return "\n".join(out)


def prepared(path, relative, tests):
    data = open(path, "rb").read()
    if not path.endswith(".swift"):
        return data
    name, text = os.path.basename(path), data.decode()
    if relative in FROM_LINE:
        text = "import Foundation\n" + text[text.index(FROM_LINE[relative]):]
    if relative in UP_TO_LINE:
        text = "import Foundation\n" + re.sub(r"(?m)^import .*$", "", text[:text.index(UP_TO_LINE[relative])])
    for test in CUT_TESTS.get(name, ()):
        text, cut = re.subn(rf"(?ms)^    func {test}\(\).*?^    }}\n", "", text)
        if not cut:
            sys.exit(f"config.py cuts {test}, which {name} no longer has")
    for pattern, new in REPLACE.get(name, []) + REPLACE["*"]:
        text = re.sub(pattern, new, text, flags=re.M)
    return (off_main(text) if tests else text).encode()


def copy(source, target, skip=(), tests=False):
    """`source` as Linux takes it. Unchanged files keep their dates, so builds stay incremental."""
    kept = set()
    for folder, _, files in os.walk(source):
        for file in files:
            path = os.path.join(folder, file)
            relative = os.path.relpath(path, source)
            if relative in skip:
                continue
            kept.add(relative)
            data, new = prepared(path, relative, tests), os.path.join(target, relative)
            if not os.path.exists(new) or open(new, "rb").read() != data:
                os.makedirs(os.path.dirname(new), exist_ok=True)
                open(new, "wb").write(data)
    return kept


def drop_others(target, kept):
    for folder, _, files in os.walk(target):
        for file in files:
            path = os.path.join(folder, file)
            if os.path.relpath(path, target) not in kept:
                os.remove(path)


def prepare():
    os.makedirs(WORK, exist_ok=True)
    for name in ("Package.swift", "Package.resolved"):
        shutil.copy(os.path.join(HERE, name), WORK)
    drop_others(f"{WORK}/Shims", copy(f"{HERE}/Shims", f"{WORK}/Shims"))
    for module in MODULES + ["BitChordTestSupport"]:
        kept = copy(f"{KIT}/Sources/{module}", f"{WORK}/Sources/{module}", SKIP_FILES.get(module, ()))
        if os.path.isdir(f"{HERE}/Stubs/{module}"):
            kept |= copy(f"{HERE}/Stubs/{module}", f"{WORK}/Sources/{module}")
        drop_others(f"{WORK}/Sources/{module}", kept)
    for tests in (f"{module}Tests" for module in MODULES):
        kept = copy(f"{KIT}/Tests/{tests}", f"{WORK}/Tests/{tests}", SKIP_FILES.get(tests, ()), tests=True)
        for name in ("Bend.swift", f"{tests.removesuffix('Tests')}.swift"):
            if os.path.exists(f"{HERE}/Bend/{tests.removesuffix('Tests')}.swift"):
                shutil.copy2(f"{HERE}/Bend/{name}", f"{WORK}/Tests/{tests}/Bent{name}")
                kept.add(f"Bent{name}")
        os.makedirs(f"{WORK}/Tests/{tests}/Fixtures", exist_ok=True)
        drop_others(f"{WORK}/Tests/{tests}", kept)


def build():
    prepare()
    env = dict(os.environ, KIT_MODULES=",".join(MODULES))
    result = subprocess.run([os.environ.get("SWIFT", "swift"), "build", "--build-tests"], cwd=WORK, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if result.returncode:
        errors = dict.fromkeys(line for line in result.stdout.splitlines() if "error:" in line and "`-" not in line)
        print("\n".join(list(errors)[:40] or result.stdout.splitlines()[-40:]))
        sys.exit("the build failed")


# --- running the tests -------------------------------------------------------------------------

def offline():
    if os.environ.get("KIT_OFFLINE"):
        return []
    if subprocess.run(["unshare", "-rn", "true"], capture_output=True).returncode == 0:
        return ["unshare", "-rn"]
    sys.exit("can't cut the tests off the network here: run them in a container without one and set KIT_OFFLINE=1")


def run(bundle, prefix, name, tests):
    """One module's tests, started again after each crash without the test that crashed."""
    env = dict(os.environ, SWIFT_BACKTRACE="enable=no")
    left, failures, ran, started = list(tests), {}, 0, time.time()
    while left:
        try:
            process = subprocess.run(prefix + [bundle, ",".join(left)], capture_output=True, text=True, errors="replace",
                                     env=env, timeout=180)
            output, code = process.stdout + process.stderr, process.returncode
        except subprocess.TimeoutExpired as expired:
            output, code = b"".join(filter(None, (expired.stdout, expired.stderr))).decode(errors="replace"), "hung"
        for path, line, test, text in re.findall(r"^(\S+?):(\d+): error: (\w+\.\w+) : (.*)$", output, re.M):
            failures.setdefault(test, []).append(f"{os.path.basename(path)}:{line} {text}")
        done = set(re.findall(r"^Test Case '([\w.]+)' (?:passed|failed|skipped)", output, re.M))
        ran += len(done)
        if code in (0, 1):
            break
        unfinished = [test for test in re.findall(r"^Test Case '([\w.]+)' started", output, re.M) if test not in done]
        reason = re.search(r"(Fatal error: .*|Could not cast.*)", output)
        culprit = unfinished[-1] if unfinished else name
        failures.setdefault(culprit, []).append(f"crashed or hung ({code}) {reason[1] if reason else ''}")
        if not unfinished:
            break
        done.add(culprit)
        left = [test for test in left if test.split(".", 1)[1].replace("/", ".") not in done]
    return name, len(tests), ran, failures, time.time() - started


def test(wanted):
    bundle = glob.glob(f"{WORK}/.build/debug/*PackageTests.xctest")[0]
    listed = [line.strip() for line in subprocess.run([bundle, "--list-tests"], capture_output=True, text=True).stdout.splitlines()
              if "/" in line]
    unknown = [key for key in SKIP_TESTS if not any(test == key or test.startswith(key + "/") for test in listed)]
    if unknown:
        sys.exit("config.py leaves out tests that no longer exist: " + ", ".join(unknown))
    here = [test for test in listed if not any(test == key or test.startswith(key + "/") for key in SKIP_TESTS)]
    names = [f"{name}Tests" if name in MODULES else name for name in wanted] or [f"{module}Tests" for module in MODULES]
    groups = {name: [test for test in here if test == name or test.startswith((name + ".", name + "/"))] for name in names}
    for name, tests in groups.items():
        if not tests:
            sys.exit(f"no test here is called {name}")
    prefix, total, bad = offline(), 0, 0
    with ThreadPoolExecutor(os.cpu_count()) as pool:
        for name, count, ran, failures, seconds in pool.map(lambda group: run(bundle, prefix, *group), groups.items()):
            print(f"{name}: {ran} of {count} ran, {len(failures)} failed, {seconds:.1f} s", flush=True)
            total, bad = total + ran, bad + len(failures)
            for failed, lines in failures.items():
                print(f"  ✗ {failed}")
                for line in lines[:4]:
                    print(f"      {line[:400]}")
                if os.environ.get("GITHUB_ACTIONS"):
                    print(f"::error title={failed}::{lines[0][:400]}")
    print(f"{total} tests, {bad} failed")
    return 1 if bad else 0


if __name__ == "__main__":
    arguments = [argument for argument in sys.argv[1:] if not argument.startswith("--")]
    if "--no-build" not in sys.argv:
        build()
    if "--build" not in sys.argv:
        sys.exit(test(arguments))
