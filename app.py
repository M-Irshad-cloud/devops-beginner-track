from flask import Flask, jsonify, request, Response
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST
import hashlib
import json
import os
import time
import urllib.error
import urllib.request

app = Flask(__name__)
START_TIME = time.time()

REQUEST_COUNT = Counter(
    "http_requests_total", "Total HTTP requests", ["method", "endpoint", "status"]
)
REQUEST_LATENCY = Histogram(
    "http_request_duration_seconds", "Request latency in seconds", ["endpoint"]
)


class VaultClient:
    """Minimal Vault client: AppRole login, then read KV v2 secrets with a short-lived token."""

    def __init__(self, addr, role_id, secret_id):
        if not addr.startswith(("http://", "https://")):
            raise ValueError("Vault address must start with http:// or https://")
        self.addr = addr.rstrip("/")
        self.role_id = role_id
        self.secret_id = secret_id
        self.token = None
        self.logins = 0

    def _call(self, method, path, body=None, token=None):
        headers = {"Content-Type": "application/json"}
        if token:
            headers["X-Vault-Token"] = token
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.addr + "/v1/" + path, data=data, headers=headers, method=method)
        # The scheme is validated in __init__, so urlopen cannot be pointed at file:// URLs.
        with urllib.request.urlopen(req, timeout=3) as resp:  # nosec B310
            return json.loads(resp.read() or b"{}")

    def login(self):
        result = self._call(
            "POST", "auth/approle/login", {"role_id": self.role_id, "secret_id": self.secret_id}
        )
        self.token = result["auth"]["client_token"]
        self.logins += 1

    def read_secret(self, path):
        # A 403 can mean "my token expired" or "I am not allowed".
        # Log in again and retry ONCE; a second 403 is a real denial.
        for attempt in (1, 2):
            if self.token is None:
                self.login()
            try:
                return self._call("GET", "secret/data/" + path, token=self.token)["data"]
            except urllib.error.HTTPError as err:
                if err.code == 403 and attempt == 1:
                    self.token = None
                    continue
                raise


@app.before_request
def start_timer():
    request.start_time = time.time()


@app.after_request
def record_metrics(response):
    # Use the route pattern, not the raw path. Otherwise every random 404 URL
    # creates a new time series and memory grows without limit.
    endpoint = request.url_rule.rule if request.url_rule else "unmatched"
    REQUEST_COUNT.labels(request.method, endpoint, response.status_code).inc()
    REQUEST_LATENCY.labels(endpoint).observe(time.time() - request.start_time)
    return response


@app.route("/")
def home():
    return jsonify({"message": "Hello from GitOps!"})


@app.route("/health")
def health():
    return jsonify({"status": "ok", "uptime_seconds": round(time.time() - START_TIME, 2)})


@app.route("/metrics")
def metrics():
    return Response(generate_latest(), mimetype=CONTENT_TYPE_LATEST)


# Fault injection for alerting drills. The route only exists when ENABLE_FAULTS=1,
# so a normal deployment (like the Kubernetes one) has no /fail endpoint at all.
if os.environ.get("ENABLE_FAULTS") == "1":

    @app.route("/fail")
    def fail():
        return jsonify({"error": "injected failure"}), 500


# Vault integration. Enabled only when the container is given Vault credentials,
# so a deployment without them (like the Kubernetes one) has no /secret-check route.
vault = None
if (
    os.environ.get("VAULT_ADDR")
    and os.environ.get("VAULT_ROLE_ID")
    and os.environ.get("VAULT_SECRET_ID")
):
    vault = VaultClient(
        os.environ["VAULT_ADDR"], os.environ["VAULT_ROLE_ID"], os.environ["VAULT_SECRET_ID"]
    )

    @app.route("/secret-check")
    def secret_check():
        # Proves the app can read its secret WITHOUT ever returning or logging the value.
        try:
            secret = vault.read_secret("orders-api/db")
        except urllib.error.HTTPError as err:
            return jsonify({"ok": False, "vault_http_status": err.code}), 502
        except Exception as err:
            return jsonify({"ok": False, "error": type(err).__name__}), 502
        password = secret["data"]["password"]
        return jsonify(
            {
                "ok": True,
                "version": secret["metadata"]["version"],
                "username": secret["data"]["username"],
                "password_fingerprint": hashlib.sha256(password.encode()).hexdigest()[:8],
                "vault_logins": vault.logins,
            }
        )


if __name__ == "__main__":
    app.run(host=os.environ.get("APP_HOST", "127.0.0.1"), port=5000)
