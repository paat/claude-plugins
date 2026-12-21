#!/usr/bin/env python3
"""Stdlib-only HTTPS MCP client for Ärikratt ``legal_evidence`` (OAuth 2.1 PKCE)."""

from __future__ import annotations

import base64, contextlib, datetime as dt, fcntl, hashlib, hmac, http.client, http.server, json, os, re, secrets, shlex, socket, ssl, sys, tempfile, threading, time, unicodedata, urllib.parse, webbrowser
from dataclasses import dataclass
from typing import Any, Callable, Mapping, Sequence

MCP_HOST, MCP_PORT, MCP_PATH, MCP_PROTOCOL_VERSION = "arikratt.ee", 443, "/mcp", "2026-07-28"
MCP_ORIGIN, MCP_RESOURCE = f"https://{MCP_HOST}", f"https://{MCP_HOST}{MCP_PATH}"
OAUTH_PR_METADATA_PATH = "/.well-known/oauth-protected-resource/mcp"
OAUTH_AS_METADATA_PATH = "/.well-known/oauth-authorization-server"
OAUTH_SCOPE, TOKEN_FILE_ENV = "mcp:read", "LAWYER_ARIKRATT_TOKEN_FILE"
REFRESH_SKEW_SECONDS, LOGIN_CALLBACK_TIMEOUT, CALLBACK_SOCKET_TIMEOUT = 60, 180.0, 5.0
MCP_METHOD, MCP_TOOL_NAME, USER_AGENT = "tools/call", "legal_evidence", "paat-lawyer-mcp/3.0"
LOGIN_HINT = f"run: python3 {shlex.quote(os.path.abspath(__file__))} --login"
MCP_REQUEST_META = {
    "io.modelcontextprotocol/protocolVersion": MCP_PROTOCOL_VERSION,
    "io.modelcontextprotocol/clientCapabilities": {},
}
REQUEST_TIMEOUT, TOTAL_TIMEOUT = 20.0, 60.0
MAX_REQUEST_BYTES, MAX_RESPONSE_BYTES, MAX_OAUTH_RESPONSE_BYTES, MAX_CITATION_BYTES, READ_CHUNK_BYTES = 8000, 131072, 65536, 524288, 8192
MAX_SERVER_LIMIT = 25
MAX_CITATION_PAGES, MAX_CHANGES_PAGES, MAX_CHANGES_PAGE_LIMIT = 20, 40, MAX_SERVER_LIMIT
MAX_ID, MAX_OFFSET, MAX_CHANGES_LIMIT, MAX_STR_LEN = 10**12, 10_000_000, 1000, 1000
EXIT_OK, EXIT_ERROR, EXIT_USAGE, EXIT_UNAVAILABLE, EXIT_NOT_FOUND, EXIT_AUTH, EXIT_UNVERIFIED = range(7)
CITATION_STATUSES = frozenset({"valid", "repealed", "superseded", "expired", "not_in_force", "future", "invalid", "annulled", "unknown"})
NONCURRENT_CITATION_STATUSES = CITATION_STATUSES - {"valid", "unknown"}
NONCURRENT_WITHHELD_TEXT_STATUSES = frozenset({"withheld_noncurrent", "withheld_expired"})
EU_CITATION_STATUSES = frozenset({"available", "withheld", "unverified", "unknown"})
CITATION_FP_KEYS = (
    "snapshot_id", "as_of", "act_id", "rt_id", "paragraph", "section", "point",
    "redaction_id", "valid_from", "valid_to", "status", "in_force", "url", "text_length",
)
ACTIONS = {
    "search": ({"query"}, {"offset", "limit"}),
    "act": (set(), {"act_id", "rt_id"}),
    "citation": ({"act_id", "paragraph"}, {"section", "point", "offset"}),
    "changes": (set(), {"since", "rt_id", "offset", "limit"}),
    "impact": ({"change_id"}, set()),
    "eu_search": ({"query"}, {"language", "offset", "limit"}),
    "eu_citation": ({"celex", "article"}, {"language", "offset"}),
}
_INT_RES = {0: re.compile(r"^(?:0|[1-9][0-9]*)$"), 1: re.compile(r"^[1-9][0-9]*$")}
_LANG_RE, _BEARER_RE = re.compile(r"^[A-Za-z]{2,3}$"), re.compile(r"Bearer\s+\S+", re.IGNORECASE)
_SUPERSCRIPT_MAP = str.maketrans("⁰¹²³⁴⁵⁶⁷⁸⁹", "0123456789")
_SUPERSCRIPT_RUN_RE = re.compile(r"\^?([⁰¹²³⁴⁵⁶⁷⁸⁹]+)")


class ClientError(Exception):
    def __init__(self, code: int, message: str) -> None:
        super().__init__(message)
        self.code, self.message = code, message


@dataclass(frozen=True)
class HttpResponse:
    status: int
    content_type: str
    body: bytes


TransportFn = Callable[[bytes, str, float], HttpResponse]
OAuthTransportFn = Callable[[str, str, bytes | None, Mapping[str, str] | None, float], HttpResponse]
_is_int = lambda v: isinstance(v, int) and not isinstance(v, bool)
_has_ctrl = lambda s: any(ord(c) < 32 or ord(c) == 127 for c in s)


def _sanitize(text: str, secret: str | Sequence[str] | None = None, max_len: int = 200) -> str:
    raw = str(text)
    items = [secret] if isinstance(secret, str) else list(secret or ())
    for sec in items:
        if sec:
            raw = raw.replace(sec, "[REDACTED]")
    s = _BEARER_RE.sub("Bearer [REDACTED]", raw)
    s = " ".join("".join(" " if (ord(c) < 32 or ord(c) == 127) else c for c in s).split())
    return s[: max_len - 3].rstrip() + "..." if len(s) > max_len else s


def default_token_path(env: Mapping[str, str]) -> str:
    override = env.get(TOKEN_FILE_ENV, "").strip()
    if override:
        return override
    xdg = env.get("XDG_CONFIG_HOME", "").strip()
    if not xdg:
        home = env.get("HOME", "").strip() or os.path.expanduser("~")
        xdg = os.path.join(home, ".config")
    return os.path.join(xdg, "paat-lawyer", "arikratt-oauth.json")


def _validate_arikratt_https_url(url: str, label: str) -> str:
    if not isinstance(url, str) or not url or _has_ctrl(url):
        raise ClientError(EXIT_AUTH, f"invalid {label} URL")
    try:
        u = urllib.parse.urlsplit(url)
        port = u.port
    except ValueError as exc:
        raise ClientError(EXIT_AUTH, f"invalid {label} URL") from exc
    if (
        u.scheme != "https"
        or u.hostname != MCP_HOST
        or port not in (None, MCP_PORT)
        or u.username is not None
        or u.password is not None
        or u.fragment
    ):
        raise ClientError(EXIT_AUTH, f"untrusted {label} host (must be {MCP_ORIGIN})")
    path = u.path or "/"
    return f"{path}?{u.query}" if u.query else path


