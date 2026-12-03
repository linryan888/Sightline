# Sightline ML

## Backend Link
 - https://sightline-eyw3.onrender.com
 
Scoring models and the pipeline that combines them into recap clips.

TODO: lay out `models/` (one folder per model), `pipeline/` (score
aggregation + clip merging), and `evaluation/` (shared benchmark set).

<!-- For iOS: running the ML without a laptop -->
## Running the ML in the cloud

`.github/workflows/ml-pipeline.yml` runs the scoring worker and the recap step on
GitHub Actions, so nobody has to keep `worker.py --loop` and `run_day.py --loop`
running on a laptop. Each run calls `ml/run_pipeline.py`, which scores every
window that's waiting, makes or re-makes every recap that's due, then exits.

- **When it runs:** every 15 minutes, plus right after each upload once the
  Supabase trigger below is set up, plus on demand: **Actions → ML pipeline →
  Run workflow**.
- **Cost:** free; this repo is public. A small "check" job runs first and the
  heavy job (PyTorch, CLIP, YOLO) only starts when there is new footage.
- **Timing:** about 3–4 minutes from upload to recap with the trigger below
  (the installed ML tools are cached, so after the first run they restore in
  ~30 s); up to ~20 minutes without it, waiting for the schedule. The very first
  run, and any run after the requirements change, takes a few minutes longer.

One-time setup, by someone with admin access to the repo:

1. Merge the workflow into `main` (scheduled workflows only run from the default branch).
2. **Settings → Secrets and variables → Actions → New repository secret**, twice:
   - `SUPABASE_URL`: the project URL.
   - `SUPABASE_KEY`: the **secret / service_role** key (the same one the backend uses).
3. **Actions → ML pipeline → Run workflow** once to try it.

Logs are public (public repo), so `run_pipeline.py` prints no user IDs or video
links. GitHub turns scheduled workflows off after 60 days without commits; re-enable
it in the Actions tab if that happens.

Locally (from `ml/`, with the venv and `.env` files from before):

```bash
python run_pipeline.py --check   # is anything waiting?
python run_pipeline.py           # do it all once
```

Once the cloud workflow is on, stop any `--loop` scripts on laptops so two
machines don't work on the same day at once.

<!-- For iOS: faster recaps, no backend redeploy needed -->
## Starting the ML right after an upload

Instead of waiting for the 15-minute schedule, Supabase can start the workflow
the moment the backend finishes splitting an upload (`chunks.status` becomes
`split`). Nothing on the backend or Render has to change. (`backend/ml_trigger.py`
does the same from the backend; use one or the other, not both.)

**1. A GitHub token that can only start workflows.** The repo belongs to
linryan888's account, so they make it: GitHub → **Settings → Developer
settings → Personal access tokens → Fine-grained tokens → Generate new token**.
Repository access: **Only select repositories → Sightline**. Permissions:
**Actions: Read and write**, nothing else. It can start workflows but can't
change code. Pick an expiry date and note it; the trigger stops working when the
token expires.

**2. Store it in Supabase's Vault** (encrypted): Supabase → **Integrations →
Vault → Add new secret** (or **Project Settings → Vault**). Name it exactly
`github_dispatch_token` and paste the token as the value. Don't put it in a
file, chat or screenshot.

**3. Add the trigger.** Supabase → **SQL Editor → New query** → paste → **Run**.
It only adds things; no data is changed.

```sql
-- pg_net lets the database send web requests without waiting for them
create extension if not exists pg_net;

-- Asks GitHub to run .github/workflows/ml-pipeline.yml (does nothing if the
-- token isn't in the Vault)
create function public.start_ml_pipeline()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  token text;
begin
  select decrypted_secret into token
  from vault.decrypted_secrets
  where name = 'github_dispatch_token';

  if token is not null then
    perform net.http_post(
      url := 'https://api.github.com/repos/linryan888/Sightline/actions/workflows/ml-pipeline.yml/dispatches',
      body := jsonb_build_object('ref', 'main'),
      headers := jsonb_build_object(
        'Authorization', 'Bearer ' || token,
        'Accept', 'application/vnd.github+json',
        'X-GitHub-Api-Version', '2022-11-28',
        'User-Agent', 'sightline-supabase',
        'Content-Type', 'application/json'
      )
    );
  end if;
  return new;
end;
$$;

-- Only the trigger may call it
revoke execute on function public.start_ml_pipeline() from public, anon, authenticated;

-- Runs once per upload, when the backend marks it split
create trigger start_ml_after_split
  after update of status on public.chunks
  for each row
  when (new.status = 'split' and old.status is distinct from 'split')
  execute function public.start_ml_pipeline();
```

Upload a video, then check **Actions → ML pipeline**: a run should start within
a few seconds. If none does, see what GitHub answered:

```sql
select status_code, content::text from net._http_response order by created desc limit 5;
```

(201/204 = started; 401 = bad or expired token; 404 = the workflow isn't on
`main` yet, or the token can't see the repo.)

To undo:

```sql
drop trigger start_ml_after_split on public.chunks;
drop function public.start_ml_pipeline();
```

The token stays in the Vault until you delete it there.

