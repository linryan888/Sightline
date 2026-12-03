# For iOS: tests for faster uploads
# POST /chunks/upload answers before splitting, and POST /chunks/register
# records a video the app put in Supabase Storage itself. Uses a fake
# Supabase client (no network, no .env) and a fake splitter (no FFmpeg).
from types import SimpleNamespace
from uuid import uuid4

import pytest
from fastapi.testclient import TestClient

import main


class FakeTable:
    def __init__(self, db, name):
        self.db, self.name = db, name
        self.filters, self.new_row = [], None

    def select(self, *_):
        return self

    def eq(self, column, value):
        self.filters.append((column, value))
        return self

    def insert(self, row):
        self.new_row = row
        return self

    def execute(self):
        rows = self.db.setdefault(self.name, [])
        if self.new_row is not None:
            row = {"id": str(uuid4()), "status": "uploaded", **self.new_row}
            rows.append(row)
            return SimpleNamespace(data=[row])
        return SimpleNamespace(data=[r for r in rows if all(r.get(c) == v for c, v in self.filters)])


class FakeBucket:
    def __init__(self, files):
        self.files = files

    def upload(self, path, file, file_options=None):
        self.files[path] = file

    def list(self, folder, options=None):
        search = (options or {}).get("search", "")
        return [{"name": p.rsplit("/", 1)[1]} for p in self.files
                if p.rsplit("/", 1)[0] == folder and search in p]

    def download(self, path):
        return self.files[path]


class FakeSupabase:
    def __init__(self):
        self.db, self.files = {}, {}
        self.storage = SimpleNamespace(from_=lambda bucket: FakeBucket(self.files))

    def table(self, name):
        return FakeTable(self.db, name)


@pytest.fixture
def api(monkeypatch):
    user_id = str(uuid4())
    fake = FakeSupabase()
    events = []
    monkeypatch.setattr(main, "supabase", fake)

    def fake_split(chunk_id, video_file):
        events.append(("split", chunk_id, video_file.read()))
        return [{"id": chunk_id, "status": "split"}]

    monkeypatch.setattr(main, "split_chunk", fake_split)
    monkeypatch.setattr(main, "trigger_ml_pipeline", lambda: events.append(("ml",)))
    main.app.dependency_overrides[main.get_current_user] = lambda: user_id
    try:
        yield SimpleNamespace(client=TestClient(main.app), user_id=user_id, fake=fake, events=events)
    finally:
        main.app.dependency_overrides.clear()


def test_upload_answers_with_uploaded_status_then_splits_after(api):
    response = api.client.post(
        "/chunks/upload",
        files={"file": ("IMG_1.mp4", b"video-bytes", "video/mp4")},
        data={"date": "2026-12-02"},
    )
    assert response.status_code == 201
    chunk = response.json()["chunk"][0]
    assert chunk["status"] == "uploaded"  # the answer didn't wait for the split
    assert chunk["storage_path"].startswith(f"{api.user_id}/2026-12-02/")
    # TestClient runs background tasks after the response: split, then ML.
    assert api.events == [("split", chunk["id"], b"video-bytes"), ("ml",)]


def test_register_records_a_file_the_app_uploaded(api):
    path = f"{api.user_id}/2026-12-02/abc_IMG_2.mp4"
    api.fake.files[path] = b"direct-bytes"
    response = api.client.post("/chunks/register", json={"storage_path": path, "date": "2026-12-02"})
    assert response.status_code == 201
    chunk = response.json()["chunk"][0]
    assert chunk["storage_path"] == path and chunk["user_id"] == api.user_id
    assert api.events == [("split", chunk["id"], b"direct-bytes"), ("ml",)]


def test_register_twice_returns_the_first_record(api):
    path = f"{api.user_id}/2026-12-02/abc_IMG_3.mp4"
    api.fake.files[path] = b"x"
    first = api.client.post("/chunks/register", json={"storage_path": path, "date": "2026-12-02"})
    second = api.client.post("/chunks/register", json={"storage_path": path, "date": "2026-12-02"})
    assert second.status_code == 201
    assert second.json()["chunk"][0]["id"] == first.json()["chunk"][0]["id"]
    assert len(api.fake.db["chunks"]) == 1


@pytest.mark.parametrize("path", [
    "someone-else/2026-12-02/a.mp4",          # another user's folder
    "{user}/2026-12-01/a.mp4",                # a different day than `date`
    "{user}/2026-12-02/sub/a.mp4",            # a deeper folder
    "{user}/2026-12-02/",                     # no file name
    "{user}/2026-12-02/..",
])
def test_register_rejects_paths_outside_the_users_day_folder(api, path):
    path = path.replace("{user}", api.user_id)
    response = api.client.post("/chunks/register", json={"storage_path": path, "date": "2026-12-02"})
    assert response.status_code == 400
    assert "chunks" not in api.fake.db and api.events == []


def test_register_needs_the_file_to_exist(api):
    path = f"{api.user_id}/2026-12-02/missing.mp4"
    response = api.client.post("/chunks/register", json={"storage_path": path, "date": "2026-12-02"})
    assert response.status_code == 404
    assert not api.fake.db.get("chunks")
