from fastapi.testclient import TestClient

from app.main import create_app


class FakeStore:
    """Stands in for PostgreSQL, so these tests run in a second with no database."""

    def __init__(self, healthy: bool = True) -> None:
        self.count = 0
        self.healthy = healthy

    def setup(self) -> None:
        pass

    def increment(self) -> int:
        self.count += 1
        return self.count

    def ping(self) -> None:
        if not self.healthy:
            raise ConnectionError("database unreachable")


def test_home_page_counts_visits():
    with TestClient(create_app(FakeStore())) as client:
        first = client.get("/")
        second = client.get("/")
    assert first.status_code == 200
    assert 'id="visits">1<' in first.text
    assert 'id="visits">2<' in second.text


def test_health_reports_ok_and_version(monkeypatch):
    monkeypatch.setenv("APP_VERSION", "sha-1a2b3c4")
    with TestClient(create_app(FakeStore())) as client:
        response = client.get("/health")
    assert response.status_code == 200
    assert response.json() == {"status": "ok", "version": "sha-1a2b3c4"}


def test_health_fails_when_database_is_down():
    with TestClient(create_app(FakeStore(healthy=False))) as client:
        response = client.get("/health")
    assert response.status_code == 503
    assert response.json()["status"] == "error"


def test_version_is_escaped_in_page(monkeypatch):
    monkeypatch.setenv("APP_VERSION", "<script>")
    with TestClient(create_app(FakeStore())) as client:
        page = client.get("/").text
    assert "<script>" not in page
    assert "&lt;script&gt;" in page
