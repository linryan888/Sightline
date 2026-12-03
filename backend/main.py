import io
import os
import shutil
import tempfile
from calendar import monthrange
from dotenv import load_dotenv
from supabase import create_client
from fastapi import FastAPI, status, Depends, Query
from auth import make_current_user_dependency
from windows import get_duration, make_windows, save_windows
# For iOS: starts the ML on GitHub Actions after uploads
from ml_trigger import trigger_ml_pipeline
from pydantic import BaseModel
from datetime import date, datetime
from uuid import UUID, uuid4
from pathlib import Path
from fastapi import UploadFile, File, Form, HTTPException, BackgroundTasks

# 1. Initialize the FastAPI app
app = FastAPI()

# Load Supabase credentials from the local .env file
load_dotenv()

# Create the Supabase client for Storage and database operations
supabase = create_client(
    os.environ["SUPABASE_URL"],
    os.environ["SUPABASE_KEY"]
)
get_current_user = make_current_user_dependency(supabase)

# Create a simple GET endpoint (Root)
@app.get("/")
def read_root():
    return {"message": "Welcome to your FastAPI backend!"}

# --- SightLine video chunk endpoints ---

WINDOW_SECONDS = 5

def update_chunk(chunk_id, values):
    return supabase.table("chunks").update(values).eq("id", chunk_id).execute().data

# Create a chunk's window rows and return the updated chunk record.
# Errors are logged rather than raised so a failed split never loses the upload.
def split_chunk(chunk_id, video_file):
    temp_path = None
    try:
        # ffprobe needs a real file on disk
        with tempfile.NamedTemporaryFile(delete=False) as temp_file:
            temp_path = temp_file.name
            video_file.seek(0)
            shutil.copyfileobj(video_file, temp_file)

        duration = get_duration(temp_path)
        windows = make_windows(duration, window_size=WINDOW_SECONDS)
        if not windows:
            raise ValueError(f"No windows for duration {duration}")

        save_windows(chunk_id, windows, supabase)
        return update_chunk(chunk_id, {
            "duration_seconds": duration,
            "status": "split"
        })
    except Exception as e:
        print(f"Chunk Split Error ({chunk_id}): {type(e).__name__}: {e}")

        try:
            return update_chunk(chunk_id, {"status": "split_failed"})
        except Exception as update_error:
            print(
                f"Chunk Status Error ({chunk_id}): "
                f"{type(update_error).__name__}: {update_error}"
            )
            return None
    finally:
        if temp_path:
            Path(temp_path).unlink(missing_ok=True)

# For iOS: faster uploads. The app gets its answer as soon as the video is
# saved; splitting it into windows and starting the ML happen afterwards.
def finish_chunk(chunk_id, video_bytes):
    """Split a saved chunk into windows, then start the ML. Runs after the
    response has been sent (FastAPI BackgroundTasks)."""
    updated_chunk = split_chunk(chunk_id, io.BytesIO(video_bytes))
    # Start scoring + the recap now instead of on the next scheduled run
    # (optional; see ml_trigger.py). update_chunk returns a list of rows.
    if updated_chunk and updated_chunk[0].get("status") == "split":
        trigger_ml_pipeline()


def finish_registered_chunk(chunk_id, storage_path):
    """Like finish_chunk, for a video the app put in storage itself."""
    try:
        video_bytes = supabase.storage.from_("footage").download(storage_path)
    except Exception as e:
        print(f"Chunk Download Error ({chunk_id}): {type(e).__name__}: {e}")
        try:
            update_chunk(chunk_id, {"status": "split_failed"})
        except Exception:
            pass
        return
    finish_chunk(chunk_id, video_bytes)


