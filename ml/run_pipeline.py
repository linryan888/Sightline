# For iOS: runs scoring + recaps once, so the app gets recaps without a laptop
"""
Runs the whole ML side once, then exits:
  1. scores every window that's waiting (scoring_worker/worker.py), then
  2. makes or re-makes every recap that's due (recap/run_day.py).

Made for GitHub Actions (.github/workflows/ml-pipeline.yml), so nothing has to keep
running on someone's laptop. Works locally too, from the ml/ folder:

    python run_pipeline.py           # do all the waiting work, then exit
    python run_pipeline.py --check   # only report whether there is work (no ML libraries needed)

Needs SUPABASE_URL and SUPABASE_KEY (the secret / service_role key) as environment
variables, or in ml/recap/.env like run_day.py.

Prints no user IDs or video links: the repo is public, so its Actions logs are too.
"""

import argparse
import os
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / "recap"))
sys.path.insert(0, str(HERE / "scoring_worker"))

import run_day  # noqa: E402  (recap side; only needs supabase + pandas)


def has_unscored_windows(sb):
    return bool(sb.table("windows").select("id").is_("score", "null").limit(1).execute().data)


def report(name, value):
    """Prints a result and hands it to later GitHub Actions steps."""
    print(f"{name}={value}")
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as out:
            out.write(f"{name}={value}\n")


def main():
    ap = argparse.ArgumentParser(description="Score waiting footage and make due recaps, once.")
    ap.add_argument("--check", action="store_true", help="only report whether there's work")
    args = ap.parse_args()

    sb = run_day.connect()

    if args.check:
        unscored = has_unscored_windows(sb)
        due = run_day.due_days(sb)
        print(f"Unscored windows: {'yes' if unscored else 'no'}. Recaps due: {len(due)}.")
        report("work", "true" if unscored or due else "false")
        return

    # 1. Scoring. Heavy imports (torch, CLIP, YOLO) only happen here.
    import worker
    os.chdir(HERE / "scoring_worker")  # YOLO looks for (and downloads) yolo11n.pt here
    cfg = worker.load_config(str(HERE / "scoring_shreyas" / "config.yaml"))
    scored = worker.run_once(sb, cfg, {})
    print(f"Scored {scored} window(s).")

    # 2. Recaps. One failing day doesn't stop the others.
    failures = 0
    due = run_day.due_days(sb)
    print(f"Recaps due: {len(due)}.")
    for number, (user_id, day) in enumerate(due, 1):
        try:
            run_day.run_day(sb, user_id, day, show_link=False)
            print(f"Recap {number} of {len(due)} ({day}): done.")
        except Exception as e:
            failures += 1
            print(f"Recap {number} of {len(due)} ({day}): FAILED ({type(e).__name__}: {e})")
    if failures:
        sys.exit(f"{failures} recap(s) failed.")


if __name__ == "__main__":
    main()