LOCK_POLL_INTERVAL = 0.05


def _remaining_deadline(deadline: float, clock: Callable[[], float], message: str) -> float:
    rem = deadline - clock()
    if rem <= 0:
        raise ClientError(EXIT_UNAVAILABLE, message)
    return rem


def _sync_socket_timeout(conn_obj: Any, resp_obj: Any, remaining: float) -> None:
    candidates = [getattr(conn_obj, "sock", None)]
    raw = getattr(getattr(resp_obj, "fp", None), "raw", None)
    if raw is not None:
        candidates.append(getattr(raw, "_sock", raw))
    for sock in candidates:
        if sock is not None and hasattr(sock, "settimeout"):
            sock.settimeout(remaining)


def https_oauth_request(
    method: str,
    url: str,
    body: bytes | None = None,
    headers: Mapping[str, str] | None = None,
    timeout: float = REQUEST_TIMEOUT,
    *,
    clock: Callable[[], float] = time.monotonic,
) -> HttpResponse:
    target = _validate_arikratt_https_url(url, "OAuth endpoint")
    if timeout <= 0:
        raise ClientError(EXIT_UNAVAILABLE, "OAuth request timeout exceeded")
    deadline = clock() + timeout
    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    conn = http.client.HTTPSConnection(
        MCP_HOST,
        MCP_PORT,
        timeout=_remaining_deadline(deadline, clock, "OAuth request timeout exceeded"),
        context=ctx,
    )
    req_headers = {"Host": MCP_HOST, "User-Agent": USER_AGENT, "Accept": "application/json"}
    if headers:
        req_headers.update(headers)
    resp = None
    try:
        conn.request(method, target, body=body, headers=req_headers)
        _sync_socket_timeout(conn, None, _remaining_deadline(deadline, clock, "OAuth request timeout exceeded"))
        resp = conn.getresponse()
        read_fn = resp.read1 if hasattr(resp, "read1") else resp.read
        buf = bytearray()
        while len(buf) <= MAX_OAUTH_RESPONSE_BYTES:
            try:
                rem = _remaining_deadline(deadline, clock, "OAuth request timeout exceeded")
            except ClientError:
                # CPython keeps resp.length=None for Transfer-Encoding: chunked until
                # the zero-length terminator is read. Allow one short read when bytes
                # are already buffered so a completed chunked refresh body is returned.
                if getattr(resp, "chunked", False) and buf:
                    _sync_socket_timeout(conn, resp, 0.05)
                    try:
                        tail = read_fn(min(READ_CHUNK_BYTES, MAX_OAUTH_RESPONSE_BYTES + 1 - len(buf)))
                    except (socket.timeout, TimeoutError, BlockingIOError, ssl.SSLWantReadError):
                        raise ClientError(EXIT_UNAVAILABLE, "OAuth request timeout exceeded") from None
                    if not tail:
                        break
                raise
            _sync_socket_timeout(conn, resp, rem)
            chunk = read_fn(min(READ_CHUNK_BYTES, MAX_OAUTH_RESPONSE_BYTES + 1 - len(buf)))
            if not chunk:
                break
            buf.extend(chunk)
            # Complete Content-Length or closed body is usable even if the last byte arrived
            # after the deadline; do not re-check the deadline on this EOF.
            if getattr(resp, "length", None) == 0 or (hasattr(resp, "isclosed") and resp.isclosed() is True):
                break
        if len(buf) > MAX_OAUTH_RESPONSE_BYTES:
            raise ClientError(EXIT_ERROR, "OAuth response exceeded byte limit")
        return HttpResponse(resp.status, resp.getheader("Content-Type") or "", bytes(buf))
    except ClientError:
        raise
    except (socket.timeout, TimeoutError, ssl.SSLError, http.client.HTTPException, OSError) as exc:
        raise ClientError(EXIT_UNAVAILABLE, f"OAuth transport error: {_sanitize(str(exc), None, 120)}") from exc
    finally:
        if resp is not None:
            resp.close()
        conn.close()


