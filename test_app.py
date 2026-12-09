import urllib.error

import pytest

from app import VaultClient, app


def test_home():
    response = app.test_client().get("/")
    assert response.status_code == 200
    assert response.get_json()["message"] == "Hello from GitOps!"


def test_health():
    response = app.test_client().get("/health")
    assert response.status_code == 200
    assert response.get_json()["status"] == "ok"


def test_metrics():
    client = app.test_client()
    client.get("/")
    response = client.get("/metrics")
    assert response.status_code == 200
    assert b"http_requests_total" in response.data


def test_fault_route_is_disabled_by_default():
    response = app.test_client().get("/fail")
    assert response.status_code == 404


def test_secret_route_is_disabled_without_vault_credentials():
    response = app.test_client().get("/secret-check")
    assert response.status_code == 404


def make_client(script):
    client = VaultClient("http://vault.invalid", "role", "secret")
    calls = []

    def fake_call(method, path, body=None, token=None):
        calls.append((method, path, token))
        return script(method, path, token)

    client._call = fake_call
    return client, calls


def forbidden():
    return urllib.error.HTTPError("http://vault.invalid", 403, "forbidden", {}, None)


SECRET = {"data": {"data": {"password": "pw"}, "metadata": {"version": 1}}}


def test_reads_secret_after_one_login():
    def script(method, path, token):
        if path == "auth/approle/login":
            return {"auth": {"client_token": "tok-1"}}
        return SECRET

    client, calls = make_client(script)
    assert client.read_secret("orders-api/db")["metadata"]["version"] == 1
    assert client.logins == 1


def test_expired_token_triggers_exactly_one_relogin():
    state = {"logins": 0}

    def script(method, path, token):
        if path == "auth/approle/login":
            state["logins"] += 1
            return {"auth": {"client_token": "tok-%d" % state["logins"]}}
        if token == "tok-1":
            raise forbidden()
        return SECRET

    client, calls = make_client(script)
    assert client.read_secret("orders-api/db")["metadata"]["version"] == 1
    assert client.logins == 2


def test_a_real_denial_is_retried_once_then_raised():
    def script(method, path, token):
        if path == "auth/approle/login":
            return {"auth": {"client_token": "tok"}}
        raise forbidden()

    client, calls = make_client(script)
    with pytest.raises(urllib.error.HTTPError):
        client.read_secret("orders-api/db")
    assert client.logins == 2
    assert len([c for c in calls if c[0] == "GET"]) == 2


def test_vault_address_must_be_http_or_https():
    with pytest.raises(ValueError):
        VaultClient("file:///etc/passwd", "role", "secret")