# Upload a video chunk, save its metadata to Supabase, and create its windows
@app.post("/chunks/upload", status_code=201)
def upload_chunk(
    background_tasks: BackgroundTasks,
    file: UploadFile = File(...),
    user_id: str = Depends(get_current_user),
    date: date = Form(...)
):
    # 1. Create a unique filename
    filename = f"{uuid4().hex}_{Path(file.filename or 'video.mp4').name}"

    # 2. Construct the Supabase Storage path
    storage_path = f"{user_id}/{date.isoformat()}/{filename}"

    # 3. Upload the video to Supabase Storage
    # Read once: the bytes are also needed for splitting after the response
    # (FastAPI closes the uploaded file before background tasks run).
    video_bytes = file.file.read()
    try:
        supabase.storage.from_("footage").upload(
            path=storage_path,
            file=video_bytes,
            file_options={
                "content-type": file.content_type or "application/octet-stream"
            }
        )
    except Exception as e:
        print(f"Supabase Storage Error: {type(e).__name__}: {e}")

        raise HTTPException(
            status_code=502,
            detail="Failed to upload video to storage"
        ) from e

    # 4. Insert the video's metadata into the database
    try:
        result = (
            supabase.table("chunks")
            .insert({
                "user_id": str(user_id),
                "date": date.isoformat(),
                "storage_path": storage_path
            })
            .execute()
        )
    except Exception:
        # Remove the uploaded file if the database insert fails
        try:
            supabase.storage.from_("footage").remove([storage_path])
        except Exception:
            pass

        raise HTTPException(
            status_code=502,
            detail="Failed to save chunk metadata"
        )

    # 5. After answering: split the video into windows (the chunk becomes
    #    `split` or `split_failed`), then start the ML. See finish_chunk.
    background_tasks.add_task(finish_chunk, result.data[0]["id"], video_bytes)

    # 6. Return the database record (status `uploaded` until the split is done)
    return {
        "message": "Video uploaded successfully",
        "chunk": result.data
    }


class RegisterChunk(BaseModel):
    storage_path: str
    date: date


# For iOS: the app uploads the video straight to Supabase Storage (one trip
# instead of phone -> backend -> storage), then calls this to record it.
@app.post("/chunks/register", status_code=201)
def register_chunk(
    body: RegisterChunk,
    background_tasks: BackgroundTasks,
    user_id: str = Depends(get_current_user)
):
    # 1. The file must be in this user's folder for that day:
    #    <user_id>/<YYYY-MM-DD>/<file name>, like /chunks/upload makes.
    folder = f"{user_id}/{body.date.isoformat()}"
    name = body.storage_path.removeprefix(folder + "/")
    if (not body.storage_path.startswith(folder + "/")
            or not name or "/" in name or name in (".", "..")):
        raise HTTPException(
            status_code=400,
            detail="storage_path must be <your user id>/<date>/<file name>"
        )

    try:
        # 2. Registering the same file twice returns the first record
        #    (an app retry after a dropped connection).
        existing = (
            supabase.table("chunks")
            .select("*")
            .eq("user_id", str(user_id))
            .eq("storage_path", body.storage_path)
            .execute()
        ).data
        if existing:
            return {"message": "Video already registered", "chunk": existing}

        # 3. The file has to exist in storage.
        found = supabase.storage.from_("footage").list(folder, {"search": name})
        if not any(item.get("name") == name for item in found or []):
            raise HTTPException(
                status_code=404,
                detail="No uploaded video at that storage_path"
            )

        # 4. Save the video's metadata
        result = (
            supabase.table("chunks")
            .insert({
                "user_id": str(user_id),
                "date": body.date.isoformat(),
                "storage_path": body.storage_path
            })
            .execute()
        )
    except HTTPException:
        raise
    except Exception as e:
        print(f"Chunk Register Error: {type(e).__name__}: {e}")
        raise HTTPException(
            status_code=502,
            detail="Failed to save chunk metadata"
        ) from e

    # 5. After answering: download it, split it, start the ML.
    background_tasks.add_task(
        finish_registered_chunk, result.data[0]["id"], body.storage_path
    )
    return {"message": "Video registered", "chunk": result.data}

# Retrieve all video chunks for a specific user and date
@app.get("/chunks")
def get_chunks(
    date: date,
    user_id: str = Depends(get_current_user)
):
    try:
        # Filter chunks by both user ID and date
        result = (
            supabase.table("chunks")
            .select("*")
            .eq("user_id", str(user_id))
            .eq("date", date.isoformat())
            .execute()
        )

        # Return the matching chunk records
        return {"chunks": result.data}

    except Exception as e:
        print(f"Supabase Database Error: {type(e).__name__}: {e}")

        raise HTTPException(
            status_code=502,
            detail="Failed to retrieve video chunks"
        ) from e


