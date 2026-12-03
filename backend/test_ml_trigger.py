# For iOS: tests for ml_trigger.py
"""Tests for ml_trigger.py. No network: urlopen is replaced."""

import json
import threading

import ml_trigger


class FakeResponse:
    def close(self):
        pass


def test_does_nothing_without_token(monkeypatch):
    monkeypatch.delenv("GITHUB_DISPATCH_TOKEN", raising=False)
    calls = []
    monkeypatch.setattr(ml_trigger.urllib.request, "urlopen", lambda *a, **k: calls.append(a))
    ml_trigger.trigger_ml_pipeline()
    assert calls == []


def test_starts_the_workflow(monkeypatch):
    monkeypatch.setenv("GITHUB_DISPATCH_TOKEN", "test-token")
    monkeypatch.setenv("GITHUB_REPO", "someone/somerepo")
    sent = []
    done = threading.Event()

    def fake_urlopen(request, timeout):
        sent.append((request, timeout))
        done.set()
        return FakeResponse()

    monkeypatch.setattr(ml_trigger.urllib.request, "urlopen", fake_urlopen)
    ml_trigger.trigger_ml_pipeline()
    assert done.wait(2)

    request, timeout = sent[0]
    assert request.full_url == ("https://api.github.com/repos/someone/somerepo"
                                "/actions/workflows/ml-pipeline.yml/dispatches")
    assert request.get_method() == "POST"
    assert request.get_header("Authorization") == "Bearer test-token"
    assert json.loads(request.data) == {"ref": "main"}
    assert timeout == 10


def test_failure_is_only_logged(monkeypatch, capsys):
    monkeypatch.setenv("GITHUB_DISPATCH_TOKEN", "test-token")
    done = threading.Event()

    def failing_urlopen(request, timeout):
        done.set()
        raise OSError("network down")

    monkeypatch.setattr(ml_trigger.urllib.request, "urlopen", failing_urlopen)
    ml_trigger.trigger_ml_pipeline()  # must not raise
    assert done.wait(2)
