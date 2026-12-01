"""
SightLine scoring worker (SIG-68)

Finds days in Supabase that have windows with no score yet, scores every window of that day
together with the SIG-64 pipeline (../scoring_shreyas), writes the scores back, and marks the
day's chunks `scored`.

    python worker.py --once     # score everything that's waiting, then exit
    python worker.py --loop     # keep checking for new windows every 60 seconds

Scores are percentiles across the user's whole day (not within one chunk), so a boring clip's best
moment no longer scores as high as an exciting clip's best. When a new chunk arrives, the whole day
is re-ranked. Each chunk's raw signals are cached in cache/, so only the new chunk goes through
the models.

Needs a .env file next to this script (never commit it):
    SUPABASE_URL=https://<project>.supabase.co
    SUPABASE_KEY=<the secret / service_role key, same as backend's>
"""

import argparse
import json
import os
import sys
import tempfile
import time
from pathlib import Path

from dotenv import load_dotenv
from supabase import create_client

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "scoring_shreyas"))   # reuse the SIG-64 pipeline code
from pipeline import SIGNALS, Models, Timer, combine, load_config, probe, process_video  # noqa: E402

BUCKET = "footage"
PAGE = 1000                  # Supabase returns at most 1000 rows per request
SAVE_BATCH = 500             # windows written per request
CACHE = HERE / "cache"       # raw signals per chunk, so re-ranking a day doesn't re-run the models
READY = ["split", "scored", "recap_ready"]   # chunk statuses that have windows
MODEL_SETTINGS = ("clip", "people", "speech", "sample_fps", "clip_frames_per_window", "frame_long_side")


def connect():
    """Supabase client from the URL and key in .env."""
    load_dotenv(HERE / ".env")
    url, key = os.environ.get("SUPABASE_URL"), os.environ.get("SUPABASE_KEY")
    if not url or not key:
        sys.exit("Missing SUPABASE_URL or SUPABASE_KEY. Put them in ml/scoring_worker/.env")
    return create_client(url, key)


def fetch_all(make_query):
    """Every row of a query, 1000 at a time (one Supabase request returns at most 1000 rows).
    `make_query` builds a fresh query each time, because a query can only be run once."""
    rows, start = [], 0
    while True:
        page = make_query().range(start, start + PAGE - 1).execute().data
        rows += page
        if len(page) < PAGE:
            return rows
        start += PAGE


def days_waiting(sb, skip):
    """(user_id, date) of every day with at least one unscored window, minus days that failed this run."""
    rows = fetch_all(lambda: sb.table("windows").select("chunk_id, chunks(user_id, date)")
                     .is_("score", "null"))
    days = {(r["chunks"]["user_id"], r["chunks"]["date"]) for r in rows if r.get("chunks")}
    return sorted(days - skip)


def chunks_of_day(sb, user_id, date):
    """The day's chunks that have been split into windows."""
    return (sb.table("chunks").select("id, storage_path, status").eq("user_id", user_id)
            .eq("date", date).in_("status", READY).execute().data)


def windows_of(sb, chunk_id):
    """Every window of one chunk, scored or not, in time order."""
    return fetch_all(lambda: sb.table("windows").select("id, chunk_id, start_seconds, end_seconds")
                     .eq("chunk_id", chunk_id).order("start_seconds"))


def raw_signals(sb, chunk, wins, cfg, state):
    """Raw signals (clip, people, speech, quality) for each window of one chunk.
    Read from cache/ if this chunk was already run with exactly these windows and model settings
    (e.g. the same CLIP prompts); otherwise download the video, run the models, and save to cache/.
    Returns (rows, minutes of video run)."""
    spans = [[float(w["start_seconds"]), float(w["end_seconds"])] for w in wins]
    settings = json.loads(json.dumps({k: cfg.get(k) for k in MODEL_SETTINGS}))
    cache = CACHE / f"{chunk['id']}.json"
    if cache.exists():
        saved = json.loads(cache.read_text())
        if saved["windows"] == spans and saved.get("settings") == settings:
            return saved["rows"], 0.0
    if "models" not in state:                # load the models only when there's video to run
        print("Loading models...")
        state["models"] = Models(cfg)
    with tempfile.TemporaryDirectory() as tmp:
        video = Path(tmp) / Path(chunk["storage_path"]).name
        video.write_bytes(sb.storage.from_(BUCKET).download(chunk["storage_path"]))
        minutes = probe(video)[0] / 60
        rows = process_video(video, state["models"], cfg, Timer(), windows=[tuple(s) for s in spans])
    rows = [{f"raw_{s}": float(r[f"raw_{s}"]) for s in SIGNALS} for r in rows]
    CACHE.mkdir(exist_ok=True)
    cache.write_text(json.dumps({"windows": spans, "settings": settings, "rows": rows}))
    return rows, minutes


