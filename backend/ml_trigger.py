# For iOS: starts the ML right after an app upload
"""
Starts the ML pipeline on GitHub Actions right after an upload
(.github/workflows/ml-pipeline.yml), so scores and the recap don't wait for
its 15-minute schedule.

Optional. It only runs when the GITHUB_DISPATCH_TOKEN environment variable is
set: a fine-grained GitHub token for this repository with only
"Actions: Read and write" (enough to start a workflow, not to change code).
Without it the workflow still runs on its schedule. Supabase can do the same
job instead, with no backend change (ml/README.md, "Starting the ML right
after an upload").

The request is sent in the background, so it never slows down or breaks an
upload; a failure is only printed to the server log.
"""

import json
import os
import threading
import urllib.request

DEFAULT_REPO = "linryan888/Sightline"
WORKFLOW = "ml-pipeline.yml"


def trigger_ml_pipeline():
    token = os.environ.get("GITHUB_DISPATCH_TOKEN")
    if not token:
        return
    repo = os.environ.get("GITHUB_REPO", DEFAULT_REPO)
    request = urllib.request.Request(
        f"https://api.github.com/repos/{repo}/actions/workflows/{WORKFLOW}/dispatches",
        data=json.dumps({"ref": "main"}).encode(),
        method="POST",
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "User-Agent": "sightline-backend",
        },
    )

    def send():
        try:
            urllib.request.urlopen(request, timeout=10).close()
        except Exception as e:
            print(f"ML pipeline trigger failed: {type(e).__name__}: {e}")

    threading.Thread(target=send, daemon=True).start()
