"""Checks that the view-lifecycle model can still fail.

Each break is one text substitution in a copy of
verification/view-lifecycle/ViewLifecycle.tla, run under one config. TLC
must report the named rule violated. A break whose text is not in the model
exactly once is reported as SKIP and fails the run, so a model edit that
moves the text gets the break updated rather than silently dropped. The
table in verification/view-lifecycle/README.md lists the same breaks.

    python3 -I scripts/check-view-lifecycle-breaks.py        every break
    python3 -I scripts/check-view-lifecycle-breaks.py 3 7    breaks 3 and 7

Needs the TLC jar that scripts/check-view-lifecycle.sh downloads. Each run
writes its copy and TLC's output to tmp/tlc/break-<n>/. With
`only` set, a break runs with every other rule taken out of the config:
two breaks trip another rule first under the full config.
"""

import re
import shutil
import subprocess
import sys
from pathlib import Path

# (what breaks, config, rule TLC must report, old text, new text, only)
BREAKS = [
    ("LoadSucceeded: drop the token guard", "Ios", "NoWrongImage",
     "ELSE IF t1.token # id THEN t1   \\* not in flight: no effects",
     "ELSE IF FALSE THEN t1", False),
    ("ApplyPlaceholder: do not blank without a hash", "Ios", "PlaceholderIsCurrent",
     "ELSE IF t1.hash = NoHash THEN [t1 EXCEPT !.screen = Blank]",
     "ELSE IF t1.hash = NoHash THEN t1", False),
    ("ApplyPlaceholder: do not blank without a hash", "Android", "PlaceholderIsCurrent",
     "ELSE IF t1.hash = NoHash THEN [t1 EXCEPT !.screen = Blank]",
     "ELSE IF t1.hash = NoHash THEN t1", False),
    ("PerformCancel: do not cancel the load", "Android", "NoWrongImage",
     "PerformCancel(t) == [CancelLoad(t, t.handle) EXCEPT !.handle = 0]",
     "PerformCancel(t) == [t EXCEPT !.handle = 0]", False),
    ("Reload: drop ~rkChanged", "Ios", "PreviousImageOnlyForSameKey",
     "keep == holdsImage /\\ ~rkChanged /\\ t1.screen.kind # \"blank\"",
     "keep == holdsImage /\\ t1.screen.kind # \"blank\"", False),
    ("Allowed: allow a placeholder over a loaded image", "Ios", "LoadedImageStays",
     "[] t.showing \\in {\"previous\", \"loaded\"} -> FALSE",
     "[] t.showing = \"previous\" -> FALSE\n    [] t.showing = \"loaded\" -> TRUE", False),
    ("Fail: do not blank the screen", "Ios", "FailedViewIsEmpty",
     "IF ~t1.spof THEN [t1 EXCEPT !.gen = @ + 1, !.screen = Blank]",
     "IF ~t1.spof THEN [t1 EXCEPT !.gen = @ + 1]", True),
    ("Reload: no cancelled completion for a superseded load", "Ios", "EventsBalanced",
     "ELSE [PerformCancel(t0) EXCEPT !.token = 0, !.open = @ - 1]",
     "ELSE [PerformCancel(t0) EXCEPT !.token = 0]", False),
    ("LoadFailed: leave token set", "Ios", "WaitsOnlyForRunningLoad",
     "ELSE [Fail([t1 EXCEPT !.token = 0, !.handle = 0, !.retryable = net], ph, FALSE)",
     "ELSE [Fail([t1 EXCEPT !.handle = 0, !.retryable = net], ph, FALSE)", True),
    ("PlaceholderDecoded: drop the d.gen = t.gen check", "Ios", "NoStalePlaceholderPaint",
     "IF d.gen = t.gen /\\ Allowed(t)", "IF Allowed(t)", False),
    ("PlaceholderDecoded: drop the Allowed(t) check", "Ios", "LoadedImageStays",
     "IF d.gen = t.gen /\\ Allowed(t)", "IF d.gen = t.gen", False),
    ("Reload: leave a running upgrade alone", "Ios", "UpgradeOnlyOverLoadedImage",
     "t0 == IF tr.upToken = 0 THEN tr ELSE [PerformCancel(tr) EXCEPT !.upToken = 0]",
     "t0 == tr", False),
    ("ViewGrows: count the upgrade as an onStart", "Ios", "EventsBalanced",
     "t0 == [s EXCEPT !.nloads = id, !.upToken = id,",
     "t0 == [s EXCEPT !.nloads = id, !.upToken = id, !.open = @ + 1,", False),
    ("ViewGrows: start over any showing, not only loaded", "Ios", "UpgradeOnlyOverLoadedImage",
     "/\\ s.showing = \"loaded\" /\\ s.token = 0 /\\ s.upToken = 0",
     "/\\ s.token = 0 /\\ s.upToken = 0", False),
    ("ApplyPlaceholder, shown inside the step: paint before the Allowed check", "Ios",
     "FailedViewIsEmpty",
     "  IF ~Allowed(t1) THEN IF t1.showing",
     "  IF ph = \"shown\" /\\ t1.hash # NoHash THEN [t1 EXCEPT !.screen = Placeholder(t1.hash)]\n"
     "  ELSE IF ~Allowed(t1) THEN IF t1.showing", False),
    ("Reload: leave retryable set", "Ios", "RetryOnlyAfterAFailure",
     "tr == [t EXCEPT !.retryable = FALSE]", "tr == t", False),
    ("Retry: leave retryable set", "Ios", "RetryOnlyAfterAFailure",
     "t0 == [s EXCEPT !.retryable = FALSE, !.showing = \"none\"]",
     "t0 == [s EXCEPT !.showing = \"none\"]", False),
    ("Retry: no onStart for the new load", "Ios", "EventsBalanced",
     "t2 == [NewLoad(t1, \"running\") EXCEPT !.token = id]",
     "t2 == [NewLoad(t1, \"running\") EXCEPT !.token = id, !.open = @ - 1]", False),
    ("Transaction: a showPlaceholderOnFailure-only change re-applies nothing", "Ios",
     "FailedViewIsEmpty",
     "t2 == IF needsPh \\/ (spofOnly /\\ t1.showing = \"failed\")",
     "t2 == IF needsPh", False),
    ("PlaceholderDecoded: a failed placeholder clears without the checks", "Ios",
     "LoadedImageStays",
     "                      ELSE [t EXCEPT !.screen = Blank]\n           ELSE t",
     "                      ELSE [t EXCEPT !.screen = Blank]\n"
     "           ELSE IF ~ok THEN [t EXCEPT !.screen = Blank] ELSE t", False),
    ("Drop: do not cancel the load", "Ios", "DroppedViewLoadsNothing",
     "  [(IF t.token = 0 /\\ t.upToken = 0 THEN t ELSE PerformCancel(t))\n"
     "     EXCEPT !.token = 0, !.upToken = 0, !.gen = @ + 1, !.retryable = FALSE]",
     "  [t EXCEPT !.token = 0, !.upToken = 0, !.gen = @ + 1, !.retryable = FALSE]", False),
    ("Drop: do not cancel the load", "Android", "DroppedViewLoadsNothing",
     "  [(IF t.token = 0 /\\ t.upToken = 0 THEN t ELSE PerformCancel(t))\n"
     "     EXCEPT !.token = 0, !.upToken = 0, !.gen = @ + 1, !.retryable = FALSE]",
     "  [t EXCEPT !.token = 0, !.upToken = 0, !.gen = @ + 1, !.retryable = FALSE]", False),
]


