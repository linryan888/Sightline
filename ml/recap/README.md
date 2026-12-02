# Stitch ( `Stitch.py`)

This function/script processes a pre-scored CSV file and a directory of source videos to automatically generate a compiled recap `.mp4` file. It is the video processor in the pipeline and will execute physical cuts and merges using FFmpeg without re evaluating any algorithms.

## Requirements

* Python 3.x
*  `pandas`
* FFmpeg ( `brew install ffmpeg` on macOS)

## Usage

Run the script from the command line by passing these 3 required args:

python stitch.py <scores_csv> <video_dir> <out_path>

Example Execution:

python stitch.py scores.csv ../scoring_david/ recap.mp4

## Inputs

###1.  `scores.csv`
A CSV file containing the scored 5-second video windows. The script requres the following columns to execute the extraction logic correctly:

* `video`: The exact filename of the source video (e.g., `five_min_vid.MOV`)
* `start_seconds`: The start time of the clip in seconds (float)
* `end_seconds`: The end time of the clip in seconds (float)
* `score`: The calculated algorithmic score for the window (float)

### 2. Video Directory (`video_dir`)
A local directory containing all source video files referenced in the `video` column of the CSV. File names in this directory must perfectly match the CSV references to prevent execution failure

## Output

### `<out_path>` (e.g., `recap.mp4`)
Output is a single merged `.mp4` file containing the compiled highlight.

* Duration: It targets 60 seconds (max of 5 second clips). However, the final duration depends on the number of valid rows in source CSV. 

* Selection logic: clips are prioritized and extracted in desc. order based on the 'score' metric

* Pacing filter: there is a strict 20 secong gap filter to reject overlapping timelines and ensure the highlight video spans the chronological udration of the source footage

* Chronology: selected clips are chronologically sorted by `start_seconds` prior to rendering

* Encoding: standarized to  `libx264` with the `yuv420p` pixel format to ensure native Apple quicktime functionality and iOS playback compatibility. For windows, the `libx264` and `yuv420p` will also play fine with windows media player and modern web browsers.


## Run the whole pipeline

### Prerequisites
- FFmpeg installed (`brew install ffmpeg` on macOS)
- Python dependencies installed for `ml/scoring_worker` and `ml/recap` (`supabase`, `python-dotenv`, `pandas`, and the scoring worker's ML packages)
- `.env` files at `ml/recap/.env` and `ml/scoring_worker/.env`, each containing `SUPABASE_URL` and `SUPABASE_KEY`


- Video chunks uploaded via the backend (`POST /chunks/upload`) so `split` chunks exist in Supabase

### Initiate both terminals side by side

**terminal 1 — Scoring worker** (polls for unscored chunks and writes window scores to `windows`):
```bash
cd ml/scoring_worker
python worker.py --loop
```

**terminal 2 — Recap worker** (polls every 60s for scored days without a recap, stitches `recap.mp4`, uploads it to the `recaps` bucket, and writes the row to the `recaps` table):
```bash
cd ml/recap
python run_day.py --loop
```

If all existing days already have recaps, `run_day.py --loop` skips them and stays silent until new scored data arrives

### Single run commands (for testing)
- Score pending chunks once: `python worker.py --once` (from `ml/scoring_worker`)
- Build a single day's recap: `python run_day.py <user_id> <YYYY-MM-DD>` (from `ml/recap`)