def _parse_oauth_json(resp: HttpResponse, label: str, secrets_to_redact: Sequence[str] = ()) -> dict[str, Any]:
    if len(resp.body) > MAX_OAUTH_RESPONSE_BYTES:
        raise ClientError(EXIT_ERROR, f"{label}: response exceeded byte limit")
    if 300 <= resp.status < 400:
        raise ClientError(EXIT_AUTH, f"{label}: HTTP {resp.status} (redirect refused)")
    if resp.status not in (200, 201):
        code = EXIT_AUTH if resp.status in (400, 401, 403) else EXIT_UNAVAILABLE if (resp.status == 429 or 500 <= resp.status < 600) else EXIT_ERROR
        raise ClientError(code, f"{label}: HTTP {resp.status}")
    try:
        data = json.loads(resp.body.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ClientError(EXIT_ERROR, f"{label}: invalid JSON response") from exc
    if not isinstance(data, dict):
        raise ClientError(EXIT_ERROR, f"{label}: response must be a JSON object")
    if data.get("error"):
        raise ClientError(EXIT_AUTH, f"{label}: {_sanitize(str(data.get('error')), secrets_to_redact, 80)}")
    return data


def discover_oauth(oauth_transport: OAuthTransportFn = https_oauth_request, timeout: float = REQUEST_TIMEOUT) -> dict[str, str]:
    pr_resp = oauth_transport("GET", f"{MCP_ORIGIN}{OAUTH_PR_METADATA_PATH}", None, None, timeout)
    pr = _parse_oauth_json(pr_resp, "OAuth protected resource discovery")
    auth_servers = pr.get("authorization_servers")
    if pr.get("resource") != MCP_RESOURCE or not isinstance(auth_servers, list) or MCP_ORIGIN not in auth_servers:
        raise ClientError(EXIT_AUTH, "OAuth protected resource metadata mismatch")
    as_resp = oauth_transport("GET", f"{MCP_ORIGIN}{OAUTH_AS_METADATA_PATH}", None, None, timeout)
    meta = _parse_oauth_json(as_resp, "OAuth authorization server discovery")
    methods = meta.get("code_challenge_methods_supported")
    if meta.get("issuer") != MCP_ORIGIN or not isinstance(methods, list) or "S256" not in methods:
        raise ClientError(EXIT_AUTH, "OAuth authorization server missing issuer or S256 PKCE")
    endpoints: dict[str, str] = {}
    for key in ("authorization_endpoint", "token_endpoint", "registration_endpoint"):
        val = meta.get(key)
        _validate_arikratt_https_url(val, key)
        endpoints[key] = val
    return endpoints


def _valid_token_str(val: Any) -> bool:
    return isinstance(val, str) and bool(val.strip()) and val == val.strip() and not _has_ctrl(val)


def _load_token_data(token_path: str) -> dict[str, Any]:
    try:
        with open(token_path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError as exc:
        raise ClientError(EXIT_AUTH, f"Ärikratt OAuth token not found ({token_path}); {LOGIN_HINT}") from exc
    except (OSError, json.JSONDecodeError, UnicodeDecodeError) as exc:
        raise ClientError(EXIT_AUTH, f"Ärikratt OAuth token file unreadable or invalid; {LOGIN_HINT}") from exc
    if not isinstance(data, dict):
        raise ClientError(EXIT_AUTH, f"Ärikratt OAuth token file invalid; {LOGIN_HINT}")
    if not _valid_token_str(data.get("access_token")) or not _valid_token_str(data.get("client_id")):
        raise ClientError(EXIT_AUTH, f"Ärikratt OAuth token file missing required fields; {LOGIN_HINT}")
    refresh = data.get("refresh_token")
    if refresh is not None and not _valid_token_str(refresh):
        raise ClientError(EXIT_AUTH, f"Ärikratt OAuth refresh_token invalid; {LOGIN_HINT}")
    exp = data.get("expires_at")
    if exp is not None and (isinstance(exp, bool) or not isinstance(exp, (int, float))):
        raise ClientError(EXIT_AUTH, f"Ärikratt OAuth expires_at invalid; {LOGIN_HINT}")
    try:
        _validate_arikratt_https_url(data.get("token_endpoint", ""), "token_endpoint")
    except ClientError as exc:
        raise ClientError(EXIT_AUTH, f"{exc.message}; {LOGIN_HINT}") from exc
    return data


@contextlib.contextmanager
def _token_lock(
    token_path: str,
    *,
    deadline: float | None = None,
    clock: Callable[[], float] = time.monotonic,
    sleep_fn: Callable[[float], None] = time.sleep,
):
    lock_path = f"{token_path}.lock"
    parent = os.path.dirname(os.path.abspath(lock_path))
    fd = None
    try:
        os.makedirs(parent, mode=0o700, exist_ok=True)
        fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        if deadline is None:
            fcntl.flock(fd, fcntl.LOCK_EX)
        else:
            while True:
                if deadline - clock() <= 0:
                    raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    break
                except BlockingIOError:
                    rem = deadline - clock()
                    if rem <= 0:
                        raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
                    sleep_fn(min(LOCK_POLL_INTERVAL, rem))
    except ClientError:
        if fd is not None:
            os.close(fd)
        raise
    except OSError as exc:
        if fd is not None:
            os.close(fd)
        raise ClientError(EXIT_ERROR, f"failed to lock OAuth token file ({_sanitize(str(exc), None, 120)})") from exc
    try:
        yield
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        finally:
            os.close(fd)


def _save_token_data(token_path: str, data: dict[str, Any]) -> None:
    parent = os.path.dirname(os.path.abspath(token_path))
    tmp_path = None
    try:
        os.makedirs(parent, mode=0o700, exist_ok=True)
        fd, tmp_path = tempfile.mkstemp(prefix=".arikratt-oauth-", dir=parent)
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False, separators=(",", ":"))
            fh.write("\n")
        os.replace(tmp_path, token_path)
    except OSError as exc:
        if tmp_path is not None:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        raise ClientError(EXIT_ERROR, f"failed to write OAuth token file ({_sanitize(str(exc), None, 120)})") from exc


def _pkce_pair() -> tuple[str, str]:
    verifier = secrets.token_urlsafe(64)
    digest = hashlib.sha256(verifier.encode("ascii")).digest()
    challenge = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
    return verifier, challenge


def _build_token_record(
    payload: dict[str, Any],
    *,
    client_id: str,
    token_endpoint: str,
    wall_clock: Callable[[], float],
    fallback_refresh: str | None = None,
) -> dict[str, Any]:
    access_token = payload.get("access_token")
    if not _valid_token_str(access_token):
        raise ClientError(EXIT_AUTH, "OAuth token response missing access_token")
    refresh_token = payload.get("refresh_token") if payload.get("refresh_token") is not None else fallback_refresh
    if refresh_token is not None and not _valid_token_str(refresh_token):
        raise ClientError(EXIT_AUTH, "OAuth token response contained invalid refresh_token")
    expires_at: int | None = None
    expires_in = payload.get("expires_in")
    if _is_int(expires_in) and expires_in > 0:
        expires_at = int(wall_clock()) + expires_in
    elif isinstance(expires_in, float) and expires_in > 0:
        expires_at = int(wall_clock() + expires_in)
    record: dict[str, Any] = {
        "issuer": MCP_ORIGIN,
        "resource": MCP_RESOURCE,
        "token_endpoint": token_endpoint,
        "client_id": client_id,
        "access_token": access_token,
        "refresh_token": refresh_token,
        "token_type": "Bearer",
        "expires_at": expires_at,
    }
    return record


class OAuthTokenManager:
    def __init__(
        self,
        token_path: str,
        data: dict[str, Any],
        *,
        oauth_transport: OAuthTransportFn = https_oauth_request,
        wall_clock: Callable[[], float] = time.time,
        clock: Callable[[], float] = time.monotonic,
    ) -> None:
        self._path = token_path
        self._data = dict(data)
        self._oauth_transport = oauth_transport
        self._wall_clock = wall_clock
        self._clock = clock

    @classmethod
    def from_file(
        cls,
        token_path: str,
        *,
        oauth_transport: OAuthTransportFn = https_oauth_request,
        wall_clock: Callable[[], float] = time.time,
        clock: Callable[[], float] = time.monotonic,
    ) -> "OAuthTokenManager":
        return cls(
            token_path,
            _load_token_data(token_path),
            oauth_transport=oauth_transport,
            wall_clock=wall_clock,
            clock=clock,
        )

    def secrets(self) -> list[str]:
        return [v for k in ("access_token", "refresh_token") if isinstance((v := self._data.get(k)), str) and v]

    def can_refresh(self) -> bool:
        return _valid_token_str(self._data.get("refresh_token"))

    def _is_expiring(self, record: dict[str, Any]) -> bool:
        exp = record.get("expires_at")
        return exp is not None and exp - self._wall_clock() <= REFRESH_SKEW_SECONDS

    def get_access_token(self, *, deadline: float | None = None) -> str:
        if self._is_expiring(self._data) and self.can_refresh():
            return self.refresh(deadline=deadline)
        return self._data["access_token"]

    def refresh(self, *, failed_token: str | None = None, deadline: float | None = None) -> str:
        with _token_lock(self._path, deadline=deadline, clock=self._clock):
            latest = _load_token_data(self._path)
            if latest.get("access_token") != self._data.get("access_token") and not self._is_expiring(latest):
                if failed_token is None or latest.get("access_token") != failed_token:
                    self._data = latest
                    # Keep self._data updated for later calls, but refuse to start a new HTTP call past deadline.
                    if deadline is not None and self._clock() > deadline:
                        raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
                    return latest["access_token"]
            self._data = latest
            refresh_token = self._data.get("refresh_token")
            if not _valid_token_str(refresh_token):
                raise ClientError(EXIT_AUTH, f"Ärikratt OAuth token expired and no refresh_token is stored; {LOGIN_HINT}")
            token_endpoint = self._data["token_endpoint"]
            _validate_arikratt_https_url(token_endpoint, "token_endpoint")
            timeout = REQUEST_TIMEOUT if deadline is None else min(REQUEST_TIMEOUT, deadline - self._clock())
            if timeout <= 0:
                raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
            form = urllib.parse.urlencode(
                {
                    "grant_type": "refresh_token",
                    "refresh_token": refresh_token,
                    "client_id": self._data["client_id"],
                    "resource": MCP_RESOURCE,
                }
            ).encode("ascii")
            if self._oauth_transport is https_oauth_request:
                resp = self._oauth_transport(
                    "POST",
                    token_endpoint,
                    form,
                    {"Content-Type": "application/x-www-form-urlencoded"},
                    timeout,
                    clock=self._clock,
                )
            else:
                resp = self._oauth_transport(
                    "POST",
                    token_endpoint,
                    form,
                    {"Content-Type": "application/x-www-form-urlencoded"},
                    timeout,
                )
            try:
                payload = _parse_oauth_json(resp, "OAuth token refresh", self.secrets())
            except ClientError as exc:
                if exc.code == EXIT_AUTH:
                    raise ClientError(EXIT_AUTH, f"Ärikratt OAuth refresh failed ({exc.message}); {LOGIN_HINT}") from exc
                raise
            updated = _build_token_record(
                payload,
                client_id=self._data["client_id"],
                token_endpoint=token_endpoint,
                wall_clock=self._wall_clock,
                fallback_refresh=refresh_token,
            )
            _save_token_data(self._path, updated)
            self._data = updated
            if deadline is not None and self._clock() > deadline:
                raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
            return updated["access_token"]


def _bytes_equal_safe(a: str, b: str) -> bool:
    return hmac.compare_digest(a.encode("utf-8"), b.encode("utf-8"))


def oauth_login(
    token_path: str,
    *,
    open_browser: bool = True,
    callback_port: int = 0,
    oauth_transport: OAuthTransportFn = https_oauth_request,
    wall_clock: Callable[[], float] = time.time,
    callback_timeout: float = LOGIN_CALLBACK_TIMEOUT,
    auth_url_writer: Callable[[str], Any] | None = None,
    on_authorize_url: Callable[[str], None] | None = None,
) -> dict[str, Any]:
    endpoints = discover_oauth(oauth_transport=oauth_transport, timeout=REQUEST_TIMEOUT)
    verifier, challenge = _pkce_pair()
    state = secrets.token_urlsafe(32)
    result_box: dict[str, Any] = {}
    result_lock = threading.Lock()
    done = threading.Event()

    class _CallbackServer(http.server.ThreadingHTTPServer):
        daemon_threads = True
        allow_reuse_address = True

    class _CallbackHandler(http.server.BaseHTTPRequestHandler):
        def setup(self) -> None:
            self.request.settimeout(CALLBACK_SOCKET_TIMEOUT)
            super().setup()

        def do_GET(self) -> None:  # noqa: N802
            parsed = urllib.parse.urlsplit(self.path)
            if parsed.path != "/callback":
                self.send_response(404)
                self.end_headers()
                return
            qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
            params = {k: v[0] for k, v in qs.items() if v}
            got_state = params.get("state", "")
            iss_ok = "iss" not in params or params["iss"] == MCP_ORIGIN
            has_outcome = "code" in params or "error" in params
            if not _bytes_equal_safe(got_state, state) or not iss_ok or not has_outcome:
                body = b"<!doctype html><meta charset=utf-8><title>Arikratt OAuth</title><p>Invalid callback parameters; login is still waiting.</p>"
                self.send_response(400)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            with result_lock:
                if done.is_set():
                    self.send_response(409)
                    self.end_headers()
                    return
                result_box["params"] = params
                done.set()
            body = b"<!doctype html><meta charset=utf-8><title>Arikratt OAuth</title><p>Authorization received. You may close this tab.</p>"
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
            return

    try:
        server = _CallbackServer(("127.0.0.1", callback_port), _CallbackHandler)
    except OSError as exc:
        raise ClientError(EXIT_ERROR, f"failed to bind loopback callback port {callback_port}: {_sanitize(str(exc), None, 100)}") from exc
    port = server.server_address[1]
    redirect_uri = f"http://127.0.0.1:{port}/callback"
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        reg_body = json.dumps(
            {
                "client_name": "paat-lawyer-mcp",
                "redirect_uris": [redirect_uri],
                "grant_types": ["authorization_code", "refresh_token"],
                "response_types": ["code"],
                "token_endpoint_auth_method": "none",
                "scope": OAUTH_SCOPE,
            },
            separators=(",", ":"),
        ).encode("utf-8")
        reg_resp = oauth_transport(
            "POST",
            endpoints["registration_endpoint"],
            reg_body,
            {"Content-Type": "application/json"},
            REQUEST_TIMEOUT,
        )
        reg = _parse_oauth_json(reg_resp, "OAuth dynamic client registration")
        client_id = reg.get("client_id")
        if not _valid_token_str(client_id):
            raise ClientError(EXIT_AUTH, "OAuth client registration missing client_id")

        auth_parts = urllib.parse.urlsplit(endpoints["authorization_endpoint"])
        oauth_params = {
            "response_type": "code",
            "client_id": client_id,
            "redirect_uri": redirect_uri,
            "scope": OAUTH_SCOPE,
            "state": state,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
            "resource": MCP_RESOURCE,
        }
        merged_query = [
            (k, v)
            for k, v in urllib.parse.parse_qsl(auth_parts.query, keep_blank_values=True)
            if k not in oauth_params
        ]
        merged_query.extend(oauth_params.items())
        auth_url = urllib.parse.urlunsplit(
            auth_parts._replace(query=urllib.parse.urlencode(merged_query))
        )
        if auth_url_writer is not None:
            if not open_browser or callback_port != 0:
                auth_url_writer(f"Using loopback callback {redirect_uri} (for a remote/host browser, forward with: ssh -L {port}:127.0.0.1:{port} <host>).\n")
            auth_url_writer(f"Authorize Ärikratt MCP in your browser:\n{auth_url}\n")
        if open_browser:
            try:
                webbrowser.open(auth_url)
            except Exception:
                pass
        if on_authorize_url is not None:
            on_authorize_url(auth_url)

        if not done.wait(timeout=callback_timeout):
            raise ClientError(EXIT_UNAVAILABLE, "OAuth login timed out waiting for browser callback")
        params = result_box.get("params", {})
        if params.get("error"):
            raise ClientError(EXIT_AUTH, f"OAuth login denied: {_sanitize(params['error'], None, 80)}")
        got_state = params.get("state", "")
        if not _bytes_equal_safe(got_state, state):
            raise ClientError(EXIT_AUTH, "OAuth callback state mismatch")
        if "iss" in params and params["iss"] != MCP_ORIGIN:
            raise ClientError(EXIT_AUTH, "OAuth callback issuer mismatch")
        code = params.get("code", "")
        if not _valid_token_str(code):
            raise ClientError(EXIT_AUTH, "OAuth callback missing authorization code")

        pkce_secrets = [code, verifier]
        token_form = urllib.parse.urlencode(
            {
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": redirect_uri,
                "client_id": client_id,
                "code_verifier": verifier,
                "resource": MCP_RESOURCE,
            }
        ).encode("ascii")
        try:
            token_resp = oauth_transport(
                "POST",
                endpoints["token_endpoint"],
                token_form,
                {"Content-Type": "application/x-www-form-urlencoded"},
                REQUEST_TIMEOUT,
            )
            token_payload = _parse_oauth_json(token_resp, "OAuth token exchange", pkce_secrets)
        except ClientError as exc:
            raise ClientError(exc.code, _sanitize(exc.message, pkce_secrets)) from exc
        record = _build_token_record(
            token_payload,
            client_id=client_id,
            token_endpoint=endpoints["token_endpoint"],
            wall_clock=wall_clock,
        )
        with _token_lock(token_path):
            _save_token_data(token_path, record)
        return {"ok": True, "auth": "oauth", "token_file": token_path, "expires_at": record["expires_at"]}
    finally:
        server.shutdown()
        server.server_close()
        thread.join(timeout=2.0)


def oauth_logout(token_path: str) -> dict[str, Any]:
    with _token_lock(token_path):
        try:
            os.unlink(token_path)
        except FileNotFoundError:
            pass
        except OSError as exc:
            raise ClientError(EXIT_ERROR, f"failed to remove OAuth token file ({_sanitize(str(exc), None, 120)})") from exc
    return {"ok": True}


def _normalize_coord(value: str) -> str:
    s = unicodedata.normalize("NFC", value.strip())
    return _SUPERSCRIPT_RUN_RE.sub(lambda m: "^" + m.group(1).translate(_SUPERSCRIPT_MAP), s)


def _change_item_matches_rt_id(item: dict[str, Any], target_rt_id: str) -> bool:
    if item["rt_id"] == target_rt_id:
        return True
    redaction_id = item.get("redaction_id")
    return isinstance(redaction_id, str) and redaction_id == target_rt_id


def _act_matches_rt_id(act: dict[str, Any], target_rt_id: str) -> bool:
    if act["rt_id"] == target_rt_id:
        return True
    redaction_id = act.get("redaction_id")
    return isinstance(redaction_id, str) and bool(redaction_id.strip()) and redaction_id == target_rt_id


def _coords_match(payload: dict[str, Any], params: dict[str, Any]) -> bool:
    if not (_is_int(payload.get("act_id")) and payload["act_id"] == params["act_id"]):
        return False
    for key in ("paragraph", "section", "point"):
        val = payload.get(key)
        if key in params:
            if not (isinstance(val, str) and val.strip()) or _normalize_coord(val) != _normalize_coord(params[key]):
                return False
        else:
            if val is None:
                continue
            if not isinstance(val, str):
                return False
            if key == "section" and "point" in params:
                continue
            if val.strip():
                return False
    return True


def parse_cli(argv: Sequence[str]) -> tuple[str, dict[str, Any]]:
    if not argv:
        raise ClientError(EXIT_USAGE, "usage: lawyer-mcp.py ACTION [name=value ...] | --self-test | --login [--no-browser] [--callback-port PORT] | --logout")
    if argv[0] == "--self-test":
        if len(argv) != 1:
            raise ClientError(EXIT_USAGE, "--self-test takes no additional arguments")
        return "__self_test__", {}
    if argv[0] == "--login":
        open_browser, callback_port, seen_port = True, 0, False
        i = 1
        while i < len(argv):
            tok = argv[i]
            if tok == "--no-browser" and open_browser:
                open_browser = False
                i += 1
            elif tok == "--callback-port" and not seen_port and i + 1 < len(argv):
                port_str = argv[i + 1]
                if not _INT_RES[1].match(port_str) or not (1 <= int(port_str) <= 65535):
                    raise ClientError(EXIT_USAGE, "invalid integer for --callback-port (expected 1..65535)")
                callback_port, seen_port = int(port_str), True
                i += 2
            else:
                raise ClientError(EXIT_USAGE, "usage: lawyer-mcp.py --login [--no-browser] [--callback-port PORT]")
        return "__login__", {"open_browser": open_browser, "callback_port": callback_port}
    if argv[0] == "--logout":
        if len(argv) != 1:
            raise ClientError(EXIT_USAGE, "--logout takes no additional arguments")
        return "__logout__", {}
    action = argv[0]
    if action not in ACTIONS:
        raise ClientError(EXIT_USAGE, f"unsupported action: {_sanitize(action, max_len=40)}")
    req, opt = ACTIONS[action]
    raw: dict[str, str] = {}
    for tok in argv[1:]:
        k, sep, v = tok.partition("=")
        if not sep or k not in (req | opt) or k in raw:
            raise ClientError(EXIT_USAGE, f"invalid or duplicate parameter for {action}: {_sanitize(k, max_len=40)}")
        raw[k] = v
    if req - raw.keys():
        raise ClientError(EXIT_USAGE, f"missing required parameter(s): {', '.join(sorted(req - raw.keys()))}")
    if action == "act" and (("act_id" in raw) == ("rt_id" in raw)):
        raise ClientError(EXIT_USAGE, "act requires exactly one of act_id or rt_id")
    params: dict[str, Any] = {}
    for k, v in raw.items():
        if k in ("act_id", "change_id", "offset", "limit"):
            if k == "offset":
                lo, hi = 0, MAX_OFFSET
            elif k == "limit":
                lo, hi = 1, MAX_CHANGES_LIMIT if action == "changes" else MAX_SERVER_LIMIT
            else:
                lo, hi = 1, MAX_ID
            if not _INT_RES[1 if lo else 0].match(v) or not (lo <= int(v) <= hi):
                raise ClientError(EXIT_USAGE, f"invalid integer for {k}")
            params[k] = int(v)
        else:
            val = unicodedata.normalize("NFC", v.strip())
            if _has_ctrl(v) or not val or len(val) > (64 if k == "since" else 8 if k == "language" else MAX_STR_LEN):
                raise ClientError(EXIT_USAGE, f"invalid value for {k}")
            if k == "since":
                try:
                    dt.datetime.fromisoformat(val.replace("Z", "+00:00"))
                except ValueError as exc:
                    raise ClientError(EXIT_USAGE, "invalid ISO-8601 timestamp for since") from exc
            elif k == "language":
                if not _LANG_RE.match(val):
                    raise ClientError(EXIT_USAGE, "invalid language code")
                val = val.upper()
            params[k] = val
    if action == "eu_citation" and "language" not in params:
        params["language"] = "EN"
    return action, params


def https_post_mcp(
    body: bytes,
    api_key: str,
    timeout: float,
    *,
    clock: Callable[[], float] = time.monotonic,
) -> HttpResponse:
    if len(body) > MAX_REQUEST_BYTES:
        raise ClientError(EXIT_USAGE, "MCP request exceeds 8000-byte limit")
    if timeout <= 0:
        raise ClientError(EXIT_UNAVAILABLE, "request timeout exceeded")
    deadline = clock() + timeout

    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    conn = http.client.HTTPSConnection(
        MCP_HOST, MCP_PORT, timeout=_remaining_deadline(deadline, clock, "request timeout exceeded"), context=ctx
    )
    headers = {
        "Host": MCP_HOST, "Authorization": f"Bearer {api_key}", "MCP-Protocol-Version": MCP_PROTOCOL_VERSION,
        "Mcp-Method": MCP_METHOD, "Mcp-Name": MCP_TOOL_NAME, "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream", "User-Agent": USER_AGENT,
    }
    resp = None
    try:
        conn.request("POST", MCP_PATH, body=body, headers=headers)
        _sync_socket_timeout(conn, None, _remaining_deadline(deadline, clock, "request timeout exceeded"))
        resp = conn.getresponse()
        read_fn = resp.read1 if hasattr(resp, "read1") else resp.read
        buf = bytearray()
        while len(buf) <= MAX_RESPONSE_BYTES:
            _sync_socket_timeout(conn, resp, _remaining_deadline(deadline, clock, "request timeout exceeded"))
            chunk = read_fn(min(READ_CHUNK_BYTES, MAX_RESPONSE_BYTES + 1 - len(buf)))
            if not chunk:
                break
            buf.extend(chunk)
        _remaining_deadline(deadline, clock, "request timeout exceeded")
        if len(buf) > MAX_RESPONSE_BYTES:
            raise ClientError(EXIT_ERROR, "MCP response exceeded byte limit")
        return HttpResponse(resp.status, resp.getheader("Content-Type") or "", bytes(buf))
    except ClientError:
        raise
    except (socket.timeout, TimeoutError, ssl.SSLError, http.client.HTTPException, OSError) as exc:
        raise ClientError(EXIT_UNAVAILABLE, f"MCP transport error: {_sanitize(str(exc), api_key, 120)}") from exc
    finally:
        if resp is not None:
            resp.close()
        conn.close()


def decode_mcp_response(resp: HttpResponse, expected_id: int, secret: str | Sequence[str] | None = None) -> dict[str, Any]:
    if len(resp.body) > MAX_RESPONSE_BYTES:
        raise ClientError(EXIT_ERROR, "MCP response exceeded byte limit")
    s = resp.status
    if s != 200:
        code = EXIT_AUTH if s in (401, 403) else EXIT_NOT_FOUND if s == 404 else EXIT_UNAVAILABLE if (s == 429 or 500 <= s < 600) else EXIT_ERROR
        note = " (rate limited)" if s == 429 else " (redirect refused)" if 300 <= s < 400 else ""
        raise ClientError(code, f"MCP HTTP {s}{note}")
    try:
        body_text = resp.body.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ClientError(EXIT_ERROR, "MCP response is not valid UTF-8") from exc
    secret_list = [secret] if isinstance(secret, str) else list(secret or ())
    if any(sec and len(sec) >= 6 and sec in body_text for sec in secret_list):
        raise ClientError(EXIT_ERROR, "MCP response contained credential material")
    media = resp.content_type.split(";", 1)[0].strip().lower()
    if media == "application/json":
        try:
            rpc = json.loads(body_text)
        except json.JSONDecodeError as exc:
            raise ClientError(EXIT_ERROR, "MCP response is not valid JSON") from exc
    elif media == "text/event-stream":
        events, buf, matched = [], [], []
        for line in re.split(r"\r\n|\r|\n", body_text) + [""]:
            if line == "":
                if buf:
                    events.append("\n".join(buf)); buf = []
            elif not line.startswith(":"):
                f, sep, v = line.partition(":")
                if sep and f == "data":
                    buf.append(v[1:] if v.startswith(" ") else v)
        for ev in (e for e in events if e.strip()):
            try:
                obj = json.loads(ev)
            except json.JSONDecodeError as exc:
                raise ClientError(EXIT_ERROR, "invalid JSON in MCP event stream") from exc
            if not isinstance(obj, dict):
                raise ClientError(EXIT_ERROR, "non-object JSON in MCP event stream")
            if "id" in obj:
                if not (_is_int(obj["id"]) and obj["id"] == expected_id):
                    raise ClientError(EXIT_ERROR, "mismatched JSON-RPC id in event stream")
                matched.append(obj)
        if len(matched) != 1:
            raise ClientError(EXIT_ERROR, "expected one JSON-RPC response in event stream")
        rpc = matched[0]
    else:
        raise ClientError(EXIT_ERROR, f"unsupported MCP Content-Type: {_sanitize(media, secret, 40)}")
    if not isinstance(rpc, dict) or rpc.get("jsonrpc") != "2.0" or not (_is_int(rpc.get("id")) and rpc["id"] == expected_id) or rpc.get("error") is not None:
        raise ClientError(EXIT_ERROR, "invalid JSON-RPC 2.0 response or error")
    result = rpc.get("result")
    if not isinstance(result, dict) or not isinstance(result.get("isError", False), bool) or result.get("isError"):
        raise ClientError(EXIT_ERROR, "MCP tool returned isError or invalid result")
    if result.get("structuredContent") is not None:
        payload = result["structuredContent"]
    else:
        c = result.get("content")
        if not isinstance(c, list) or len(c) != 1 or not isinstance(c[0], dict) or c[0].get("type") != "text" or not isinstance(c[0].get("text"), str):
            raise ClientError(EXIT_ERROR, "MCP result must provide structuredContent or single text block")
        try:
            payload = json.loads(c[0]["text"])
        except json.JSONDecodeError as exc:
            raise ClientError(EXIT_ERROR, "MCP text content is not valid JSON") from exc
    if not isinstance(payload, dict) or payload.get("error") is not None or payload.get("detail") is not None:
        raise ClientError(EXIT_ERROR, "MCP tool payload invalid or reported error")
    return payload


def _check_status(p: dict[str, Any], action: str) -> str:
    st = p.get("status")
    if not isinstance(st, str) or not st:
        raise ClientError(EXIT_ERROR, f"{action}: missing status")
    if st == "unavailable":
        if action == "citation" and p.get("text_status") == "provision_withheld":
            raise ClientError(EXIT_UNVERIFIED, "withheld: citation text withheld by source (provision_withheld)")
        raise ClientError(EXIT_UNAVAILABLE, f"unavailable: {action} service unavailable")
    if st == "not_found":
        raise ClientError(EXIT_NOT_FOUND, f"not_found: {action} returned no match")
    if st == "ambiguous" or p.get("ambiguous") is True:
        raise ClientError(EXIT_UNVERIFIED, f"ambiguous: {action} returned ambiguous match")
    return st


class LawyerMcpClient:
    def __init__(self, token_source: str | OAuthTokenManager, *, transport: TransportFn = https_post_mcp, clock: Callable[[], float] = time.monotonic) -> None:
        self._token_manager = token_source if isinstance(token_source, OAuthTokenManager) else None
        self._static_token = None if isinstance(token_source, OAuthTokenManager) else token_source
        self._transport, self._clock, self._rpc_id = transport, clock, 0

    def _secrets(self) -> list[str]:
        if self._token_manager is not None:
            return self._token_manager.secrets()
        return [self._static_token] if self._static_token else []

    def call_tool(self, arguments: dict[str, Any], *, deadline: float | None = None) -> dict[str, Any]:
        if "limit" in arguments and not (_is_int(arguments["limit"]) and 1 <= arguments["limit"] <= MAX_SERVER_LIMIT):
            raise ClientError(EXIT_USAGE, f"MCP request limit must be between 1 and {MAX_SERVER_LIMIT}")
        self._rpc_id += 1
        req_obj = {
            "jsonrpc": "2.0",
            "id": self._rpc_id,
            "method": MCP_METHOD,
            "params": {
                "name": MCP_TOOL_NAME,
                "arguments": arguments,
                "_meta": MCP_REQUEST_META,
            },
        }
        body = json.dumps(req_obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if len(body) > MAX_REQUEST_BYTES:
            raise ClientError(EXIT_USAGE, "MCP request exceeds 8000-byte limit")
        def _remaining_timeout() -> float:
            rem = REQUEST_TIMEOUT if deadline is None else min(REQUEST_TIMEOUT, deadline - self._clock())
            if rem <= 0:
                raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
            return rem

        _remaining_timeout()
        token = self._token_manager.get_access_token(deadline=deadline) if self._token_manager is not None else (self._static_token or "")
        resp = self._transport(body, token, _remaining_timeout())
        if deadline is not None and self._clock() > deadline:
            raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
        if resp.status == 401 and self._token_manager is not None and self._token_manager.can_refresh():
            token = self._token_manager.refresh(failed_token=token, deadline=deadline)
            resp = self._transport(body, token, _remaining_timeout())
            if deadline is not None and self._clock() > deadline:
                raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
        return decode_mcp_response(resp, self._rpc_id, self._secrets())

    def execute(self, action: str, params: dict[str, Any]) -> dict[str, Any]:
        if action == "__self_test__":
            p = self.call_tool({"action": "search", "query": "seadus", "offset": 0, "limit": 1})
            if p.get("status") == "unavailable":
                raise ClientError(EXIT_UNAVAILABLE, "unavailable: search service unavailable")
            if p.get("status") not in ("available", "not_found") or (p.get("status") == "available" and not isinstance(p.get("items"), list)):
                raise ClientError(EXIT_ERROR, "self-test received invalid search response")
            return {"ok": True}
        if action in ("search", "eu_search"):
            p = self.call_tool({"action": action, **params})
            items, total, nxt = p.get("items"), p.get("total"), p.get("next_offset")
            start_off = params.get("offset", 0)
            if (
                _check_status(p, action) != "available"
                or not isinstance(items, list)
                or not all(isinstance(x, dict) for x in items)
                or not (_is_int(total) and total >= 0)
                or (nxt is not None and not (_is_int(nxt) and len(items) > 0 and nxt == start_off + len(items)))
                or (nxt is None and start_off + len(items) < total)
            ):
                raise ClientError(EXIT_ERROR, f"{action}: invalid response shape")
            return p
        if action in ("act", "impact", "eu_citation"):
            p = self.call_tool({"action": action, **params})
            st = _check_status(p, action)
            nxt = p.get("next_offset")
            if action == "act":
                act = p.get("act")
                if (
                    st != "available"
                    or not isinstance(act, dict)
                    or not (_is_int(act.get("id")) and act["id"] >= 1)
                    or not (isinstance(act.get("rt_id"), str) and act["rt_id"].strip())
                    or ("act_id" in params and act["id"] != params["act_id"])
                    or ("rt_id" in params and not _act_matches_rt_id(act, params["rt_id"]))
                ):
                    raise ClientError(EXIT_ERROR, "act: invalid response shape or mismatched act identity")
                return p
            if (
                (action == "impact" and st not in ("available", "unknown"))
                or (
                    action == "eu_citation"
                    and (
                        st not in EU_CITATION_STATUSES
                        or (nxt is not None and not (_is_int(nxt) and nxt > params.get("offset", 0)))
                    )
                )
            ):
                raise ClientError(EXIT_ERROR, f"{action}: invalid response shape")
            return p
        return self._resolve_citation(params) if action == "citation" else self._resolve_changes(params)

    def _resolve_citation(self, params: dict[str, Any]) -> dict[str, Any]:
        deadline, start_off = self._clock() + TOTAL_TIMEOUT, params.get("offset", 0)
        offset, total_bytes, chunks, first, first_fp, exp_len = start_off, 0, [], None, None, None
        for page_idx in range(MAX_CITATION_PAGES):
            p = self.call_tool({"action": "citation", **{**params, "offset": offset}}, deadline=deadline)
            st = _check_status(p, "citation")
            if (
                st == "withheld"
                or p.get("text_withheld") is True
                or (isinstance(p.get("matches"), list) and len(p["matches"]) > 1)
                or (_is_int(p.get("match_count")) and p["match_count"] > 1)
            ):
                raise ClientError(EXIT_UNVERIFIED, "citation: unverified, withheld, or ambiguous response")
            in_force = p.get("in_force")
            text = p.get("text")
            text_status = p.get("text_status")
            is_noncurrent_withheld = (
                st in NONCURRENT_CITATION_STATUSES
                and in_force is False
                and text_status in NONCURRENT_WITHHELD_TEXT_STATUSES
                and text is None
            )
            if (
                st not in CITATION_STATUSES
                or (isinstance(text_status, str) and (text_status.startswith("withheld") or text_status == "provision_withheld") and not is_noncurrent_withheld)
                or (st != "unknown" and not isinstance(in_force, bool))
                or (st == "unknown" and in_force is not None and not isinstance(in_force, bool))
                or (st != "unknown" and not is_noncurrent_withheld and not isinstance(text, str))
                or (st == "unknown" and text is not None and not isinstance(text, str))
            ):
                raise ClientError(EXIT_UNVERIFIED, "citation: unverified, withheld, or ambiguous response")
            if not _coords_match(p, params) or any(
                k in p and p[k] is not None and not (_is_int(p[k]) and p[k] == offset) for k in ("offset", "text_offset")
            ):
                raise ClientError(EXIT_ERROR, "citation: identifier or offset mismatch")
            tlen = p.get("text_length")
            if tlen is not None and not (_is_int(tlen) and tlen >= 0):
                raise ClientError(EXIT_ERROR, "citation: invalid text_length")
            fp = tuple(p.get(k) for k in CITATION_FP_KEYS)
            if first is None:
                first, first_fp, exp_len = dict(p), fp, tlen
            elif fp != first_fp or not isinstance(text, str) or not text:
                raise ClientError(EXIT_ERROR, "citation: identity, redaction, status, or snapshot changed during pagination")
            if isinstance(text, str):
                total_bytes += len(text.encode("utf-8"))
                if total_bytes > MAX_CITATION_BYTES:
                    raise ClientError(EXIT_ERROR, "citation: reassembled text exceeds byte limit")
                chunks.append(text)
            nxt = p.get("next_offset")
            if nxt is None:
                if chunks:
                    full = "".join(chunks)
                    if (
                        p.get("truncated") is True
                        or (exp_len is not None and start_off + len(full) != exp_len)
                        or (st == "valid" and not full.strip())
                    ):
                        raise ClientError(EXIT_ERROR, "citation: truncated or empty text")
                    if page_idx > 0:
                        first["text"], first["next_offset"] = full, None
                        if "truncated" in first:
                            first["truncated"] = False
                return first
            if not (isinstance(p.get("snapshot_id"), str) and p["snapshot_id"].strip()) or not isinstance(text, str) or not text or not (_is_int(nxt) and nxt == offset + len(text)):
                raise ClientError(EXIT_ERROR, "citation: invalid pagination cursor or missing snapshot_id")
            offset = nxt
        raise ClientError(EXIT_ERROR, "citation: exceeded maximum page limit without completion")

    def _resolve_changes(self, params: dict[str, Any]) -> dict[str, Any]:
        deadline, start_off, limit = self._clock() + TOTAL_TIMEOUT, params.get("offset", 0), params.get("limit", 10)
        offset, collected, first = start_off, [], None
        seen_ids: set[str] = set()
        merged_warnings: list[Any] = []
        has_malformed_warnings, malformed_warnings = False, None
        for page_idx in range(MAX_CHANGES_PAGES):
            rem = limit - len(collected)
            page_limit = min(rem, MAX_CHANGES_PAGE_LIMIT)
            p = self.call_tool({"action": "changes", **params, "offset": offset, "limit": page_limit}, deadline=deadline)
            items, total, snapshot_id, as_of, nxt = p.get("items"), p.get("total"), p.get("snapshot_id"), p.get("as_of"), p.get("next_offset")
            if (
                _check_status(p, "changes") != "available"
                or not isinstance(items, list)
                or not all(
                    isinstance(x, dict)
                    and isinstance(x.get("rt_id"), str) and bool(x["rt_id"].strip())
                    and ("rt_id" not in params or _change_item_matches_rt_id(x, params["rt_id"]))
                    and (_is_int(x.get("id")) or (isinstance(x.get("id"), str) and bool(x["id"].strip())))
                    for x in items
                )
                or len(items) > page_limit
                or not (_is_int(total) and total >= 0)
                or not (isinstance(snapshot_id, str) and snapshot_id.strip())
                or not (isinstance(as_of, str) and as_of.strip())
                or (nxt is not None and not (_is_int(nxt) and len(items) > 0 and nxt == offset + len(items)))
            ):
                raise ClientError(EXIT_ERROR, "changes: invalid response shape, event identity, pagination, or missing snapshot_id/as_of")
            if first is None:
                first = dict(p)
            elif snapshot_id != first["snapshot_id"] or as_of != first["as_of"] or total != first["total"]:
                raise ClientError(EXIT_ERROR, "changes: snapshot_id, as_of, or total changed during pagination")
            if p.get("partial") is True:
                first["partial"] = True
            w = p.get("warnings")
            if w is not None:
                if isinstance(w, list):
                    merged_warnings.extend(w)
                else:
                    has_malformed_warnings, malformed_warnings = True, w
            for item in items:
                ev_key = str(item["id"])
                if ev_key in seen_ids:
                    raise ClientError(EXIT_ERROR, "changes: duplicate event id in paginated query")
                seen_ids.add(ev_key)
            collected.extend(items)
            if nxt is None or len(collected) >= limit or page_idx == MAX_CHANGES_PAGES - 1:
                if nxt is None and start_off + len(collected) < total:
                    raise ClientError(EXIT_ERROR, "changes: incomplete result reported without next_offset")
                first["items"] = collected
                first["next_offset"] = None if nxt is None else nxt
                if has_malformed_warnings:
                    first["warnings"] = malformed_warnings
                elif merged_warnings:
                    first["warnings"] = merged_warnings
                return first
            offset = nxt
        raise ClientError(EXIT_ERROR, "changes: exceeded maximum page limit without completion")


def main(
    argv: Sequence[str] | None = None,
    *,
    env: Mapping[str, str] | None = None,
    transport: TransportFn = https_post_mcp,
    oauth_transport: OAuthTransportFn = https_oauth_request,
    clock: Callable[[], float] = time.monotonic,
    wall_clock: Callable[[], float] = time.time,
    stdout: Any = None,
    stderr: Any = None,
    on_authorize_url: Callable[[str], None] | None = None,
) -> int:
    out, err, manager = stdout or sys.stdout, stderr or sys.stderr, None
    active_env = os.environ if env is None else env
    try:
        action, params = parse_cli(sys.argv[1:] if argv is None else argv)
        token_path = default_token_path(active_env)
        if action == "__login__":
            res = oauth_login(
                token_path,
                open_browser=params["open_browser"],
                callback_port=params["callback_port"],
                oauth_transport=oauth_transport,
                wall_clock=wall_clock,
                auth_url_writer=err.write,
                on_authorize_url=on_authorize_url,
            )
            out.write(json.dumps(res, ensure_ascii=False, separators=(",", ":")) + "\n")
            return EXIT_OK
        if action == "__logout__":
            res = oauth_logout(token_path)
            out.write(json.dumps(res, ensure_ascii=False, separators=(",", ":")) + "\n")
            return EXIT_OK
        manager = OAuthTokenManager.from_file(token_path, oauth_transport=oauth_transport, wall_clock=wall_clock, clock=clock)
        res = LawyerMcpClient(manager, transport=transport, clock=clock).execute(action, params)
        out.write(json.dumps(res, ensure_ascii=False, separators=(",", ":")) + "\n")
        return EXIT_OK
    except ClientError as exc:
        err.write(_sanitize(exc.message, manager.secrets() if manager is not None else None, max_len=500) + "\n")
        return exc.code


if __name__ == "__main__":
    raise SystemExit(main())