def config_with_only(text, rule):
    """The config with `rule` as its only invariant."""
    head = text.split("INVARIANTS")[0]
    return f"{head}INVARIANTS\n  {rule}\n"


def main():
    repo = Path(__file__).resolve().parent.parent
    model = repo / "verification/view-lifecycle"
    jar = repo / "tmp/tlc/tla2tools-v1.7.4.jar"
    if not jar.exists():
        sys.exit(f"error: {jar} is missing; run scripts/check-view-lifecycle.sh once")
    source = (model / "ViewLifecycle.tla").read_text()
    wanted = {int(n) for n in sys.argv[1:]}
    failures = 0
    for n, (name, config, rule, old, new, only) in enumerate(BREAKS, 1):
        if wanted and n not in wanted:
            continue
        label = f"{n:2} {config:7} {name}"
        if source.count(old) != 1:
            print(f"SKIP     {label}: text not found exactly once")
            failures += 1
            continue
        run = repo / f"tmp/tlc/break-{n}"
        shutil.rmtree(run, ignore_errors=True)
        run.mkdir(parents=True)
        (run / "ViewLifecycle.tla").write_text(source.replace(old, new))
        cfg = (model / f"{config}.cfg").read_text()
        (run / f"{config}.cfg").write_text(config_with_only(cfg, rule) if only else cfg)
        result = subprocess.run(
            ["java", "-XX:+UseParallelGC", "-cp", str(jar), "tlc2.TLC", "-workers", "auto",
             "-metadir", str(run / "states"), "-config", str(run / f"{config}.cfg"),
             str(run / "ViewLifecycle.tla")],
            capture_output=True, text=True)
        (run / "tlc.out").write_text(result.stdout + result.stderr)
        broken = re.search(r"^Error: Invariant (\w+) is violated", result.stdout, re.M)
        got = broken.group(1) if broken else f"no violation (exit {result.returncode})"
        if got == rule:
            print(f"ok       {label}: {rule}" + (" (checked alone)" if only else ""))
        else:
            print(f"FAILED   {label}: wanted {rule}, got {got}")
            failures += 1
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
