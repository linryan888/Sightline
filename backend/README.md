# Sightline Backend

API + worker: accepts uploaded footage, runs ML scoring, selects clips,
assembles recaps.

TODO: flesh out `main.py` into a proper FastAPI app package (routes, models,
schemas, services, worker).

## Running locally

Follow [Running locally in the root README](../README.md#running-locally).
Run Docker Compose from the repository root, one level above this folder.

`Dockerfile` packages the current `main:app` FastAPI starter with Python 3.11,
FFmpeg, and the dependencies in `requirements.txt`. The container runs Uvicorn
as an unprivileged user on port 8000. Compose passes the root `.env` file to
the API at runtime; secrets are excluded from the backend image.

## Run the backend

Install and start Docker Desktop. From the repository root—the folder containing `docker-compose.yml`—copy the environment template:

```powershell
Copy-Item .env.example .env
```

On macOS or Linux:

```sh
cp .env.example .env
```

Fill in `SUPABASE_URL` and `SUPABASE_KEY` in your local `.env`. Use the Project URL and server-side secret key from the same Supabase project. Never commit `.env` or share the key in screenshots.

Before testing, confirm:

- The tables defined in `backend/schema.sql` exist in Supabase.
- A private Storage bucket named `footage` exists.
- A test user exists under Supabase Authentication → Users.

The initial schema enables row-level security without client access policies. This development backend uses a server-side key; authentication and user authorization remain follow-up work.

Start the backend:

```sh
docker compose up --build
```

Wait for startup, then open http://127.0.0.1:8000/docs.

## Test video upload and retrieval

1. Expand `POST /chunks/upload` and click **Try it out**.
2. Select a small MP4 file.
3. Enter the UUID of an existing Supabase Auth test user and a date in `YYYY-MM-DD` format.
4. Click **Execute**. Expect HTTP **201**. Note the returned chunk `id`.
5. Expand `GET /chunks` and click **Try it out**.
6. Enter the same user ID and date, then click **Execute**.
7. Expect HTTP **200** and confirm the uploaded chunk's `id` appears in the response.

The upload creates a file in `footage`, a metadata row in `chunks`, and one row in `windows` per 5 seconds of video. The chunk's `status` becomes `split`, or `split_failed` if the video could not be split (the file and chunk are kept). Repeating the upload creates another record.

## Verification

The updated PR #5 code was built with Docker and tested against Supabase using a one-second MP4. Automated checks confirmed successful upload, retrieval, the metadata row, and that the stored video matched the original. Manual testing through `/docs` also confirmed that the uploaded chunk appeared in retrieval results.

A final fresh-clone check from merged `main` commit `448fd9b` passed. The backend started successfully with `docker compose up --build` and became healthy. Testing through `/docs` with a small MP4 and an existing Supabase Auth user returned HTTP **201** for upload and HTTP **200** for retrieval, with the uploaded record present. The stored video and metadata were also verified in Supabase. Credentials remained in the local, gitignored `.env`; no secrets were committed.

## Stop the backend

Press **Ctrl+C**, then remove the stopped containers and network:

```sh
docker compose down
```

## Chunk Endpoint Authentication

Both video chunk endpoints require a valid Supabase Auth access token.

Include the token in the HTTP Authorization header:

Authorization: Bearer <access_token>

The backend validates the token with Supabase Auth and obtains the authenticated user's ID.

The client no longer supplies a user_id parameter. The backend uses the authenticated user ID for both storage paths and database queries.

### Upload a video chunk

POST /chunks/upload

Required:

- Authorization: Bearer token
- file: video file
- date: YYYY-MM-DD

Example:

```bash
curl -X POST "http://localhost:8000/chunks/upload" \
  -H "Authorization: Bearer $TOKEN" \
  -F "file=@test.mp4;type=video/mp4" \
  -F "date=2026-11-07"
```

Successful response: HTTP 201 Created. The response comes back as soon as the file is saved and the chunk's row exists (`status` is `uploaded`). Splitting into windows and starting the ML happen right after the response, so the chunk becomes `split` (or `split_failed`) a few seconds later.

### Register a video the app uploaded itself

POST /chunks/register

For videos the iOS app uploads straight to the `footage` bucket (see "Faster uploads" in `ios/README.md`). The backend checks the path, adds the chunk's row, and answers. Then it downloads the file, splits it, and starts the ML, like `/chunks/upload`.

Required:

- Authorization: Bearer token
- JSON body: `storage_path` (must be `<your user id>/<date>/<file name>`) and `date` (YYYY-MM-DD)

Example:

```bash
curl -X POST "http://localhost:8000/chunks/register" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"storage_path": "<user id>/2026-11-07/<32 hex>_test.mp4", "date": "2026-11-07"}'
```

Successful response: HTTP 201 Created. Registering the same path again returns the first record. Errors: 400 for a path outside your folder for that date, 404 if no file is at the path.

### Retrieve video chunks

GET /chunks?date=YYYY-MM-DD

Example:

```bash
curl "http://localhost:8000/chunks?date=2026-11-07" \
  -H "Authorization: Bearer $TOKEN"
```

Successful response: HTTP 200 OK.

### Authentication errors

- Missing token: HTTP 401 Unauthorized
- Invalid or expired token: HTTP 401 Unauthorized

The Supabase secret API key must remain on the backend and must never be included in iOS application code.

## Recap playback and Gallery calendar

Both endpoints require the same `Authorization: Bearer <access_token>` header as
the chunk endpoints. The user ID comes from the validated token (SIG-58), so
there is no `user_id` query parameter.

- `GET /recaps?date=2026-11-23` returns
  `{"date":"2026-11-23","url":"<signed playback URL>","created_at":"<timestamp>"}`.
  The URL is valid for one hour. Request a fresh URL after it expires.
  If multiple recap rows exist for a day, the newest `created_at` is used.
  A day without a recap returns 404 with `No recap available for YYYY-MM-DD yet`.
- `GET /recaps/days?month=2026-11` returns
  `{"dates":["2026-11-01","2026-11-23"]}` in ascending order, without duplicates.
  A month without recaps returns `{"dates":[]}`.

Missing or invalid tokens return 401, invalid date/month parameters return 422,
and database or signing failures return 502.

### Check live playback

1. Confirm the private `recaps` bucket and `recaps` table exist. Use a recap
   already uploaded for your test user, or upload a small MP4 using
   `python ml/recap/upload.py USER_ID YYYY-MM-DD path/to/clip.mp4`.
   That script reads credentials privately from `ml/recap/.env`.
2. Start the backend and open `/docs`. Click **Authorize** and enter the test
   user's Supabase Auth access token. Keep tokens and server keys private.
3. Execute `GET /recaps` with the recap date. Expect 200 and open the returned
   `url` in a browser to confirm video playback.
4. Execute `GET /recaps/days` with the corresponding month and confirm that date
   appears. Check a day without a recap returns 404.

### Run backend tests without Supabase credentials

From the repository root, with Python 3.11+ and FFmpeg/ffprobe on PATH:

```sh
python -m pip install -r backend/requirements-dev.txt
python -m pytest backend -q
```

Recap tests use a fake Supabase client for database, Storage, and token checks;
they do not read `.env` or make network requests. Splitter tests generate a small
video locally with FFmpeg. The default splitter window is 5 seconds; callers
can still explicitly request a different size.
## Chunk Pipeline Statuses

Each video chunk moves through the following statuses:

| Status         | Meaning                                          |
| -------------- | ------------------------------------------------ |
| `uploaded`     | Video has been uploaded and its metadata saved   |
| `split`        | Video has been split into windows                |
| `split_failed` | Splitting failed; the uploaded video is retained |
| `scored`       | All windows have received scores                 |
| `recap_ready`  | Recap generation has completed                   |

Normal progression:

`uploaded` → `split` → `scored` → `recap_ready`

Failure path:

`uploaded` → `split_failed`

The upload and register endpoints create a chunk with status `uploaded` and answer.
The splitting process then runs in the background and updates it to `split` or `split_failed`.

The scoring worker should set `scored` only after all windows have scores.
The recap pipeline should set `recap_ready` once the recap is available.
These final two responsibilities must be coordinated with the relevant teammates.

### Retrieve a chunk's scoring progress

`GET /chunks/{chunk_id}`

Requires a valid Supabase Bearer token.

Returns the chunk record, total number of windows, and number of
scored windows.

A window counts as scored when its `score` is not null.
A score of `0.0` counts as scored.

### Retrieve daily pipeline status

`GET /pipeline/status?date=YYYY-MM-DD`

Requires a valid Supabase Bearer token.

Returns the number of the authenticated user's chunks in each status.

The backend obtains the user ID from the authentication token rather
than accepting it as a query parameter.

<!-- For iOS: starting the ML after app uploads -->
## Starting the ML right after an upload

After a successful upload and split, the backend can ask GitHub Actions to run
the ML pipeline at once (`.github/workflows/ml-pipeline.yml`), instead of
waiting for its 15-minute schedule. See `ml_trigger.py`. It's optional: without
the token below, nothing changes. Supabase can do the same without a backend
redeploy; see `ml/README.md`, "Starting the ML right after an upload". Use one
or the other, not both.

1. On GitHub: **Settings (your profile) → Developer settings → Fine-grained
   tokens → Generate new token**. Repository access: only `linryan888/Sightline`.
   Permissions: **Actions: Read and write** (lets it start a workflow, not
   change code). Nothing else. A fine-grained token can only be made by the
   repo's owner (linryan888), since the repo belongs to their account.
2. Add it to the backend's environment as `GITHUB_DISPATCH_TOKEN` (on Render:
   the service's **Environment** tab; locally: the root `.env`).
   `GITHUB_REPO` is optional and defaults to `linryan888/Sightline`.
3. Redeploy. The request runs in the background and never slows or fails an
   upload; problems only show in the server log.