class Recap(BaseModel):
    date: date
    url: str
    created_at: datetime


@app.get("/recaps", response_model=Recap)
def get_recap(date: date, user_id: str = Depends(get_current_user)):
    try:
        # The schema permits duplicates; use the newest recap for this day.
        rows = (supabase.table("recaps")
                .select("date,storage_path,created_at")
                .eq("user_id", user_id).eq("date", date.isoformat())
                .order("created_at", desc=True).limit(1).execute().data)
    except Exception as e:
        raise HTTPException(502, "Failed to retrieve recap") from e

    if not rows:
        raise HTTPException(404, f"No recap available for {date.isoformat()} yet")

    row = rows[0]
    try:
        signed = supabase.storage.from_("recaps").create_signed_url(
            row["storage_path"], 3600
        )
        url = signed.get("signedURL") or signed.get("signedUrl")
        if not url:
            raise ValueError("Storage returned no signed URL")
    except Exception as e:
        raise HTTPException(502, "Failed to create recap playback URL") from e

    return {"date": row["date"], "url": url, "created_at": row["created_at"]}


@app.get("/recaps/days", response_model=dict[str, list[date]])
def get_recap_days(
    month: str = Query(..., pattern=r"^[0-9]{4}-(0[1-9]|1[0-2])$"),
    user_id: str = Depends(get_current_user)
):
    try:
        first = date.fromisoformat(f"{month}-01")
    except ValueError as e:
        raise HTTPException(422, "month must be a valid YYYY-MM") from e
    last = first.replace(day=monthrange(first.year, first.month)[1])
    try:
        rows = (supabase.table("recaps").select("date")
                .eq("user_id", user_id)
                .gte("date", first.isoformat()).lte("date", last.isoformat())
                .execute().data)
    except Exception as e:
        raise HTTPException(502, "Failed to retrieve recap days") from e
    return {"dates": sorted({row["date"] for row in rows})}
# Retrieve a single chunk and its scoring progress
@app.get("/chunks/{chunk_id}")
def get_chunk(
    chunk_id: UUID,
    user_id: str = Depends(get_current_user)
):
    try:
        # Find the chunk and verify that it belongs to this user
        result = (
            supabase.table("chunks")
            .select("*")
            .eq("id", str(chunk_id))
            .eq("user_id", user_id)
            .execute()
        )

        if not result.data:
            raise HTTPException(
                status_code=404,
                detail="Chunk not found"
            )

        chunk = result.data[0]

        # Retrieve windows associated with this chunk
        windows_result = (
            supabase.table("windows")
            .select("score")
            .eq("chunk_id", str(chunk_id))
            .execute()
        )

        windows = windows_result.data or []

        total_windows = len(windows)

        # A score of 0 is valid; only None means unscored
        scored_windows = sum(
            1 for window in windows
            if window["score"] is not None
        )

        return {
            "chunk": chunk,
            "total_windows": total_windows,
            "scored_windows": scored_windows
        }

    except HTTPException:
        raise
    except Exception as e:
        print(f"Chunk Retrieval Error: {type(e).__name__}: {e}")
        raise HTTPException(
            status_code=502,
            detail="Failed to retrieve chunk progress"
        ) from e


# Count how many of a user's chunks are in each pipeline status
@app.get("/pipeline/status")
def get_pipeline_status(
    date: date,
    user_id: str = Depends(get_current_user)
):
    # Every possible pipeline status
    statuses = [
        "uploaded",
        "split",
        "split_failed",
        "scored",
        "recap_ready"
    ]

    try:
        # Retrieve the statuses for this user's chunks on this date
        result = (
            supabase.table("chunks")
            .select("status")
            .eq("user_id", user_id)
            .eq("date", date.isoformat())
            .execute()
        )

        # Start every count at zero
        counts = {status: 0 for status in statuses}

        # Count each chunk according to its status
        for chunk in result.data:
            chunk_status = chunk["status"]
            if chunk_status in counts:
                counts[chunk_status] += 1

        return {
            "date": date.isoformat(),
            "counts": counts
        }

    except Exception as e:
        print(f"Pipeline Status Error: {type(e).__name__}: {e}")
        raise HTTPException(
            status_code=502,
            detail="Failed to retrieve pipeline status"
        ) from e