def score_day(sb, user_id, date, cfg, state):
    """Scores every window of one user's day together. Windows shorter than min_window_seconds
    (the ~0.3 s leftover at the end of each clip) get 0 and are left out of the ranking.
    Returns (chunks, {window_id: (window, score)}, minutes of video run through the models)."""
    min_len = max(float(cfg.get("selection", {}).get("min_window_seconds", 0.0)), 1e-3)
    out, usable, raws, minutes = {}, [], [], 0.0
    chunks = chunks_of_day(sb, user_id, date)
    for chunk in chunks:
        wins = windows_of(sb, chunk["id"])
        good = [w for w in wins if float(w["end_seconds"]) - float(w["start_seconds"]) >= min_len]
        out.update({w["id"]: (w, 0.0) for w in wins if w not in good})
        if good:
            rows, m = raw_signals(sb, chunk, good, cfg, state)
            usable += good
            raws += rows
            minutes += m
    if raws:
        weights = combine(raws, cfg)          # percentiles across the whole day -> score 0-1
        flat = sum(weights.values()) == 0     # every signal identical (e.g. one window): nothing to rank by
        out.update({w["id"]: (w, 0.5 if flat else r["score"]) for w, r in zip(usable, raws)})
    return chunks, out, minutes


def save(sb, scored):
    """Writes every window's score, 500 per request. Upsert needs the whole row, so the window's
    other columns are sent unchanged."""
    rows = [{"id": w["id"], "chunk_id": w["chunk_id"], "start_seconds": w["start_seconds"],
             "end_seconds": w["end_seconds"], "score": s} for w, s in scored.values()]
    for i in range(0, len(rows), SAVE_BATCH):
        res = sb.table("windows").upsert(rows[i:i + SAVE_BATCH]).execute()
        if not res.data:
            raise PermissionError(
                "Supabase updated 0 rows. The key can't write to `windows` because of "
                "row-level security; use the secret/service_role key in .env.")


def mark_scored(sb, chunks):
    """split -> scored (SIG-75). Chunks already scored or recap_ready are left alone."""
    ids = [c["id"] for c in chunks if c["status"] == "split"]
    if ids:
        sb.table("chunks").update({"status": "scored"}).in_("id", ids).execute()


def run_once(sb, cfg, state):
    """Scores days until none are waiting. Returns how many windows were written."""
    failed, done = set(), 0
    while True:
        days = days_waiting(sb, failed)
        if not days:
            return done
        for user_id, date in days:
            try:
                t0 = time.perf_counter()
                chunks, scored, minutes = score_day(sb, user_id, date, cfg, state)
                save(sb, scored)
                mark_scored(sb, chunks)
            except PermissionError:
                raise                            # wrong key: no point trying other days
            except Exception as e:               # bad video, network blip...: skip this day this run
                print(f"  {date} (user {str(user_id)[:8]}): FAILED ({type(e).__name__}: {e})")
                failed.add((user_id, date))
                continue
            done += len(scored)
            took = time.perf_counter() - t0
            state["minutes"] = state.get("minutes", 0.0) + minutes
            state["seconds"] = state.get("seconds", 0.0) + took
            print(f"  {date} (user {str(user_id)[:8]}): {len(chunks)} chunks, {len(scored)} windows "
                  f"ranked together, {minutes:.1f} min of new video | {took:.1f}s")


def main():
    ap = argparse.ArgumentParser(description="SightLine scoring worker (SIG-68)")
    mode = ap.add_mutually_exclusive_group(required=True)
    mode.add_argument("--once", action="store_true", help="score everything waiting, then exit")
    mode.add_argument("--loop", action="store_true", help="keep checking every --interval seconds")
    ap.add_argument("--interval", type=int, default=60)
    ap.add_argument("--config", default=str(HERE.parent / "scoring_shreyas" / "config.yaml"))
    args = ap.parse_args()

    sb = connect()
    cfg = load_config(args.config)
    state = {}
    while True:
        try:
            n = run_once(sb, cfg, state)
            if n:
                print(f"Scored {n} window(s). New video so far: {state['minutes']:.1f} min "
                      f"in {state['seconds']:.0f}s.")
            elif args.once:
                print("Nothing to score. (If you expected windows, check SUPABASE_KEY is the "
                      "secret key: with the anon key, row-level security hides every row.)")
        except PermissionError as e:
            sys.exit(str(e))
        except Exception as e:                   # e.g. Supabase unreachable: report, try again later
            if args.once:
                raise
            print(f"Run failed ({type(e).__name__}: {e}); retrying in {args.interval}s")
        if args.once:
            return
        time.sleep(args.interval)


if __name__ == "__main__":
    main()