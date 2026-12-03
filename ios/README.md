# SightLine (iOS)

## Backend Link
 - https://sightline-eyw3.onrender.com

## Requirements

- macOS with Xcode 26 or newer (Xcode doesn't run on Windows)
- An Apple ID signed in to Xcode (Xcode → Settings → Accounts). A free account works.
- An iPhone and a USB cable

## Running the app

### 1. Clone

```bash
git clone <REPO_URL>
cd <REPO_NAME>/ios
```

### 2. Create your secrets file

`Secrets.xcconfig` is gitignored, so a fresh clone does not have it. Copy the template and fill it in:

```bash
cp SightLine/App/Secrets.example.xcconfig SightLine/App/Secrets.xcconfig
```

Then open `SightLine/App/Secrets.xcconfig` and set:

```
SUPABASE_URL = https:/$()/YOUR-PROJECT.supabase.co
SUPABASE_ANON_KEY = YOUR-ANON-KEY

API_BASE_URL = https:/$()/sightline-eyw3.onrender.com

TEST_USER_EMAIL = test-user@example.com
TEST_USER_PASSWORD = test-user-password
```

- `SUPABASE_URL` and `SUPABASE_ANON_KEY` come from the Supabase dashboard → Project Settings → API. Use the anon/publishable key, never the secret one.
- `API_BASE_URL` is the backend the app uploads to: the deployed one above, or your own computer while testing locally (see [Testing the upload](#testing-the-upload-debug-builds)).
- `TEST_USER_*` is optional. The app has a sign-in screen now; if these are set, debug builds add a one-tap **Use test user** button to it. The user comes from Supabase → Authentication → Users. Ask on Slack for the shared test user's details, and don't paste them anywhere public, including AI chats.

The project reads this file through `SightLine/App/Config.xcconfig`. If a value is missing, the app still builds and shows "`<KEY>` isn't set" when it needs that value.

> Write the URL as `https:/$()/…`. In `.xcconfig` files, `//` starts a comment, so a plain `https://…` gets cut off at `https:`.

### 3. Select your signing team

1. Open `SightLine.xcodeproj` in Xcode.
2. Select the **SightLine** project in the navigator → **SightLine** target → **Signing & Capabilities**.
3. Check **Automatically manage signing** and choose your **Team**.
4. If Xcode reports that the bundle identifier is unavailable, change **Bundle Identifier** to something unique (for example, `com.<yourname>.SightLine`).

Please don't commit the team or bundle ID change. It's specific to your Apple account.

Using the Meta glasses also needs the Meta AI app and Developer Mode. See [GLASSES.md](GLASSES.md).

### 4. Build to your phone

1. Plug in your iPhone, unlock it, and tap **Trust** when it asks about this computer.
2. Turn on Developer Mode: **Settings → Privacy & Security → Developer Mode**, then restart the phone.
3. In Xcode's toolbar, select your iPhone as the run destination.
4. Press **⌘R**.

On a free Apple account, the first launch will be blocked. Go to **Settings → General → VPN & Device Management**, tap your developer profile, and choose **Trust**. Apps signed with a free account expire after 7 days, so rebuild to reinstall.

<!-- For iOS: overview of the app's screens -->
## What's in the app

### Home screen

- **Today's recap**: the big card at the top opens the recap screen for today.
- **Captures**: photos and videos from the glasses, plus (with permission) the last 7 days of the iPhone's Photos library, which is where the Meta AI app saves glasses videos. Nothing is uploaded until you open a video and tap **Add to recap** (`Services/PhoneLibrary.swift`, `Views/PhoneCaptureViews.swift`).
- **Choose a video from Photos**: pick any video with the system picker; only that video is shared with the app (`Views/PhotoUploadButton.swift`). Debug builds also have **Upload test clip** and **Choose a video from Files**.
- **Account menu** (person icon): sign out, and light / dark mode (`Views/Appearance.swift`).

### Uploading

- Every video is converted to a small `.mp4` first (`Services/VideoTranscoder.swift`): long side at most 1280 px, under 45 MB, HEVC (H.265) on any iPhone that has an HEVC encoder (H.264 otherwise). HEVC is about half the size of H.264 at the same quality, so uploads take about half as long. The backend and ML read it with FFmpeg / OpenCV as before.
- An `.mp4` that's already small (2 Mbps or less) is sent as it is.
- Videos longer than 60 seconds open a trim screen to pick which 60 seconds to upload (`Views/VideoTrimmer.swift`).
- See [Faster uploads](#faster-uploads) for how the file reaches Supabase.

### Recap screen

`Views/RecapPlayerView.swift` and `Views/DayVideosPager.swift`.

- A strip of the last two weeks (a dot marks days with a recap) and a calendar for older days.
- The player is a pager. Swipe, or tap a thumbnail below it:
  1. **Recap**: the day's recap video from the ML pipeline, if it's been made.
  2. **Best moments**: see [Best moments](#best-moments).
  3. **Each uploaded video in full**, with a bar of its rated moments (taller bar = more going on; tap one to jump there; pink = used in the recap) and a **Delete** button. Long-press a thumbnail to delete too.
- Whatever is on screen starts playing by itself; when a video ends, the next page starts.
- Only the video on screen and the ones next to it are loaded, so opening a day with many videos doesn't download all of them.
- While the recap is being made, the screen shows the pipeline's progress (`Views/PipelineProgressView.swift`) and checks again every 30 seconds. If the day has uploads, the videos and Best moments show meanwhile. If the recap can't be loaded at all, they still show, under a **Try again** line.
- The video pages need the read rules in [Moment ratings](#moment-ratings) (clips) and [Deleting videos](#deleting-videos) (video files). Without them, only the recap shows.

### Best moments

A recap of the day's best moments, put together on the phone (`Services/BestMomentsReel.swift`). It shows up as soon as the day's moments are rated, so there's something to watch before the ML pipeline has made the recap, or while it's re-making it after a delete. It's the first page while there's no recap, and the second page (right after the recap) once there is one.

- It uses the same moments the recap uses (`DayScores.recapPicks`, the same rule as `ml/recap/stitch.py`): the highest-rated moments, at most 12, at least 20 seconds apart within a video. They play in the order they happened.
- Nothing is uploaded or downloaded up front. AVFoundation streams just those seconds of the full videos, joined into **one video with one timeline**.
- Videos with the same rotation and nearly the same shape (e.g. 716×960 and 724×960) are joined directly, which plays everywhere. When portrait and landscape are mixed, each moment is turned upright and fitted into one frame with black bars. That step needs an `AVVideoComposition`, which iPhones play but the iOS Simulator doesn't, so the Simulator falls back to playing the moments one after another.

### Ratings screen

The **Ratings** button on the recap screen (`Views/MomentRatingsView.swift`). The ML scores every 5 seconds of video from 0 to 1, compared with the rest of the same day, so the app shows them in plain words instead of numbers (`Views/MomentRating.swift`):

| Rating | Score | Shown as |
|---|---|---|
| **Highlight** | 0.75 and up | One of the best moments of your day |
| **Good** | 0.50 – 0.74 | More going on than most of your day |
| **Okay** | 0.25 – 0.49 | An ordinary moment |
| **Quiet** | below 0.25 | Not much happening, like walking or an empty room |

- A **How ratings work** card at the top explains this to people who don't know how the scoring works.
- Every moment is listed best first; ★ marks the ones used in the recap. A highlight without a ★ was too close to a better moment from the same video.
- At the bottom, each uploaded video with its progress (Getting ready… / Checking… / Checked) and a delete option.

## Testing the upload (debug builds)

Debug builds show an **Upload test clip** button at the top of the home screen. It sends `SightLine/Resources/test-clip.mp4` to `POST /chunks/upload`. Saved glasses videos get an **Upload to backend** button on their detail screen. Each button shows **Uploaded** with the new chunk's ID, or the error.

Code: `Networking/APIClient.swift` (base URL and error handling), `Services/UploadService.swift` (the multipart request), `Networking/AuthSession.swift` (sign-in, kept in the Keychain and refreshed automatically), and `Views/LoginView.swift` (the sign-in screen). Sign out from the person icon on the home screen.

A successful upload puts the file in the Supabase Storage `footage` bucket under `<user id>/<date>/` and adds a row to the `chunks` table. The backend answers as soon as the row exists (`status` is `uploaded`); a moment later its `status` becomes `split` once the backend has cut the video into 5-second windows. See [Faster uploads](#faster-uploads) for how the app sends the file.

### Try the same request with curl first

If curl works and the app doesn't, the problem is in the Swift code, not the backend. On Windows PowerShell, type `curl.exe` instead of `curl`, put each command on one line, and leave out the trailing `\`.

```sh
# 1. Sign in as the test user and copy "access_token" from the response
curl -X POST "https://YOUR-PROJECT.supabase.co/auth/v1/token?grant_type=password" \
  -H "apikey: YOUR-ANON-KEY" -H "Content-Type: application/json" \
  -d '{"email": "test-user@example.com", "password": "test-user-password"}'

# 2. Upload the test clip with that token
curl -X POST "https://sightline-eyw3.onrender.com/chunks/upload" \
  -H "Authorization: Bearer ACCESS_TOKEN" \
  -F "file=@SightLine/Resources/test-clip.mp4;type=video/mp4" \
  -F "date=2026-11-17"
```

Expect HTTP 201 and a JSON `chunk` with an `id`. The deployed backend sleeps when idle, so the first request can take up to a minute.

### Using a backend running on your computer

Use this when the deployed backend is down or you're testing backend changes.

1. Start the backend with Docker ([backend/README.md](../backend/README.md)). Before you do, edit `docker-compose.yml` on your machine only: change `"127.0.0.1:8000:8000"` to `"8000:8000"` so your phone can reach it. Don't commit that change.
2. Find the computer's Wi-Fi IP address. On a Mac, run `ipconfig getifaddr en0`. On Windows, run `ipconfig` and use the Wi-Fi adapter's IPv4 address. Connect the phone to the same Wi-Fi network.
3. In `Secrets.xcconfig`, set `API_BASE_URL = http:/$()/192.168.x.x:8000`, then rebuild.
4. When iOS asks to find devices on your local network, tap **Allow**. On Windows, also allow Docker through the firewall on private networks.

Plain `http://` to local IP addresses works because `SightLine-Info.plist` sets `NSAllowsLocalNetworking`, an App Transport Security exception meant for local testing only. The deployed backend uses `https`.

<!-- For iOS: recaps read straight from Supabase -->
## Recaps straight from Supabase (while Render is out of date)

If the deployed backend doesn't have `GET /recaps` yet, the app reads the
recap directly from Supabase as the signed-in user
(`SightLine/Services/SupabaseRecaps.swift`). Supabase blocks that until
these two **read-only** rules exist. Each user can only see their own recaps,
and nobody can change or delete anything through them.

Paste into Supabase → **SQL Editor** → **Run**:

```sql
-- Signed-in users can read their own rows in the recaps table
create policy "Users read their own recaps" on public.recaps
  for select to authenticated
  using (user_id = (select auth.uid()));

-- ...and get a link to their own recap videos (<user_id>/<date>/recap.mp4)
create policy "Users read their own recap videos" on storage.objects
  for select to authenticated
  using (bucket_id = 'recaps' and (storage.foldername(name))[1] = (select auth.uid())::text);
```

To undo:

```sql
drop policy "Users read their own recaps" on public.recaps;
drop policy "Users read their own recap videos" on storage.objects;
```

A recap still has to exist: `ml/recap/run_day.py` makes them. Without the
rules (or before a recap is made) the app shows "No recap for this day yet".

<!-- For iOS: ML ratings in the app -->
## Moment ratings

The recap screen's **Ratings** button lists the day's moments with their ML
ratings in plain words (Highlight / Good / Okay / Quiet, see
[Ratings screen](#ratings-screen)), best first, and stars the ones the recap
uses (same rule as `ml/recap/stitch.py`). The same scores drive
[Best moments](#best-moments) and the moment bars on the recap screen. `ml/scoring_worker` saves each score in the `windows`
table, and the app reads them straight from Supabase as the signed-in user
(`SightLine/Services/SupabaseScores.swift`). Supabase blocks that until these
two **read-only** rules exist. Each user only sees their own clips and scores.

Paste into Supabase → **SQL Editor** → **Run**:

```sql
-- Signed-in users can read their own uploaded clips
create policy "Users read their own chunks" on public.chunks
  for select to authenticated
  using (user_id = (select auth.uid()));

-- ...and the scored moments of those clips
create policy "Users read their own windows" on public.windows
  for select to authenticated
  using (exists (
    select 1 from public.chunks c
    where c.id = windows.chunk_id and c.user_id = (select auth.uid())
  ));
```

To undo:

```sql
drop policy "Users read their own chunks" on public.chunks;
drop policy "Users read their own windows" on public.windows;
```

Moments only have scores after `ml/scoring_worker/worker.py` has run. Without
the rules the app falls back to `GET /chunks/{chunk_id}` on the backend, which
only sends "x of y rated" counts. A longer-term option is for the backend's
`get_chunk` to also return the list:

```python
windows_result = (
    supabase.table("windows")
    .select("start_seconds, end_seconds, score")
    .eq("chunk_id", str(chunk_id))
    .order("start_seconds")
    .execute()
)
...
return {
    "chunk": chunk,
    "total_windows": total_windows,
    "scored_windows": scored_windows,
    "windows": windows,  # [{"start_seconds": 0, "end_seconds": 5, "score": 0.82}, ...]
}
```

<!-- For iOS: deleting videos in the app -->
## Deleting videos

On the recap screen, tap **Delete** under a full video (or long-press its
thumbnail). On the **Ratings** screen, tap the trash can or swipe left on a
video under **Videos**, e.g. a video that was uploaded twice (the list marks
those "Same video as Clip 1"). The app removes the clip, its ratings and the
video file, and `ml/recap/run_day.py --loop` re-makes that day's recap without
it (`SightLine/Services/ClipDeleter.swift`). Until it's re-made, the recap
screen shows Best moments.

The rule below that lets users read their own footage is also what lets the
recap screen play each full video.

Supabase only allows this after this one-time setup. It only adds things:
a function that deletes one clip **only if it belongs to the signed-in user**,
and two rules so users can remove (and read) their own video files.

Paste into Supabase → **SQL Editor** → **New query** → **Run**:

```sql
-- Deletes one of the signed-in user's clips with its rated moments, and the
-- day's recap row so run_day.py --loop re-makes it. Returns the video's path.
create function public.delete_my_clip(clip_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  clip_path text;
  clip_day date;
begin
  select c.storage_path, c.date into clip_path, clip_day
  from public.chunks c
  where c.id = clip_id and c.user_id = (select auth.uid());

  if clip_path is null then
    raise exception 'That video was not found, or it is not yours.';
  end if;

  delete from public.windows where chunk_id = clip_id;
  delete from public.chunks where id = clip_id;
  delete from public.recaps where user_id = (select auth.uid()) and date = clip_day;
  return clip_path;
end;
$$;

-- Only signed-in users may call it
revoke execute on function public.delete_my_clip(uuid) from public, anon;
grant execute on function public.delete_my_clip(uuid) to authenticated;

-- Users can read and remove their own uploaded files (<user_id>/<date>/...)
create policy "Users read their own footage" on storage.objects
  for select to authenticated
  using (bucket_id = 'footage' and (storage.foldername(name))[1] = (select auth.uid())::text);

create policy "Users delete their own footage" on storage.objects
  for delete to authenticated
  using (bucket_id = 'footage' and (storage.foldername(name))[1] = (select auth.uid())::text);
```

To undo:

```sql
drop function public.delete_my_clip(uuid);
drop policy "Users read their own footage" on storage.objects;
drop policy "Users delete their own footage" on storage.objects;
```

## Faster uploads

Before sending a video, the app asks the backend (`GET /openapi.json`) whether it has `POST /chunks/register`. That request also wakes the backend: on Render's free plan it goes to sleep when idle and needs about a minute to start. The app asks as soon as a video is picked, so the wake-up overlaps converting the video.

- **Backend has `/chunks/register`, and the rule below exists:** the app uploads the video straight to the `footage` bucket, then calls `POST /chunks/register` with its path. The video travels once instead of twice (phone → backend → storage).
- **Otherwise:** the app uses `POST /chunks/upload`, as before.

Code: `Services/UploadService.swift`.

Add this in **Supabase → SQL Editor** (it only adds a rule). It lets signed-in users upload files into their own `<user id>/` folder in `footage`, the same folder the backend uses:

```sql
create policy "Users upload their own footage" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'footage' and (storage.foldername(name))[1] = (select auth.uid())::text);
```

To undo:

```sql
drop policy "Users upload their own footage" on storage.objects;
```

Keeping the backend awake is the other big speed-up. On Render, an instance type above Free doesn't sleep.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| "`API_BASE_URL` isn't set" (or another key) | `Secrets.xcconfig` is missing or the value is empty | Repeat step 2, then rebuild |
| Values in `Secrets.xcconfig` are ignored | The target isn't based on `Config.xcconfig` | Project → Info → Configurations → set the **SightLine** target to **Config** for Debug and Release |
| "Server returned 401" | Token missing or expired | Sign out (person icon) and sign in again; sign in with curl to confirm the account works |
| "That email and password don't match." | Wrong email/password, or the user isn't in this Supabase project | Check Supabase → Authentication → Users; the user must have an email provider and a password |
| "Email not confirmed" | The user was created without confirming | In Supabase, create the user with **Auto Confirm User** checked |
| "Could not connect to the server" (local backend) | Phone can't reach your computer | Same Wi-Fi network, Docker port changed to `8000:8000`, Local Network allowed, firewall open |
| "The request timed out" (deployed backend) | The server was waking up | Tap again |
| Supabase URL is just `https:` | `//` treated as a comment | Use `https:/$()/` |
| "No signing certificate" / "Failed to register bundle identifier" | Wrong team, or bundle ID already taken | Repeat step 3 and change the bundle ID |
| Phone not listed as a destination | Not trusted, or Developer Mode is off | Repeat step 4.1–4.2 |
| Recap screen shows only the recap, no video pages or Best moments | Supabase read rules missing | Add the rules in [Moment ratings](#moment-ratings) and [Deleting videos](#deleting-videos) |
| No **Best moments** page | The day's moments aren't rated yet | Wait for `ml/scoring_worker`; Ratings shows how many are checked |
| Best moments plays moment by moment instead of as one video (Simulator) | Portrait and landscape mixed: the Simulator can't play the fitted video | Expected; test on an iPhone |
| Changes don't show on your iPhone | The phone still has the last build | Run again from Xcode with **⌘R** |
