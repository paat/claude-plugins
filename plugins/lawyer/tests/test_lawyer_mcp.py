#!/usr/bin/env python3
"""Focused unit tests for plugins/lawyer/scripts/lawyer-mcp.py (mocked transport only)."""

from __future__ import annotations

import errno
import fcntl
import http.client
import importlib.util
import io
import json
import os
import socket
import ssl
import stat
import sys
import tempfile
import threading
import time
import unittest
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any
from unittest import mock

SCRIPT_PATH = Path(__file__).resolve().parents[1] / "scripts" / "lawyer-mcp.py"


def _load_module():
    spec = importlib.util.spec_from_file_location("lawyer_mcp", SCRIPT_PATH)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = mod
    spec.loader.exec_module(mod)
    return mod


lm = _load_module()
FAKE_KEY = "test-synthetic-oauth-access-0001"
FAKE_REFRESH = "test-synthetic-oauth-refresh-0001"
_TOKEN_TMPDIR = tempfile.TemporaryDirectory(prefix="lawyer-mcp-test-")
FAKE_TOKEN_PATH = str(Path(_TOKEN_TMPDIR.name) / "arikratt-oauth.json")
Path(FAKE_TOKEN_PATH).write_text(
    json.dumps(
        {
            "issuer": lm.MCP_ORIGIN,
            "resource": lm.MCP_RESOURCE,
            "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
            "client_id": "test-client-123",
            "access_token": FAKE_KEY,
            "refresh_token": FAKE_REFRESH,
            "token_type": "Bearer",
            "expires_at": 4_000_000_000,
        }
    ),
    encoding="utf-8",
)
EXPECTED_META = {
    "io.modelcontextprotocol/protocolVersion": "2026-07-28",
    "io.modelcontextprotocol/clientCapabilities": {},
}


def _env_fields(**extra: Any) -> dict[str, Any]:
    base: dict[str, Any] = {
        "coverage": {"scope": "state_law", "partial": False},
        "sources": [{"name": "Riigi Teataja", "url": "https://www.riigiteataja.ee"}],
        "snapshot_id": "snap-2026-07-01",
        "as_of": "2026-07-01T10:00:00Z",
        "disclaimer": "Verify operative redaction.",
    }
    base.update(extra)
    return base


def _eu_estonia_evidence(**extra: Any) -> dict[str, Any]:
    base: dict[str, Any] = {
        "checked_at": "2026-07-01T10:00:00Z",
        "instrument_kind": "regulation",
        "applicability_basis": "direct_regulation",
        "dataset_measure_status": "unknown",
        "territorial_scope": "eu_all_member_states",
        "events": [
            {
                "kind": "entry_into_force",
                "date": "2016-05-24",
                "partial": False,
                "qualifier": None,
                "article": "99",
            }
        ],
        "addressees": [],
    }
    base.update(extra)
    return base


def _json_resp(payload: dict[str, Any], *, rpc_id: int = 1, as_text: bool = False, is_error: bool = False, http_status: int = 200) -> Any:
    res: dict[str, Any] = (
        {"content": [{"type": "text", "text": json.dumps(payload, ensure_ascii=False)}], "isError": is_error}
        if as_text
        else {"structuredContent": payload, "isError": is_error}
    )
    body = json.dumps({"jsonrpc": "2.0", "id": rpc_id, "result": res}, ensure_ascii=False).encode("utf-8")
    return lm.HttpResponse(http_status, "application/json", body)


def _sse_resp(payload: dict[str, Any], *, rpc_id: int = 1) -> Any:
    notif = json.dumps({"jsonrpc": "2.0", "method": "notifications/progress", "params": {"p": 1}})
    rpc = json.dumps({"jsonrpc": "2.0", "id": rpc_id, "result": {"structuredContent": payload, "isError": False}}, indent=2)
    lines = [": keep-alive", "", "event: message", f"data: {notif}", "", "event: message"]
    lines.extend(f"data: {ln}" for ln in rpc.splitlines())
    lines.append("")
    return lm.HttpResponse(200, "text/event-stream; charset=utf-8", "\r\n".join(lines).encode("utf-8"))


class FakeTransport:
    def __init__(self, responses: list[Any]) -> None:
        self._responses = list(responses)
        self.calls: list[dict[str, Any]] = []

    def __call__(self, body: bytes, api_key: str, timeout: float) -> Any:
        req = json.loads(body.decode("utf-8"))
        self.calls.append({"req": req, "api_key": api_key, "timeout": timeout})
        if not self._responses:
            raise AssertionError("Unexpected extra MCP call")
        nxt = self._responses.pop(0)
        if isinstance(nxt, BaseException):
            raise nxt
        return nxt(req) if callable(nxt) else nxt


def _run(
    argv: list[str],
    *,
    transport: Any = None,
    oauth_transport: Any = None,
    env: dict[str, str] | None = None,
    clock: Any = None,
    wall_clock: Any = None,
    on_authorize_url: Any = None,
) -> tuple[int, str, str]:
    out, err = io.StringIO(), io.StringIO()
    kwargs: dict[str, Any] = {"env": {lm.TOKEN_FILE_ENV: FAKE_TOKEN_PATH} if env is None else env, "stdout": out, "stderr": err}
    if transport is not None:
        kwargs["transport"] = transport
    if oauth_transport is not None:
        kwargs["oauth_transport"] = oauth_transport
    if clock is not None:
        kwargs["clock"] = clock
    if wall_clock is not None:
        kwargs["wall_clock"] = wall_clock
    if on_authorize_url is not None:
        kwargs["on_authorize_url"] = on_authorize_url
    rc = lm.main(argv, **kwargs)
    return rc, out.getvalue(), err.getvalue()


class TestCliParsing(unittest.TestCase):
    def test_valid_actions_and_unicode_coords(self) -> None:
        self.assertEqual(lm.parse_cli(["--self-test"]), ("__self_test__", {}))
        self.assertEqual(lm.parse_cli(["search", "query=käibemaks", "offset=0", "limit=25"]), ("search", {"query": "käibemaks", "offset": 0, "limit": 25}))
        self.assertEqual(lm.parse_cli(["act", "act_id=42"]), ("act", {"act_id": 42}))
        self.assertEqual(lm.parse_cli(["act", "rt_id=1045568"]), ("act", {"rt_id": "1045568"}))
        self.assertEqual(
            lm.parse_cli(["citation", "act_id=30087", "paragraph=1¹", "section=2²", "point=3"]),
            ("citation", {"act_id": 30087, "paragraph": "1¹", "section": "2²", "point": "3"}),
        )
        self.assertEqual(lm.parse_cli(["changes", "since=2026-07-01T00:00:00Z", "limit=500"]), ("changes", {"since": "2026-07-01T00:00:00Z", "limit": 500}))
        self.assertEqual(lm.parse_cli(["changes", "since=2026-07-01T00:00:00Z", "rt_id=1045568", "limit=500"]), ("changes", {"since": "2026-07-01T00:00:00Z", "rt_id": "1045568", "limit": 500}))
        self.assertEqual(lm.parse_cli(["impact", "change_id=99"]), ("impact", {"change_id": 99}))
        self.assertEqual(lm.parse_cli(["eu_search", "query=GDPR"]), ("eu_search", {"query": "GDPR"}))
        self.assertEqual(lm.parse_cli(["eu_search", "query=GDPR", "language=et", "limit=25"]), ("eu_search", {"query": "GDPR", "language": "ET", "limit": 25}))
        self.assertEqual(lm.parse_cli(["eu_citation", "celex=32016R0679", "article=6"]), ("eu_citation", {"celex": "32016R0679", "article": "6", "language": "EN"}))
        self.assertEqual(lm.parse_cli(["eu_citation", "celex=32016R0679", "article=6", "language=et", "offset=10"]), ("eu_citation", {"celex": "32016R0679", "article": "6", "language": "ET", "offset": 10}))

    def test_invalid_cli_rejected(self) -> None:
        bad_cases = [
            [], ["--self-test", "query=x"], ["unknown"], ["search"], ["search", "query"],
            ["search", "query=a", "query=b"], ["search", "query=a", "foo=bar"],
            ["search", "query=a", "limit=26"], ["eu_search", "query=GDPR", "limit=26"],
            ["eu_search", "query=GDPR", "language=123"],
            ["changes", "rt_id="], ["changes", "rt_id=   "], ["changes", "limit=1001"],
            ["act"], ["act", "act_id=1", "rt_id=2"],
            ["act", "act_id=0"], ["act", "act_id=-5"], ["impact", "change_id=abc"],
            ["search", "query=a", "limit=0"], ["search", "query=a", "offset=-1"],
            ["changes", "since=not-a-date"], ["eu_citation", "celex=32016R0679", "article=6", "language=123"],
            ["eu_citation", "celex=32016R0679", "article=6", "offset=-1"],
            ["eu_citation", "celex=32016R0679", "article=6", "offset=abc"],
            ["search", "query=bad\nline"],
        ]
        for argv in bad_cases:
            with self.subTest(argv=argv):
                rc, out, err = _run(argv)
                self.assertEqual(rc, lm.EXIT_USAGE)
                self.assertEqual(out, "")
                self.assertTrue(err.strip())


class TestAuthTransportAndProtocol(unittest.TestCase):
    def test_missing_or_invalid_oauth_token_rejects_api_key_env(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            bad_json = Path(td) / "bad.json"
            bad_json.write_text("{not-json", encoding="utf-8")
            bad_host = Path(td) / "bad-host.json"
            bad_host.write_text(
                json.dumps(
                    {
                        "token_endpoint": "https://evil.example/oauth/token",
                        "client_id": "c1",
                        "access_token": "tok",
                    }
                ),
                encoding="utf-8",
            )
            bad_exp = Path(td) / "bad-exp.json"
            bad_exp.write_text(
                json.dumps(
                    {
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "tok",
                        "expires_at": True,
                    }
                ),
                encoding="utf-8",
            )
            for env in (
                {lm.TOKEN_FILE_ENV: str(Path(td) / "missing.json")},
                {lm.TOKEN_FILE_ENV: str(Path(td) / "missing.json"), "ARIKRATT_API_KEY": "should-be-ignored"},
                {lm.TOKEN_FILE_ENV: str(bad_json)},
                {lm.TOKEN_FILE_ENV: str(bad_host)},
                {lm.TOKEN_FILE_ENV: str(bad_exp)},
            ):
                rc, out, err = _run(["--self-test"], env=env)
                self.assertEqual(rc, lm.EXIT_AUTH)
                self.assertEqual(out, "")
                self.assertNotIn("should-be-ignored", err)
                self.assertIn("--login", err)

    def test_oauth_discovery_rejects_untrusted_host_or_missing_pkce(self) -> None:
        def _fake_oauth(method: str, url: str, body: Any, headers: Any, timeout: float) -> Any:
            if url.endswith(lm.OAUTH_PR_METADATA_PATH):
                return lm.HttpResponse(200, "application/json", json.dumps({"resource": lm.MCP_RESOURCE, "authorization_servers": [lm.MCP_ORIGIN]}).encode())
            return lm.HttpResponse(
                200,
                "application/json",
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "code_challenge_methods_supported": ["plain"],
                        "authorization_endpoint": f"{lm.MCP_ORIGIN}/oauth/authorize",
                        "token_endpoint": "https://evil.example/oauth/token",
                        "registration_endpoint": f"{lm.MCP_ORIGIN}/oauth/register",
                    }
                ).encode(),
            )

        with self.assertRaises(lm.ClientError) as ctx:
            lm.discover_oauth(oauth_transport=_fake_oauth)
        self.assertEqual(ctx.exception.code, lm.EXIT_AUTH)

    def test_oauth_login_pkce_dcr_callback_and_logout(self) -> None:
        oauth_calls: list[tuple[str, str, bytes | None]] = []

        def _fake_oauth(method: str, url: str, body: bytes | None, headers: Any, timeout: float) -> Any:
            oauth_calls.append((method, url, body))
            if url.endswith(lm.OAUTH_PR_METADATA_PATH):
                return lm.HttpResponse(200, "application/json", json.dumps({"resource": lm.MCP_RESOURCE, "authorization_servers": [lm.MCP_ORIGIN]}).encode())
            if url.endswith(lm.OAUTH_AS_METADATA_PATH):
                return lm.HttpResponse(
                    200,
                    "application/json",
                    json.dumps(
                        {
                            "issuer": lm.MCP_ORIGIN,
                            "code_challenge_methods_supported": ["S256"],
                            "authorization_endpoint": f"{lm.MCP_ORIGIN}/oauth/authorize",
                            "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                            "registration_endpoint": f"{lm.MCP_ORIGIN}/oauth/register",
                        }
                    ).encode(),
                )
            if url.endswith("/oauth/register"):
                reg = json.loads((body or b"{}").decode("utf-8"))
                self.assertEqual(reg["token_endpoint_auth_method"], "none")
                self.assertEqual(reg["scope"], "mcp:read")
                return lm.HttpResponse(201, "application/json", json.dumps({"client_id": "dyn-client-1"}).encode())
            if url.endswith("/oauth/token"):
                form = urllib.parse.parse_qs((body or b"").decode("ascii"))
                self.assertEqual(form["grant_type"], ["authorization_code"])
                self.assertEqual(form["client_id"], ["dyn-client-1"])
                self.assertEqual(form["resource"], [lm.MCP_RESOURCE])
                self.assertTrue(form["code_verifier"][0])
                return lm.HttpResponse(
                    200,
                    "application/json",
                    json.dumps({"access_token": "new-acc-tok-999", "refresh_token": "new-ref-tok-999", "expires_in": 3600}).encode(),
                )
            raise AssertionError(f"Unexpected OAuth URL: {url}")

        def _hit_callback(auth_url: str) -> None:
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(auth_url).query)
            self.assertEqual(q["code_challenge_method"], ["S256"])
            self.assertEqual(q["resource"], [lm.MCP_RESOURCE])
            cb = f"{q['redirect_uri'][0]}?code=abc123&state={urllib.parse.quote(q['state'][0])}&iss={urllib.parse.quote(lm.MCP_ORIGIN)}"
            with urllib.request.urlopen(cb, timeout=5) as resp:
                self.assertEqual(resp.status, 200)

        with tempfile.TemporaryDirectory() as td:
            tok_path = Path(td) / "sub" / "oauth.json"
            rc, out, err = _run(
                ["--login", "--no-browser"],
                oauth_transport=_fake_oauth,
                env={lm.TOKEN_FILE_ENV: str(tok_path)},
                wall_clock=lambda: 1000.0,
                on_authorize_url=_hit_callback,
            )
            self.assertEqual(rc, lm.EXIT_OK, err)
            summary = json.loads(out)
            self.assertTrue(summary["ok"])
            self.assertEqual(summary["auth"], "oauth")
            self.assertEqual(summary["expires_at"], 4600)
            self.assertNotIn("new-acc-tok-999", out + err)
            self.assertNotIn("new-ref-tok-999", out + err)
            self.assertEqual(stat.S_IMODE(os.stat(tok_path).st_mode), 0o600)
            saved = json.loads(tok_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["access_token"], "new-acc-tok-999")

            rc2, out2, _ = _run(["--logout"], env={lm.TOKEN_FILE_ENV: str(tok_path)})
            self.assertEqual(rc2, lm.EXIT_OK)
            self.assertEqual(json.loads(out2), {"ok": True})
            self.assertFalse(tok_path.exists())

    def test_oauth_proactive_and_401_refresh_and_redaction(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tok_path = Path(td) / "oauth.json"
            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c-ref",
                        "access_token": "old-acc-secret",
                        "refresh_token": "old-ref-secret",
                        "expires_at": 1030,
                    }
                ),
                encoding="utf-8",
            )
            refreshes: list[dict[str, Any]] = []

            def _refresh_ok(method: str, url: str, body: bytes | None, headers: Any, timeout: float) -> Any:
                refreshes.append(urllib.parse.parse_qs((body or b"").decode("ascii")))
                return lm.HttpResponse(200, "application/json", json.dumps({"access_token": f"ref-acc-{len(refreshes)}", "expires_in": 3600}).encode())

            tr = FakeTransport([_json_resp({"status": "available", "items": [], "total": 0, "next_offset": None})])
            rc, out, err = _run(
                ["--self-test"],
                transport=tr,
                oauth_transport=_refresh_ok,
                env={lm.TOKEN_FILE_ENV: str(tok_path)},
                wall_clock=lambda: 1000.0,
            )
            self.assertEqual(rc, lm.EXIT_OK, err)
            self.assertEqual(json.loads(out), {"ok": True})
            self.assertEqual(len(refreshes), 1)
            self.assertEqual(tr.calls[0]["api_key"], "ref-acc-1")
            saved = json.loads(tok_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["refresh_token"], "old-ref-secret")

            tr401 = FakeTransport(
                [
                    lm.HttpResponse(401, "application/json", b"{}"),
                    _json_resp({"status": "available", "items": [], "total": 0, "next_offset": None}),
                ]
            )
            rc, out, err = _run(
                ["--self-test"],
                transport=tr401,
                oauth_transport=_refresh_ok,
                env={lm.TOKEN_FILE_ENV: str(tok_path)},
                wall_clock=lambda: 1000.0,
            )
            self.assertEqual(rc, lm.EXIT_OK, err)
            self.assertEqual(len(refreshes), 2)
            self.assertEqual(tr401.calls[1]["api_key"], "ref-acc-2")

            def _refresh_fail(method: str, url: str, body: bytes | None, headers: Any, timeout: float) -> Any:
                return lm.HttpResponse(400, "application/json", json.dumps({"error": "invalid_grant old-ref-secret"}).encode())

            rc, out, err = _run(
                ["--self-test"],
                transport=FakeTransport([lm.HttpResponse(401, "application/json", b"{}")]),
                oauth_transport=_refresh_fail,
                env={lm.TOKEN_FILE_ENV: str(tok_path)},
                wall_clock=lambda: 1000.0,
            )
            self.assertEqual(rc, lm.EXIT_AUTH)
            self.assertNotIn("old-ref-secret", err)
            self.assertIn("--login", err)

    def test_oauth_round1_fixes_port_state_lock_deadline_url_and_redaction(self) -> None:
        # T-008: LOGIN_HINT references actual installed script path
        self.assertIn(str(SCRIPT_PATH), lm.LOGIN_HINT)

        # T-009: malformed port raises ClientError(EXIT_AUTH), not ValueError
        for bad_url in ("https://arikratt.ee:abc/oauth/token", "https://arikratt.ee:99999/oauth/token"):
            with self.assertRaises(lm.ClientError) as ctx:
                lm._validate_arikratt_https_url(bad_url, "token_endpoint")
            self.assertEqual(ctx.exception.code, lm.EXIT_AUTH)

        # T-001: --callback-port parsing & validation
        self.assertEqual(lm.parse_cli(["--login", "--no-browser", "--callback-port", "4567"]), ("__login__", {"open_browser": False, "callback_port": 4567}))
        for bad_argv in (["--login", "--callback-port"], ["--login", "--callback-port", "0"], ["--login", "--callback-port", "70000"], ["--login", "--callback-port", "1", "--callback-port", "2"]):
            rc, _, _ = _run(bad_argv)
            self.assertEqual(rc, lm.EXIT_USAGE)

        # T-002 + T-010: bad/non-ASCII state returns 400 and keeps waiting; exchange error redacts code & verifier
        captured: dict[str, str] = {}

        def _fake_oauth(method: str, url: str, body: bytes | None, headers: Any, timeout: float) -> Any:
            if url.endswith(lm.OAUTH_PR_METADATA_PATH):
                return lm.HttpResponse(200, "application/json", json.dumps({"resource": lm.MCP_RESOURCE, "authorization_servers": [lm.MCP_ORIGIN]}).encode())
            if url.endswith(lm.OAUTH_AS_METADATA_PATH):
                return lm.HttpResponse(
                    200,
                    "application/json",
                    json.dumps(
                        {
                            "issuer": lm.MCP_ORIGIN,
                            "code_challenge_methods_supported": ["S256"],
                            "authorization_endpoint": f"{lm.MCP_ORIGIN}/oauth/authorize",
                            "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                            "registration_endpoint": f"{lm.MCP_ORIGIN}/oauth/register",
                        }
                    ).encode(),
                )
            if url.endswith("/oauth/register"):
                return lm.HttpResponse(201, "application/json", json.dumps({"client_id": "dyn-c2"}).encode())
            if url.endswith("/oauth/token"):
                form = urllib.parse.parse_qs((body or b"").decode("ascii"))
                captured["code"] = form["code"][0]
                captured["verifier"] = form["code_verifier"][0]
                return lm.HttpResponse(400, "application/json", json.dumps({"error": f"bad {captured['code']} {captured['verifier']}"}).encode())
            raise AssertionError(url)

        def _bad_then_good_callback(auth_url: str) -> None:
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(auth_url).query)
            base = q["redirect_uri"][0]
            for qs in ("code=spoof&state=wrong", f"code=spoof&state={urllib.parse.quote('äöü')}"):
                try:
                    urllib.request.urlopen(f"{base}?{qs}", timeout=5)
                    raise AssertionError("Expected HTTP 400")
                except urllib.error.HTTPError as he:
                    self.assertEqual(he.code, 400)
            ok_url = f"{base}?code=real-code-xyz&state={urllib.parse.quote(q['state'][0])}&iss={urllib.parse.quote(lm.MCP_ORIGIN)}"
            with urllib.request.urlopen(ok_url, timeout=5) as resp:
                self.assertEqual(resp.status, 200)

        with tempfile.TemporaryDirectory() as td:
            tok_path = Path(td) / "oauth.json"
            rc, _, err = _run(
                ["--login", "--no-browser"],
                oauth_transport=_fake_oauth,
                env={lm.TOKEN_FILE_ENV: str(tok_path)},
                on_authorize_url=_bad_then_good_callback,
            )
            self.assertEqual(rc, lm.EXIT_AUTH)
            self.assertIn("ssh -L", err)
            self.assertNotIn("real-code-xyz", err)
            self.assertNotIn(captured["verifier"], err)

            # T-004: locked refresh reuses token written by another process; fails after logout; wraps OSError
            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "stale-tok",
                        "refresh_token": "ref-1",
                        "expires_at": 100,
                    }
                ),
                encoding="utf-8",
            )
            mgr = lm.OAuthTokenManager.from_file(str(tok_path), oauth_transport=_fake_oauth, wall_clock=lambda: 1000.0)
            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "winner-tok",
                        "refresh_token": "ref-2",
                        "expires_at": 9000,
                    }
                ),
                encoding="utf-8",
            )
            self.assertEqual(mgr.refresh(failed_token="stale-tok"), "winner-tok")
            tok_path.unlink()
            with self.assertRaises(lm.ClientError) as ctx:
                mgr.refresh(failed_token="winner-tok")
            self.assertEqual(ctx.exception.code, lm.EXIT_AUTH)
            with mock.patch("os.replace", side_effect=OSError("read-only")):
                with self.assertRaises(lm.ClientError) as ctx:
                    lm._save_token_data(str(tok_path), {"ok": True})
                self.assertEqual(ctx.exception.code, lm.EXIT_ERROR)

            # T-006: refresh respects absolute pagination deadline
            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "exp-tok",
                        "refresh_token": "ref-1",
                        "expires_at": 100,
                    }
                ),
                encoding="utf-8",
            )
            mgr_dl = lm.OAuthTokenManager.from_file(str(tok_path), oauth_transport=_fake_oauth, wall_clock=lambda: 1000.0, clock=lambda: 50.0)
            with self.assertRaises(lm.ClientError) as ctx:
                mgr_dl.get_access_token(deadline=49.0)
            self.assertEqual(ctx.exception.code, lm.EXIT_UNAVAILABLE)

    def test_refresh_persists_rotated_tokens_before_deadline(self) -> None:
        # T-001: a refresh that finishes after the pagination deadline must still
        # persist rotated credentials before raising EXIT_UNAVAILABLE.
        now = {"v": 0.0}
        seen = {"called": False}

        def clock() -> float:
            return now["v"]

        def transport(method: str, url: str, body: bytes | None, headers: Any, timeout: float) -> Any:
            seen["called"] = True
            self.assertEqual(method, "POST")
            now["v"] = 100.0
            return lm.HttpResponse(
                200,
                "application/json",
                json.dumps(
                    {"access_token": "rotated-access", "refresh_token": "rotated-refresh", "expires_in": 3600}
                ).encode(),
            )

        with tempfile.TemporaryDirectory() as td:
            tok_path = Path(td) / "oauth.json"
            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "old-access",
                        "refresh_token": "old-refresh",
                        "expires_at": 100,
                    }
                ),
                encoding="utf-8",
            )
            mgr = lm.OAuthTokenManager.from_file(
                str(tok_path), oauth_transport=transport, wall_clock=lambda: 1000.0, clock=clock
            )
            with self.assertRaises(lm.ClientError) as ctx:
                mgr.refresh(deadline=5.0)
            self.assertTrue(seen["called"])
            self.assertEqual(ctx.exception.code, lm.EXIT_UNAVAILABLE)
            self.assertEqual(ctx.exception.message, "total pagination timeout exceeded")
            saved = json.loads(tok_path.read_text(encoding="utf-8"))
            self.assertEqual(saved["access_token"], "rotated-access")
            self.assertEqual(saved["refresh_token"], "rotated-refresh")
            self.assertIn("rotated-access", mgr.secrets())
            self.assertIn("rotated-refresh", mgr.secrets())

            # Lock-reuse fast path still records the other process's token, then
            # raises when the clock is already past the deadline.
            now["v"] = 0.0
            calls = {"n": 0}

            def stepped_clock() -> float:
                calls["n"] += 1
                return 0.0 if calls["n"] == 1 else 100.0

            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "old-access",
                        "refresh_token": "old-refresh",
                        "expires_at": 100,
                    }
                ),
                encoding="utf-8",
            )
            mgr2 = lm.OAuthTokenManager.from_file(
                str(tok_path), oauth_transport=transport, wall_clock=lambda: 1000.0, clock=stepped_clock
            )
            winner = {
                "issuer": lm.MCP_ORIGIN,
                "resource": lm.MCP_RESOURCE,
                "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                "client_id": "c1",
                "access_token": "winner-access",
                "refresh_token": "winner-refresh",
                "expires_at": 9000,
            }
            tok_path.write_text(json.dumps(winner), encoding="utf-8")
            seen["called"] = False
            with self.assertRaises(lm.ClientError) as ctx2:
                mgr2.refresh(deadline=5.0)
            self.assertFalse(seen["called"])
            self.assertEqual(ctx2.exception.code, lm.EXIT_UNAVAILABLE)
            self.assertEqual(ctx2.exception.message, "total pagination timeout exceeded")
            self.assertEqual(json.loads(tok_path.read_text(encoding="utf-8"))["access_token"], "winner-access")
            self.assertIn("winner-access", mgr2.secrets())
            self.assertIn("winner-refresh", mgr2.secrets())

    def test_oauth_login_merges_existing_authorization_query(self) -> None:
        # T-002: authorization_endpoint query params are merged, not double-question-marked.
        captured: dict[str, str] = {}

        def _fake_oauth(method: str, url: str, body: bytes | None, headers: Any, timeout: float) -> Any:
            if url.endswith(lm.OAUTH_PR_METADATA_PATH):
                return lm.HttpResponse(
                    200,
                    "application/json",
                    json.dumps({"resource": lm.MCP_RESOURCE, "authorization_servers": [lm.MCP_ORIGIN]}).encode(),
                )
            if url.endswith(lm.OAUTH_AS_METADATA_PATH):
                return lm.HttpResponse(
                    200,
                    "application/json",
                    json.dumps(
                        {
                            "issuer": lm.MCP_ORIGIN,
                            "code_challenge_methods_supported": ["S256"],
                            "authorization_endpoint": f"{lm.MCP_ORIGIN}/oauth/authorize?tenant=ee&client_id=shadowed&flag=",
                            "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                            "registration_endpoint": f"{lm.MCP_ORIGIN}/oauth/register",
                        }
                    ).encode(),
                )
            if url.endswith("/oauth/register"):
                return lm.HttpResponse(201, "application/json", json.dumps({"client_id": "registered-client"}).encode())
            if url.endswith("/oauth/token"):
                return lm.HttpResponse(
                    200,
                    "application/json",
                    json.dumps({"access_token": "login-access", "refresh_token": "login-refresh", "expires_in": 3600}).encode(),
                )
            raise AssertionError(url)

        def _finish(auth_url: str) -> None:
            captured["url"] = auth_url
            q = urllib.parse.parse_qs(urllib.parse.urlsplit(auth_url).query, keep_blank_values=True)
            base = q["redirect_uri"][0]
            ok_url = f"{base}?code=real-code&state={urllib.parse.quote(q['state'][0])}"
            with urllib.request.urlopen(ok_url, timeout=5) as resp:
                self.assertEqual(resp.status, 200)

        with tempfile.TemporaryDirectory() as td:
            tok_path = Path(td) / "oauth.json"
            rc, _, err = _run(
                ["--login", "--no-browser"],
                oauth_transport=_fake_oauth,
                env={lm.TOKEN_FILE_ENV: str(tok_path)},
                on_authorize_url=_finish,
            )
            self.assertEqual(rc, 0, err)
        auth_url = captured["url"]
        self.assertEqual(auth_url.count("?"), 1)
        query = urllib.parse.parse_qs(urllib.parse.urlsplit(auth_url).query, keep_blank_values=True)
        self.assertEqual(query["tenant"], ["ee"])
        self.assertEqual(query["flag"], [""])
        self.assertEqual(query["client_id"], ["registered-client"])
        self.assertNotIn("shadowed", auth_url)
        self.assertIn("code_challenge", query)
        self.assertIn("state", query)
        self.assertEqual(query["code_challenge_method"], ["S256"])
        self.assertEqual(query["response_type"], ["code"])
        self.assertEqual(query["resource"], [lm.MCP_RESOURCE])
        self.assertEqual(query["scope"], [lm.OAUTH_SCOPE])

    def test_token_lock_deadline_does_not_wrap_or_leak_fd(self) -> None:
        # T-004: a held exclusive flock must surface EXIT_UNAVAILABLE, not EXIT_ERROR, and close the waiter fd.
        with tempfile.TemporaryDirectory() as td:
            tok_path = Path(td) / "oauth.json"
            tok_path.write_text(
                json.dumps(
                    {
                        "issuer": lm.MCP_ORIGIN,
                        "resource": lm.MCP_RESOURCE,
                        "token_endpoint": f"{lm.MCP_ORIGIN}/oauth/token",
                        "client_id": "c1",
                        "access_token": "old-access",
                        "refresh_token": "old-refresh",
                        "expires_at": 100,
                    }
                ),
                encoding="utf-8",
            )
            lock_path = f"{tok_path}.lock"
            holder = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
            fcntl.flock(holder, fcntl.LOCK_EX)
            try:
                now = {"v": 0.0}
                sleeps: list[float] = []

                def clock() -> float:
                    return now["v"]

                def sleep_fn(dt: float) -> None:
                    sleeps.append(dt)
                    now["v"] += dt

                lock_fds: list[int] = []

                def recording_open(path, flags, *args, **kwargs):
                    fd = open_mock._mock_wraps(path, flags, *args, **kwargs)
                    if path == lock_path:
                        lock_fds.append(fd)
                    return fd

                lock_fds.clear()
                with mock.patch("os.open", wraps=os.open) as open_mock:
                    open_mock.side_effect = recording_open
                    with self.assertRaises(lm.ClientError) as ctx:
                        with lm._token_lock(str(tok_path), deadline=0.12, clock=clock, sleep_fn=sleep_fn):
                            raise AssertionError("lock should not be acquired")
                self.assertEqual(ctx.exception.code, lm.EXIT_UNAVAILABLE)
                self.assertEqual(ctx.exception.message, "total pagination timeout exceeded")
                self.assertNotEqual(ctx.exception.code, lm.EXIT_ERROR)
                self.assertLess(sum(sleeps), 1.0)
                self.assertTrue(sleeps)
                self.assertEqual(len(lock_fds), 1)
                with self.assertRaises(OSError) as closed:
                    os.fstat(lock_fds[0])
                self.assertEqual(closed.exception.errno, errno.EBADF)

                mgr = lm.OAuthTokenManager.from_file(
                    str(tok_path),
                    oauth_transport=lambda *a, **k: (_ for _ in ()).throw(AssertionError("transport must not run")),
                    wall_clock=lambda: 1000.0,
                )
                lock_fds.clear()
                t0 = time.monotonic()
                with mock.patch("os.open", wraps=os.open) as open_mock:
                    open_mock.side_effect = recording_open
                    with self.assertRaises(lm.ClientError) as ctx2:
                        mgr.refresh(deadline=time.monotonic() + 0.2)
                elapsed = time.monotonic() - t0
                self.assertEqual(ctx2.exception.code, lm.EXIT_UNAVAILABLE)
                self.assertEqual(ctx2.exception.message, "total pagination timeout exceeded")
                self.assertNotEqual(ctx2.exception.code, lm.EXIT_ERROR)
                self.assertLess(elapsed, 2.0)
                self.assertEqual(len(lock_fds), 1)
                with self.assertRaises(OSError) as closed_refresh:
                    os.fstat(lock_fds[0])
                self.assertEqual(closed_refresh.exception.errno, errno.EBADF)
            finally:
                fcntl.flock(holder, fcntl.LOCK_UN)
                os.close(holder)

    def test_https_oauth_request_bounds_slow_stream_and_keeps_complete_body(self) -> None:
        # T-004: trickling reads shrink the socket timeout and abort; a Content-Length
        # body that finishes on the chunk which crosses the deadline is returned intact.
        now = [0.0]
        timeouts_set: list[float] = []

        def fake_clock() -> float:
            return now[0]

        def slow_read1(_n: int) -> bytes:
            now[0] += 0.4
            return b"x"

        fake_sock = mock.Mock()
        fake_sock.settimeout.side_effect = lambda t: timeouts_set.append(round(t, 3))
        fake_resp = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp.read1.side_effect = slow_read1
        fake_resp.length = 100
        fake_resp.fp = None
        fake_resp.isclosed.return_value = False
        fake_resp.getheader.return_value = "application/json"
        fake_conn = mock.Mock()
        fake_conn.sock = fake_sock
        fake_conn.getresponse.return_value = fake_resp

        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn):
            with self.assertRaises(lm.ClientError) as ctx:
                lm.https_oauth_request("GET", f"{lm.MCP_ORIGIN}/oauth/token", timeout=1.0, clock=fake_clock)
        self.assertEqual(ctx.exception.code, lm.EXIT_UNAVAILABLE)
        self.assertEqual(ctx.exception.message, "OAuth request timeout exceeded")
        self.assertGreaterEqual(len(timeouts_set), 3)
        self.assertTrue(all(a >= b for a, b in zip(timeouts_set, timeouts_set[1:])), timeouts_set)
        self.assertLess(timeouts_set[-1], timeouts_set[0])
        fake_resp.close.assert_called_once()
        fake_conn.close.assert_called_once()

        now[0] = 0.0
        body = b'{"access_token":"rotated-access","refresh_token":"rotated-refresh"}'

        def completing_read(_n: int) -> bytes:
            now[0] = 50.0
            fake_resp2.length = 0
            return body

        fake_resp2 = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp2.read1.side_effect = completing_read
        fake_resp2.length = len(body)
        fake_resp2.fp = None
        fake_resp2.isclosed.return_value = False
        fake_resp2.getheader.return_value = "application/json"
        fake_conn2 = mock.Mock()
        fake_conn2.sock = mock.Mock()
        fake_conn2.getresponse.return_value = fake_resp2
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn2):
            got = lm.https_oauth_request("POST", f"{lm.MCP_ORIGIN}/oauth/token", b"grant", timeout=1.0, clock=fake_clock)
        self.assertEqual(got.status, 200)
        self.assertEqual(got.body, body)
        fake_resp2.close.assert_called_once()
        fake_conn2.close.assert_called_once()

        # Case A: completed chunked body (length stays None). The chunk that crosses
        # the deadline is kept; the following zero-length read ends the body.
        now[0] = 0.0
        chunked_reads = {"n": 0}

        def chunked_complete(_n: int) -> bytes:
            chunked_reads["n"] += 1
            if chunked_reads["n"] == 1:
                now[0] = 50.0
                return body
            return b""

        fake_resp_chunked = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp_chunked.read1.side_effect = chunked_complete
        fake_resp_chunked.length = None
        fake_resp_chunked.chunked = True
        fake_resp_chunked.isclosed.return_value = False
        fake_resp_chunked.fp = None
        fake_resp_chunked.getheader.return_value = "application/json"
        fake_conn_chunked = mock.Mock()
        fake_conn_chunked.sock = mock.Mock()
        fake_conn_chunked.getresponse.return_value = fake_resp_chunked
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn_chunked):
            got_chunked = lm.https_oauth_request(
                "POST", f"{lm.MCP_ORIGIN}/oauth/token", b"grant", timeout=1.0, clock=fake_clock
            )
        self.assertEqual(got_chunked, lm.HttpResponse(200, "application/json", body))
        self.assertEqual(chunked_reads["n"], 2)
        fake_resp_chunked.close.assert_called_once()
        fake_conn_chunked.close.assert_called_once()

        # Case B: incomplete chunked response. Extra bytes after the deadline are not a body.
        now[0] = 0.0
        partial_reads = {"n": 0}

        def chunked_partial(_n: int) -> bytes:
            partial_reads["n"] += 1
            if partial_reads["n"] == 1:
                now[0] = 50.0
                return b'{"access_token":'
            return b'"more"'

        fake_resp_partial = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp_partial.read1.side_effect = chunked_partial
        fake_resp_partial.length = None
        fake_resp_partial.chunked = True
        fake_resp_partial.isclosed.return_value = False
        fake_resp_partial.fp = None
        fake_resp_partial.getheader.return_value = "application/json"
        fake_conn_partial = mock.Mock()
        fake_conn_partial.sock = mock.Mock()
        fake_conn_partial.getresponse.return_value = fake_resp_partial
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn_partial):
            with self.assertRaises(lm.ClientError) as ctx_partial:
                lm.https_oauth_request("POST", f"{lm.MCP_ORIGIN}/oauth/token", b"grant", timeout=1.0, clock=fake_clock)
        self.assertEqual(ctx_partial.exception.code, lm.EXIT_UNAVAILABLE)
        self.assertEqual(ctx_partial.exception.message, "OAuth request timeout exceeded")
        self.assertEqual(partial_reads["n"], 2)
        fake_resp_partial.close.assert_called_once()
        fake_conn_partial.close.assert_called_once()

        # Case B (timeout on the short tail read) also surfaces the same OAuth deadline error.
        now[0] = 0.0

        def chunked_timeout(_n: int) -> bytes:
            if chunked_timeout.calls == 0:
                chunked_timeout.calls += 1
                now[0] = 50.0
                return b'{"access_token":'
            raise socket.timeout("timed out")

        chunked_timeout.calls = 0
        fake_resp_timeout = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp_timeout.read1.side_effect = chunked_timeout
        fake_resp_timeout.length = None
        fake_resp_timeout.chunked = True
        fake_resp_timeout.isclosed.return_value = False
        fake_resp_timeout.fp = None
        fake_resp_timeout.getheader.return_value = "application/json"
        fake_conn_timeout = mock.Mock()
        fake_conn_timeout.sock = mock.Mock()
        fake_conn_timeout.getresponse.return_value = fake_resp_timeout
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn_timeout):
            with self.assertRaises(lm.ClientError) as ctx_timeout:
                lm.https_oauth_request("POST", f"{lm.MCP_ORIGIN}/oauth/token", b"grant", timeout=1.0, clock=fake_clock)
        self.assertEqual(ctx_timeout.exception.code, lm.EXIT_UNAVAILABLE)
        self.assertEqual(ctx_timeout.exception.message, "OAuth request timeout exceeded")
        fake_resp_timeout.close.assert_called_once()
        fake_conn_timeout.close.assert_called_once()

        # isclosed() with unread Content-Length bytes is not a complete body.
        now[0] = 0.0
        truncated = b'{"access_token":"truncated"'

        def closed_incomplete(_n: int) -> bytes:
            now[0] = 50.0
            return truncated

        fake_resp_closed = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp_closed.read1.side_effect = closed_incomplete
        fake_resp_closed.length = 50
        fake_resp_closed.chunked = False
        fake_resp_closed.isclosed.return_value = True
        fake_resp_closed.fp = None
        fake_resp_closed.getheader.return_value = "application/json"
        fake_conn_closed = mock.Mock()
        fake_conn_closed.sock = mock.Mock()
        fake_conn_closed.getresponse.return_value = fake_resp_closed
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn_closed):
            with self.assertRaises(lm.ClientError) as ctx_closed:
                lm.https_oauth_request("POST", f"{lm.MCP_ORIGIN}/oauth/token", b"grant", timeout=1.0, clock=fake_clock)
        self.assertEqual(ctx_closed.exception.code, lm.EXIT_UNAVAILABLE)
        self.assertEqual(ctx_closed.exception.message, "OAuth request timeout exceeded")
        fake_resp_closed.close.assert_called_once()
        fake_conn_closed.close.assert_called_once()

    def test_https_post_mcp_headers_tls_and_bounds(self) -> None:
        fake_resp = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp.read1.side_effect = [b'{"jsonrpc":"2.0","id":1,"result":{}}', b""]
        fake_resp.getheader.return_value = "application/json"
        fake_conn = mock.Mock()
        fake_conn.getresponse.return_value = fake_resp
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn) as conn_cls:
            r = lm.https_post_mcp(b"{}", FAKE_KEY, 10.0)
        self.assertEqual(r.status, 200)
        self.assertEqual(conn_cls.call_args.args[:2], ("arikratt.ee", 443))
        self.assertEqual(conn_cls.call_args.kwargs["context"].minimum_version, ssl.TLSVersion.TLSv1_2)
        headers = fake_conn.request.call_args.kwargs["headers"]
        self.assertEqual(headers["MCP-Protocol-Version"], "2026-07-28")
        self.assertEqual(headers["Mcp-Method"], "tools/call")
        self.assertEqual(headers["Mcp-Name"], "legal_evidence")
        self.assertEqual(headers["Authorization"], f"Bearer {FAKE_KEY}")
        fake_resp.close.assert_called_once()
        fake_conn.close.assert_called_once()

        # Oversized request rejected before opening connection
        with self.assertRaises(lm.ClientError) as ctx:
            lm.https_post_mcp(b"x" * (lm.MAX_REQUEST_BYTES + 1), FAKE_KEY, 10.0)
        self.assertEqual(ctx.exception.code, lm.EXIT_USAGE)

    def test_call_tool_sends_meta_and_enforces_limits(self) -> None:
        payload = _env_fields(status="available", items=[], total=0, next_offset=None)
        t = FakeTransport([_json_resp(payload)])
        client = lm.LawyerMcpClient(FAKE_KEY, transport=t)
        client.call_tool({"action": "search", "query": "seadus", "limit": 25})
        req = t.calls[0]["req"]
        self.assertEqual(req["method"], "tools/call")
        self.assertEqual(req["params"]["name"], "legal_evidence")
        self.assertEqual(req["params"]["_meta"], EXPECTED_META)

        # Wire limit > 25 refused
        with self.assertRaises(lm.ClientError) as ctx:
            client.call_tool({"action": "search", "query": "seadus", "limit": 26})
        self.assertEqual(ctx.exception.code, lm.EXIT_USAGE)

        # Oversized request body refused
        with self.assertRaises(lm.ClientError) as ctx:
            client.call_tool({"action": "search", "query": "ä" * 5000})
        self.assertEqual(ctx.exception.code, lm.EXIT_USAGE)

    def test_transport_errors_redact_secret_and_enforce_size_limit(self) -> None:
        fake_resp = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp.read1.return_value = b"x" * lm.READ_CHUNK_BYTES
        fake_conn = mock.Mock()
        fake_conn.getresponse.return_value = fake_resp
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn):
            with self.assertRaises(lm.ClientError) as ctx:
                lm.https_post_mcp(b"{}", FAKE_KEY, 10.0)
            self.assertEqual(ctx.exception.code, lm.EXIT_ERROR)

        # decode_mcp_response also enforces MAX_RESPONSE_BYTES
        with self.assertRaises(lm.ClientError) as ctx:
            lm.decode_mcp_response(lm.HttpResponse(200, "application/json", b"x" * (lm.MAX_RESPONSE_BYTES + 1)), 1, FAKE_KEY)
        self.assertEqual(ctx.exception.code, lm.EXIT_ERROR)

        fake_conn.request.side_effect = OSError(f"boom Bearer {FAKE_KEY}")
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn):
            with self.assertRaises(lm.ClientError) as ctx:
                lm.https_post_mcp(b"{}", FAKE_KEY, 10.0)
            self.assertEqual(ctx.exception.code, lm.EXIT_UNAVAILABLE)
            self.assertNotIn(FAKE_KEY, ctx.exception.message)

    def test_https_post_mcp_enforces_deadline_on_slow_stream(self) -> None:
        # Deterministic fake clock: trickling chunks exhaust the 1.0s budget and shrink socket timeout
        now = [0.0]
        timeouts_set: list[float] = []

        def fake_clock() -> float:
            return now[0]

        def slow_read1(_n: int) -> bytes:
            now[0] += 0.4
            return b"x"

        fake_sock = mock.Mock()
        fake_sock.settimeout.side_effect = lambda t: timeouts_set.append(round(t, 3))
        fake_resp = mock.Mock(spec=http.client.HTTPResponse, status=200)
        fake_resp.read1.side_effect = slow_read1
        fake_resp.fp = None
        fake_conn = mock.Mock()
        fake_conn.sock = fake_sock
        fake_conn.getresponse.return_value = fake_resp

        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn):
            with self.assertRaises(lm.ClientError) as ctx:
                lm.https_post_mcp(b"{}", FAKE_KEY, 1.0, clock=fake_clock)
        self.assertEqual(ctx.exception.code, lm.EXIT_UNAVAILABLE)
        self.assertIn("timeout", ctx.exception.message.lower())
        self.assertGreaterEqual(len(timeouts_set), 3)
        self.assertTrue(all(a >= b for a, b in zip(timeouts_set, timeouts_set[1:])), timeouts_set)
        self.assertLess(timeouts_set[-1], timeouts_set[0])
        fake_resp.close.assert_called_once()
        fake_conn.close.assert_called_once()

        # Deadline expiring during request send aborts before getresponse and closes conn
        now[0] = 0.0
        fake_conn2 = mock.Mock()
        fake_conn2.sock = mock.Mock()
        fake_conn2.request.side_effect = lambda *a, **kw: now.__setitem__(0, 2.0)
        with mock.patch("http.client.HTTPSConnection", return_value=fake_conn2):
            with self.assertRaises(lm.ClientError) as ctx2:
                lm.https_post_mcp(b"{}", FAKE_KEY, 1.0, clock=fake_clock)
        self.assertEqual(ctx2.exception.code, lm.EXIT_UNAVAILABLE)
        fake_conn2.getresponse.assert_not_called()
        fake_conn2.close.assert_called_once()

        # Real socketpair + HTTPResponse: steady trickle past deadline aborts promptly instead of stalling
        client_sock, server_sock = socket.socketpair()
        stop_evt = threading.Event()

        def trickle_server() -> None:
            try:
                server_sock.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 1000\r\n\r\n")
                for _ in range(1000):
                    if stop_evt.is_set():
                        break
                    server_sock.sendall(b"a")
                    stop_evt.wait(0.03)
            except OSError:
                pass
            finally:
                server_sock.close()

        t = threading.Thread(target=trickle_server, daemon=True)
        t.start()
        try:
            real_resp = http.client.HTTPResponse(client_sock)

            def _getresp() -> http.client.HTTPResponse:
                real_resp.begin()
                return real_resp

            fake_conn3 = mock.Mock()
            fake_conn3.sock = client_sock
            fake_conn3.getresponse.side_effect = _getresp
            fake_conn3.close.side_effect = client_sock.close

            t0 = time.monotonic()
            with mock.patch("http.client.HTTPSConnection", return_value=fake_conn3):
                with self.assertRaises(lm.ClientError) as ctx3:
                    lm.https_post_mcp(b"{}", FAKE_KEY, 0.15)
            elapsed = time.monotonic() - t0
            self.assertEqual(ctx3.exception.code, lm.EXIT_UNAVAILABLE)
            self.assertLess(elapsed, 1.0)
            fake_conn3.close.assert_called_once()
        finally:
            stop_evt.set()
            client_sock.close()
            t.join(timeout=1.0)

    def test_http_status_sse_text_content_and_errors(self) -> None:
        for status, code in ((302, lm.EXIT_ERROR), (401, lm.EXIT_AUTH), (403, lm.EXIT_AUTH), (429, lm.EXIT_UNAVAILABLE), (404, lm.EXIT_NOT_FOUND), (503, lm.EXIT_UNAVAILABLE)):
            with self.assertRaises(lm.ClientError) as ctx:
                lm.decode_mcp_response(lm.HttpResponse(status, "application/json", b"{}"), 1, FAKE_KEY)
            self.assertEqual(ctx.exception.code, code)
            if status == 429:
                self.assertIn("rate limited", ctx.exception.message)

        payload = _env_fields(status="available", items=[{"id": 1, "rt_id": "100", "title": "Act"}], total=1, next_offset=None)
        self.assertEqual(lm.decode_mcp_response(_sse_resp(payload), 1, FAKE_KEY), payload)
        self.assertEqual(lm.decode_mcp_response(_json_resp(payload, as_text=True), 1, FAKE_KEY), payload)

        for resp in (
            _json_resp(payload, is_error=True),
            _json_resp(payload, rpc_id=99),
            lm.HttpResponse(200, "application/json", json.dumps({"jsonrpc": "2.0", "id": 1, "error": {"code": -32000, "message": "err"}}).encode()),
            _json_resp(_env_fields(status="available", leak=FAKE_KEY)),
        ):
            with self.assertRaises(lm.ClientError) as ctx:
                lm.decode_mcp_response(resp, 1, FAKE_KEY)
            self.assertEqual(ctx.exception.code, lm.EXIT_ERROR)


class TestActionsAndPagination(unittest.TestCase):
    def test_self_test_and_basic_actions_preserve_native_wire_json(self) -> None:
        t = FakeTransport([_json_resp(_env_fields(status="available", items=[], total=0, next_offset=None))])
        rc, out, err = _run(["--self-test"], transport=t)
        self.assertEqual((rc, out, err), (0, '{"ok":true}\n', ""))
        self.assertEqual(t.calls[0]["req"]["params"]["_meta"], EXPECTED_META)
        self.assertEqual(t.calls[0]["req"]["params"]["arguments"], {"action": "search", "query": "seadus", "offset": 0, "limit": 1})

        # self-test fails on unavailable
        rc, out, _ = _run(["--self-test"], transport=FakeTransport([_json_resp(_env_fields(status="unavailable"))]))
        self.assertEqual((rc, out), (lm.EXIT_UNAVAILABLE, ""))

        # act preserves real wire fields verbatim without synthesizing extra fields
        act_payload = _env_fields(status="available", act={"id": 42, "rt_id": "1045568", "title": "Seadus", "act_type": "seadus"}, next_offset=None)
        t_act = FakeTransport([_json_resp(act_payload)])
        rc, out, _ = _run(["act", "act_id=42"], transport=t_act)
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), act_payload)
        self.assertEqual(t_act.calls[0]["req"]["params"]["_meta"], EXPECTED_META)

        # eu_search optional language omitted vs passed, and strict next_offset check
        eu_search_payload = _env_fields(status="available", items=[{"celex": "32016R0679", "title": "GDPR", "language": "ET"}], total=2, next_offset=1)
        t_eus = FakeTransport([_json_resp(eu_search_payload)])
        rc, out, _ = _run(["eu_search", "query=GDPR", "language=et", "limit=1"], transport=t_eus)
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), eu_search_payload)
        self.assertEqual(t_eus.calls[0]["req"]["params"]["arguments"], {"action": "eu_search", "query": "GDPR", "language": "ET", "limit": 1})

        t_eus_nolang = FakeTransport([_json_resp(_env_fields(status="available", items=[], total=0, next_offset=None))])
        rc, _, _ = _run(["eu_search", "query=GDPR"], transport=t_eus_nolang)
        self.assertEqual(rc, 0)
        self.assertNotIn("language", t_eus_nolang.calls[0]["req"]["params"]["arguments"])

        # search/eu_search reject skipping next_offset != offset + len(items) or short page with null next_offset
        bad_search = _env_fields(status="available", items=[{"id": 1, "rt_id": "100", "title": "A"}], total=5, next_offset=3)
        self.assertEqual(_run(["search", "query=seadus"], transport=FakeTransport([_json_resp(bad_search)]))[0], lm.EXIT_ERROR)
        short_search = _env_fields(status="available", items=[{"id": 1, "rt_id": "100", "title": "A"}], total=5, next_offset=None)
        self.assertEqual(_run(["search", "query=seadus"], transport=FakeTransport([_json_resp(short_search)]))[0], lm.EXIT_ERROR)
        short_eu_search = _env_fields(status="available", items=[{"celex": "32016R0679", "title": "GDPR"}], total=5, next_offset=None)
        self.assertEqual(_run(["eu_search", "query=GDPR"], transport=FakeTransport([_json_resp(short_eu_search)]))[0], lm.EXIT_ERROR)

        # eu_citation preserves real estonia_evidence shape including unknown status verbatim
        eu_payload = _env_fields(
            status="withheld",
            celex="32016R0679",
            article="6",
            language="EN",
            text_withheld=True,
            verified=False,
            locator="https://eur-lex.europa.eu/eli/reg/2016/679/oj",
            estonia_evidence=_eu_estonia_evidence(dataset_measure_status="unknown"),
            next_offset=None,
        )
        rc, out, _ = _run(["eu_citation", "celex=32016R0679", "article=6"], transport=FakeTransport([_json_resp(eu_payload)]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), eu_payload)

        eu_unknown = {**eu_payload, "status": "unknown"}
        rc, out, _ = _run(["eu_citation", "celex=32016R0679", "article=6"], transport=FakeTransport([_json_resp(eu_unknown)]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), eu_unknown)

        # eu_citation forwards optional offset and preserves valid next_offset; rejects invalid next_offset
        eu_paged = {**eu_payload, "next_offset": 20}
        t_eup = FakeTransport([_json_resp(eu_paged)])
        rc, out, _ = _run(["eu_citation", "celex=32016R0679", "article=6", "offset=10"], transport=t_eup)
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), eu_paged)
        self.assertEqual(t_eup.calls[0]["req"]["params"]["arguments"], {"action": "eu_citation", "celex": "32016R0679", "article": "6", "language": "EN", "offset": 10})

        bad_eu_paged = {**eu_payload, "next_offset": 10}
        self.assertEqual(_run(["eu_citation", "celex=32016R0679", "article=6", "offset=10"], transport=FakeTransport([_json_resp(bad_eu_paged)]))[0], lm.EXIT_ERROR)

        # impact unknown status preserved; not_found, unavailable, ambiguous mapped to exit codes
        imp_unknown = _env_fields(status="unknown", change_id=7, affected_acts=[], next_offset=None)
        rc, out, _ = _run(["impact", "change_id=7"], transport=FakeTransport([_json_resp(imp_unknown)]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), imp_unknown)

        for st, code in (("not_found", lm.EXIT_NOT_FOUND), ("unavailable", lm.EXIT_UNAVAILABLE), ("ambiguous", lm.EXIT_UNVERIFIED)):
            rc, out, _ = _run(["impact", "change_id=7"], transport=FakeTransport([_json_resp(_env_fields(status=st))]))
            self.assertEqual((rc, out), (code, ""))

    def test_citation_multipage_reassembly_lifecycle_and_unknown(self) -> None:
        p1_text, p2_text = "§ 1¹ Õigus ", "ja kohustus."
        total_len = len(p1_text + p2_text)
        base = _env_fields(
            status="valid", in_force=True, act_id=30087, rt_id="1045568", paragraph="1^1",
            redaction_id="red-1", valid_from="2026-01-01", valid_to=None,
            url="https://www.riigiteataja.ee/akt/1045568", text_length=total_len,
        )
        t = FakeTransport([
            _json_resp({**base, "text": p1_text, "text_offset": 0, "truncated": True, "next_offset": len(p1_text)}, rpc_id=1),
            _json_resp({**base, "text": p2_text, "text_offset": len(p1_text), "truncated": False, "next_offset": None}, rpc_id=2),
        ])
        rc, out, _ = _run(["citation", "act_id=30087", "paragraph=1¹"], transport=t)
        self.assertEqual(rc, 0)
        got = json.loads(out)
        self.assertEqual(got["text"], p1_text + p2_text)
        self.assertEqual(got["paragraph"], "1^1")
        self.assertIs(got["truncated"], False)
        self.assertIsNone(got["next_offset"])
        self.assertEqual([c["req"]["params"]["_meta"] for c in t.calls], [EXPECTED_META, EXPECTED_META])

        # Repealed citation is preserved distinctly without conflating with valid or not_found
        rep = {**base, "status": "repealed", "in_force": False, "text": "Kehtetu", "text_length": 7, "next_offset": None}
        rc, out, _ = _run(["citation", "act_id=30087", "paragraph=1¹"], transport=FakeTransport([_json_resp(rep)]))
        self.assertEqual((rc, json.loads(out)), (0, rep))

        # Non-current lifecycle statuses with withheld null text preserved verbatim as metadata only
        for st, text_st in (
            ("future", "withheld_noncurrent"),
            ("superseded", "withheld_noncurrent"),
            ("expired", "withheld_expired"),
            ("repealed", "withheld_expired"),
        ):
            with self.subTest(status=st, text_status=text_st):
                meta = _env_fields(
                    status=st, in_force=False, act_id=30087, rt_id="1045568", paragraph="1^1",
                    redaction_id="red-2", valid_from="2027-01-01", valid_to=None,
                    text_status=text_st, text=None, url="https://www.riigiteataja.ee/akt/1045568", next_offset=None,
                )
                rc, out, _ = _run(["citation", "act_id=30087", "paragraph=1¹"], transport=FakeTransport([_json_resp(meta)]))
                self.assertEqual(rc, 0)
                parsed = json.loads(out)
                self.assertEqual(parsed, meta)
                self.assertIsNone(parsed["text"])

        # Unknown citation status preserved verbatim without synthesizing fields
        unk = _env_fields(
            status="unknown", in_force=None, act_id=30087, rt_id="1045568", paragraph="1^1",
            text=None, url="https://www.riigiteataja.ee/akt/1045568", next_offset=None,
        )
        rc, out, _ = _run(["citation", "act_id=30087", "paragraph=1¹"], transport=FakeTransport([_json_resp(unk)]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), unk)

    def test_citation_coordinates_superscript_normalization_and_mismatches(self) -> None:
        base = _env_fields(status="valid", in_force=True, act_id=10, rt_id="rt1", text="Tekst.", text_length=6, next_offset=None)

        # Server normalizing superscript 1¹ -> 1^1, 2² -> 2^2, 3¹ -> 3^1 is accepted
        ok_resp = {**base, "paragraph": "1^1", "section": "2^2", "point": "3^1"}
        rc, out, _ = _run(["citation", "act_id=10", "paragraph=1¹", "section=2²", "point=3¹"], transport=FakeTransport([_json_resp(ok_resp)]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), ok_resp)

        # Inferred section permitted when point is requested with no section param
        inferred_resp = {**base, "act_id": 101, "paragraph": "3^1", "section": "1", "point": "2"}
        rc, out, _ = _run(["citation", "act_id=101", "paragraph=3¹", "point=2"], transport=FakeTransport([_json_resp(inferred_resp)]))
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out), inferred_resp)

        # Ambiguity still fails for point-without-section
        for amb in (
            {**inferred_resp, "status": "ambiguous"},
            {**inferred_resp, "ambiguous": True},
            {**inferred_resp, "matches": [{"section": "1"}, {"section": "2"}]},
            {**inferred_resp, "match_count": 2},
        ):
            with self.subTest(amb=amb):
                self.assertEqual(_run(["citation", "act_id=101", "paragraph=3¹", "point=2"], transport=FakeTransport([_json_resp(amb)]))[0], lm.EXIT_UNVERIFIED)

        # Compound number 11 must NOT match 1¹ (or 1^1), and mismatched section/point are refused
        mismatch_cases = [
            (["citation", "act_id=10", "paragraph=1¹"], {**base, "paragraph": "11"}),
            (["citation", "act_id=10", "paragraph=1^1"], {**base, "paragraph": "11"}),
            (["citation", "act_id=10", "paragraph=11"], {**base, "paragraph": "1¹"}),
            (["citation", "act_id=10", "paragraph=11"], {**base, "paragraph": "1^1"}),
            (["citation", "act_id=10", "paragraph=1", "section=2¹"], {**base, "paragraph": "1", "section": "21"}),
            (["citation", "act_id=10", "paragraph=1", "section=2"], {**base, "paragraph": "1", "section": "3"}),
            (["citation", "act_id=10", "paragraph=1", "section=2"], {**base, "paragraph": "1", "section": ""}),
            (["citation", "act_id=10", "paragraph=1", "section=2", "point=3¹"], {**base, "paragraph": "1", "section": "2", "point": "31"}),
            (["citation", "act_id=10", "paragraph=1", "section=2", "point=3"], {**base, "paragraph": "1", "section": "2", "point": "4"}),
            (["citation", "act_id=101", "paragraph=3¹", "point=2"], {**base, "act_id": 101, "paragraph": "3^1", "section": "1", "point": "3"}),
            (["citation", "act_id=101", "paragraph=3¹", "section=2", "point=2"], {**base, "act_id": 101, "paragraph": "3^1", "section": "1", "point": "2"}),
            (["citation", "act_id=10", "paragraph=1"], {**base, "paragraph": "1", "section": "2"}),
            (["citation", "act_id=10", "paragraph=1"], {**base, "paragraph": "1", "point": "1"}),
            # Missing or null act_id or requested coordinates must not pass unbound
            (["citation", "act_id=10", "paragraph=1"], {k: v for k, v in {**base, "paragraph": "1"}.items() if k != "act_id"}),
            (["citation", "act_id=10", "paragraph=1"], {**base, "act_id": None, "paragraph": "1"}),
            (["citation", "act_id=10", "paragraph=1"], {**base}),
            (["citation", "act_id=10", "paragraph=1"], {**base, "paragraph": None}),
            (["citation", "act_id=10", "paragraph=1", "section=2"], {**base, "paragraph": "1"}),
            (["citation", "act_id=10", "paragraph=1", "section=2"], {**base, "paragraph": "1", "section": None}),
            (["citation", "act_id=10", "paragraph=1", "section=2", "point=3"], {**base, "paragraph": "1", "section": "2"}),
            (["citation", "act_id=10", "paragraph=1", "section=2", "point=3"], {**base, "paragraph": "1", "section": "2", "point": None}),
        ]
        for argv, resp in mismatch_cases:
            with self.subTest(argv=argv, resp=resp):
                self.assertEqual(_run(argv, transport=FakeTransport([_json_resp(resp)]))[0], lm.EXIT_ERROR)

    def test_citation_rejects_drift_truncation_oversized_withheld_and_ambiguous(self) -> None:
        base = _env_fields(
            status="valid", in_force=True, act_id=10, rt_id="rt1", paragraph="1",
            redaction_id="r1", valid_from="2026-01-01", valid_to=None,
        )
        # Snapshot, redaction_id, valid_from, and valid_to drift on page 2
        for drift in (
            {"snapshot_id": "snap-OTHER"},
            {"redaction_id": "r2"},
            {"valid_from": "2026-02-01"},
            {"valid_to": "2026-12-31"},
        ):
            with self.subTest(drift=drift):
                t = FakeTransport([
                    _json_resp({**base, "text": "abc", "text_offset": 0, "text_length": 6, "truncated": True, "next_offset": 3}, rpc_id=1),
                    _json_resp({**base, **drift, "text": "def", "text_offset": 3, "text_length": 6, "truncated": False, "next_offset": None}, rpc_id=2),
                ])
                self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=t)[0], lm.EXIT_ERROR)

        # Inferred section drifting mid-pagination is rejected
        t = FakeTransport([
            _json_resp({**base, "act_id": 101, "paragraph": "3^1", "section": "1", "point": "2", "text": "abc", "text_offset": 0, "text_length": 6, "truncated": True, "next_offset": 3}, rpc_id=1),
            _json_resp({**base, "act_id": 101, "paragraph": "3^1", "section": "2", "point": "2", "text": "def", "text_offset": 3, "text_length": 6, "truncated": False, "next_offset": None}, rpc_id=2),
        ])
        self.assertEqual(_run(["citation", "act_id=101", "paragraph=3¹", "point=2"], transport=t)[0], lm.EXIT_ERROR)

        # Truncated text_length mismatch or final page still marked truncated=True
        t = FakeTransport([_json_resp({**base, "text": "abc", "text_offset": 0, "text_length": 10, "next_offset": None})])
        self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=t)[0], lm.EXIT_ERROR)
        t = FakeTransport([_json_resp({**base, "text": "abc", "text_offset": 0, "text_length": 3, "truncated": True, "next_offset": None})])
        self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=t)[0], lm.EXIT_ERROR)
        t = FakeTransport([
            _json_resp({**base, "text": "abc", "text_offset": 0, "text_length": 6, "truncated": True, "next_offset": 3}, rpc_id=1),
            _json_resp({**base, "text": "def", "text_offset": 3, "text_length": 6, "truncated": True, "next_offset": None}, rpc_id=2),
        ])
        self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=t)[0], lm.EXIT_ERROR)

        # Reassembled citation exceeding MAX_CITATION_BYTES rejected
        with mock.patch.object(lm, "MAX_CITATION_BYTES", 5):
            t = FakeTransport([_json_resp({**base, "text": "123456", "text_offset": 0, "text_length": 6, "next_offset": None})])
            self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=t)[0], lm.EXIT_ERROR)

        # Withheld, ambiguous, valid-without-text, and contradictory noncurrent-withheld payloads
        for bad in (
            {**base, "status": "withheld"},
            {**base, "text_withheld": True},
            {**base, "matches": [{}, {}]},
            {**base, "text": None, "next_offset": None},
            {**base, "text_status": "withheld_noncurrent", "text": None, "next_offset": None},
            {**base, "text_status": "withheld_noncurrent", "text": "fake", "next_offset": None},
            {**base, "status": "future", "in_force": True, "text_status": "withheld_noncurrent", "text": None, "next_offset": None},
            {**base, "status": "future", "in_force": False, "text_status": "withheld_noncurrent", "text": "fake", "next_offset": None},
            {**base, "status": "future", "in_force": False, "text": None, "next_offset": None},
        ):
            with self.subTest(bad=bad):
                self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=FakeTransport([_json_resp(bad)]))[0], lm.EXIT_UNVERIFIED)

        # Noncurrent withheld with non-null next_offset cannot paginate missing text
        bad_pag = {**base, "status": "future", "in_force": False, "text_status": "withheld_noncurrent", "text": None, "next_offset": 10}
        self.assertEqual(_run(["citation", "act_id=10", "paragraph=1"], transport=FakeTransport([_json_resp(bad_pag)]))[0], lm.EXIT_ERROR)

        # DEV live MCP contract: status=unavailable + text_status=provision_withheld exits EXIT_UNVERIFIED (6), not EXIT_UNAVAILABLE (3)
        prov_withheld = _env_fields(
            status="unavailable", in_force=True, act_id=10, rt_id="rt1", paragraph="1",
            text_status="provision_withheld", text=None, next_offset=None,
        )
        rc, out, err = _run(["citation", "act_id=10", "paragraph=1"], transport=FakeTransport([_json_resp(prov_withheld)]))
        self.assertEqual(rc, lm.EXIT_UNVERIFIED)
        self.assertEqual(out, "")
        self.assertIn("provision_withheld", err)
        self.assertNotIn("service unavailable", err)

    def test_changes_aggregates_in_25_item_pages_and_enforces_strict_contract(self) -> None:
        def _mk_items(start: int, count: int) -> list[dict[str, Any]]:
            return [
                {"id": i, "rt_id": f"r{i}", "change_type": "amended", "act_title": f"Act {i}", "detected_at": "2026-07-01T00:00:00Z", "domains": ["tax"]}
                for i in range(start, start + count)
            ]

        p1, p2, p3 = _mk_items(1, 25), _mk_items(26, 25), _mk_items(51, 10)
        t = FakeTransport([
            _json_resp(_env_fields(status="available", items=p1, total=80, next_offset=25), rpc_id=1),
            _json_resp(_env_fields(status="available", items=p2, total=80, next_offset=50), rpc_id=2),
            _json_resp(_env_fields(status="available", items=p3, total=80, next_offset=60), rpc_id=3),
        ])
        rc, out, _ = _run(["changes", "since=2026-07-01T00:00:00Z", "limit=60"], transport=t)
        self.assertEqual(rc, 0)
        got = json.loads(out)
        self.assertEqual(len(got["items"]), 60)
        self.assertEqual(got["items"], p1 + p2 + p3)
        self.assertEqual(got["next_offset"], 60)
        self.assertEqual(got["snapshot_id"], "snap-2026-07-01")
        self.assertEqual(got["as_of"], "2026-07-01T10:00:00Z")
        self.assertEqual(
            [(c["req"]["params"]["arguments"]["offset"], c["req"]["params"]["arguments"]["limit"]) for c in t.calls],
            [(0, 25), (25, 25), (50, 10)],
        )
        for call in t.calls:
            self.assertEqual(call["req"]["params"]["_meta"], EXPECTED_META)
            self.assertLessEqual(call["req"]["params"]["arguments"]["limit"], 25)

        # Rejects skipping next_offset != offset + len(items)
        c1 = _mk_items(1, 1)[0]
        for bad_payload in (
            _env_fields(status="available", items=[c1], total=5, next_offset=2),
            _env_fields(status="available", items=[], total=5, next_offset=1),
            _env_fields(status="available", items=[c1], total=5, next_offset=None),
            _env_fields(status="available", items=[c1], total=1, next_offset=None, snapshot_id=None),
            _env_fields(status="available", items=[c1], total=1, next_offset=None, snapshot_id=""),
            _env_fields(status="available", items=[c1], total=1, next_offset=None, as_of=None),
            _env_fields(status="available", items=[c1], total=1, next_offset=None, as_of=""),
        ):
            with self.subTest(bad_payload=bad_payload):
                self.assertEqual(_run(["changes", "since=2026-07-01T00:00:00Z", "limit=10"], transport=FakeTransport([_json_resp(bad_payload)]))[0], lm.EXIT_ERROR)

        # Rejects snapshot_id, as_of, or total drift mid-pagination
        c2 = _mk_items(2, 1)[0]
        for drift in ({"snapshot_id": "snap-OTHER"}, {"as_of": "2026-07-02T00:00:00Z"}, {"total": 99}):
            with self.subTest(drift=drift):
                t_drift = FakeTransport([
                    _json_resp(_env_fields(status="available", items=[c1], total=2, next_offset=1), rpc_id=1),
                    _json_resp({**_env_fields(status="available", items=[c2], total=2, next_offset=None), **drift}, rpc_id=2),
                ])
                self.assertEqual(_run(["changes", "since=2026-07-01T00:00:00Z", "limit=10"], transport=t_drift)[0], lm.EXIT_ERROR)

        # Preserves warnings from later pages (both list and malformed non-list warnings)
        t_warn = FakeTransport([
            _json_resp(_env_fields(status="available", items=[c1], total=2, next_offset=1, warnings=[]), rpc_id=1),
            _json_resp(_env_fields(status="available", items=[c2], total=2, next_offset=None, warnings=["late warning"]), rpc_id=2),
        ])
        rc, out, _ = _run(["changes", "since=2026-07-01T00:00:00Z", "limit=10"], transport=t_warn)
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out)["warnings"], ["late warning"])

        t_bad_warn = FakeTransport([
            _json_resp(_env_fields(status="available", items=[c1], total=2, next_offset=1, warnings=[]), rpc_id=1),
            _json_resp(_env_fields(status="available", items=[c2], total=2, next_offset=None, warnings="malformed-warning"), rpc_id=2),
        ])
        rc, out, _ = _run(["changes", "since=2026-07-01T00:00:00Z", "limit=10"], transport=t_bad_warn)
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out)["warnings"], "malformed-warning")

        # Rejects malformed change-event identities (missing/non-string/empty rt_id or missing/bool/empty id)
        for bad_item in (
            {"id": 1, "change_type": "amended"},
            {"id": 1, "rt_id": 12345, "change_type": "amended"},
            {"id": 1, "rt_id": "   ", "change_type": "amended"},
            {"rt_id": "r1", "change_type": "amended"},
            {"id": True, "rt_id": "r1", "change_type": "amended"},
            {"id": "", "rt_id": "r1", "change_type": "amended"},
        ):
            with self.subTest(bad_item=bad_item):
                bad_ev_payload = _env_fields(status="available", items=[bad_item], total=1, next_offset=None)
                self.assertEqual(_run(["changes", "since=2026-07-01T00:00:00Z", "limit=10"], transport=FakeTransport([_json_resp(bad_ev_payload)]))[0], lm.EXIT_ERROR)

        # Native rt_id filter is forwarded on every page and rejects mismatched rt_id items
        f1 = {"id": 10, "rt_id": "1045568", "change_type": "amended", "act_title": "VÕS", "detected_at": "2026-07-01T00:00:00Z", "domains": ["law"]}
        f2 = {"id": 11, "rt_id": "1045568", "change_type": "amended", "act_title": "VÕS", "detected_at": "2026-07-02T00:00:00Z", "domains": ["law"]}
        t_rt = FakeTransport([
            _json_resp(_env_fields(status="available", items=[f1], total=2, next_offset=1), rpc_id=1),
            _json_resp(_env_fields(status="available", items=[f2], total=2, next_offset=None), rpc_id=2),
        ])
        rc, out, _ = _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=1045568", "limit=10"], transport=t_rt)
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out)["items"], [f1, f2])
        for call in t_rt.calls:
            self.assertEqual(call["req"]["params"]["arguments"]["rt_id"], "1045568")

        # Unfiltered changes omits rt_id from wire arguments
        self.assertNotIn("rt_id", t.calls[0]["req"]["params"]["arguments"])

        # Mismatched rt_id item in filtered response is rejected fail-closed
        wrong_rt = _env_fields(status="available", items=[c1], total=1, next_offset=None)
        self.assertEqual(
            _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=1045568", "limit=10"], transport=FakeTransport([_json_resp(wrong_rt)]))[0],
            lm.EXIT_ERROR,
        )

        # Native rt_id filter matches either canonical rt_id or exact redaction_id string
        alias_item = {
            "id": 901,
            "rt_id": "153569",
            "redaction_id": "153569001",
            "change_type": "amended",
            "act_title": "Test Act",
            "detected_at": "2026-07-01T00:00:00Z",
            "domains": ["law"],
        }
        for filter_id in ("153569001", "153569"):
            with self.subTest(filter_id=filter_id):
                rc, out, _ = _run(
                    ["changes", "since=2026-07-01T00:00:00Z", f"rt_id={filter_id}", "limit=10"],
                    transport=FakeTransport([_json_resp(_env_fields(status="available", items=[alias_item], total=1, next_offset=None))]),
                )
                self.assertEqual(rc, 0)
                self.assertEqual(json.loads(out)["items"], [alias_item])

        # Rejects non-matching redaction_id, non-string redaction_id, or missing canonical rt_id
        for bad_alias in (
            {**alias_item, "redaction_id": "153569002"},
            {**alias_item, "redaction_id": 153569001},
            {**alias_item, "rt_id": ""},
            {"id": 902, "redaction_id": "153569001", "change_type": "amended"},
        ):
            with self.subTest(bad_alias=bad_alias):
                self.assertEqual(
                    _run(
                        ["changes", "since=2026-07-01T00:00:00Z", "rt_id=153569001", "limit=10"],
                        transport=FakeTransport([_json_resp(_env_fields(status="available", items=[bad_alias], total=1, next_offset=None))]),
                    )[0],
                    lm.EXIT_ERROR,
                )

    def test_changes_returns_validated_batch_with_next_offset_at_page_cap(self) -> None:
        title_127 = "A" * 127
        total_events = 605
        per_page = 10

        def _make_pages(start_off: int, page_count: int, *, warn_on: int | None = None) -> list[lm.HttpResponse]:
            resps = []
            off = start_off
            for idx in range(page_count):
                cnt = min(per_page, total_events - off)
                items = [
                    {
                        "id": off + i + 1,
                        "rt_id": "153569",
                        "redaction_id": "153569001",
                        "change_type": "amended",
                        "act_title": title_127,
                        "detected_at": "2026-07-01T00:00:00Z",
                        "domains": ["law"],
                    }
                    for i in range(cnt)
                ]
                nxt = None if off + cnt >= total_events else off + cnt
                warnings = ["page-cap-warning"] if warn_on == idx else []
                resps.append(
                    _json_resp(
                        _env_fields(
                            status="available",
                            items=items,
                            total=total_events,
                            next_offset=nxt,
                            warnings=warnings,
                        ),
                        rpc_id=idx + 1,
                    )
                )
                off += cnt
            return resps

        # Batch 1: 40 valid 10-item pages hit MAX_CHANGES_PAGES before limit=500 -> returns 400 items + next_offset=400
        t1 = FakeTransport(_make_pages(0, lm.MAX_CHANGES_PAGES, warn_on=39))
        rc1, out1, err1 = _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=153569", "limit=500"], transport=t1)
        self.assertEqual(rc1, 0, err1)
        got1 = json.loads(out1)
        self.assertEqual(len(got1["items"]), 400)
        self.assertEqual(got1["items"][0]["id"], 1)
        self.assertEqual(got1["items"][-1]["id"], 400)
        self.assertEqual(got1["total"], 605)
        self.assertEqual(got1["next_offset"], 400)
        self.assertEqual(got1["snapshot_id"], "snap-2026-07-01")
        self.assertEqual(got1["as_of"], "2026-07-01T10:00:00Z")
        self.assertEqual(got1["warnings"], ["page-cap-warning"])
        self.assertEqual(len(t1.calls), lm.MAX_CHANGES_PAGES)

        # Batch 2: caller continues from offset=400 -> completes remaining 205 items in 21 pages with next_offset=None
        t2 = FakeTransport(_make_pages(400, 21))
        rc2, out2, err2 = _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=153569", "offset=400", "limit=500"], transport=t2)
        self.assertEqual(rc2, 0, err2)
        got2 = json.loads(out2)
        self.assertEqual(len(got2["items"]), 205)
        self.assertEqual(got2["items"][0]["id"], 401)
        self.assertEqual(got2["items"][-1]["id"], 605)
        self.assertEqual(got2["total"], 605)
        self.assertIsNone(got2["next_offset"])
        self.assertEqual(got2["snapshot_id"], "snap-2026-07-01")
        self.assertEqual(got2["as_of"], "2026-07-01T10:00:00Z")

        # Actual failure before cap still fails hard with no partial output
        t_fail = FakeTransport([
            *_make_pages(0, 2),
            lm.HttpResponse(503, "application/json", b"{}"),
        ])
        rc_fail, out_fail, _ = _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=153569", "limit=500"], transport=t_fail)
        self.assertEqual(rc_fail, lm.EXIT_UNAVAILABLE)
        self.assertEqual(out_fail, "")

    def test_act_binds_requested_identity_and_requires_rt_id(self) -> None:
        # Mismatched act.id when queried by act_id
        t1 = FakeTransport([_json_resp({"status": "available", "act": {"id": 99, "rt_id": "12345", "title": "Wrong"}}, rpc_id=1)])
        rc1, out1, _ = _run(["act", "act_id=42"], transport=t1)
        self.assertEqual(rc1, lm.EXIT_ERROR)
        self.assertEqual(out1, "")

        # Mismatched act.rt_id when queried by rt_id
        t2 = FakeTransport([_json_resp({"status": "available", "act": {"id": 42, "rt_id": "99999", "title": "Wrong"}}, rpc_id=1)])
        rc2, out2, _ = _run(["act", "rt_id=12345"], transport=t2)
        self.assertEqual(rc2, lm.EXIT_ERROR)
        self.assertEqual(out2, "")

        # Empty act.rt_id rejected
        t3 = FakeTransport([_json_resp({"status": "available", "act": {"id": 42, "rt_id": "", "title": "No RT"}}, rpc_id=1)])
        rc3, out3, _ = _run(["act", "act_id=42"], transport=t3)
        self.assertEqual(rc3, lm.EXIT_ERROR)
        self.assertEqual(out3, "")

        # Matching rt_id lookup succeeds
        t4 = FakeTransport([_json_resp({"status": "available", "act": {"id": 99, "rt_id": "12345", "title": "Right"}}, rpc_id=1)])
        rc4, out4, err4 = _run(["act", "rt_id=12345"], transport=t4)
        self.assertEqual(rc4, 0, err4)
        self.assertEqual(json.loads(out4)["act"]["id"], 99)

    def test_changes_rejects_duplicate_event_ids_within_or_across_pages(self) -> None:
        # Duplicate event ID within a single page fails closed (T-003)
        t_same = FakeTransport([
            _json_resp(
                {
                    "status": "available",
                    "items": [
                        {"id": 101, "rt_id": "153569", "change_type": "amended"},
                        {"id": 101, "rt_id": "153569", "change_type": "amended"},
                    ],
                    "total": 2,
                    "next_offset": None,
                    **_env_fields(),
                },
                rpc_id=1,
            )
        ])
        rc_same, out_same, err_same = _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=153569", "limit=10"], transport=t_same)
        self.assertEqual(rc_same, lm.EXIT_ERROR)
        self.assertEqual(out_same, "")
        self.assertIn("duplicate event id", err_same)

        # Duplicate event ID across paginated pages fails closed (T-003)
        t_cross = FakeTransport([
            _json_resp(
                {
                    "status": "available",
                    "items": [{"id": i, "rt_id": "153569", "change_type": "amended"} for i in range(1, 26)],
                    "total": 30,
                    "next_offset": 25,
                    **_env_fields(),
                },
                rpc_id=1,
            ),
            _json_resp(
                {
                    "status": "available",
                    "items": [
                        {"id": 25, "rt_id": "153569", "change_type": "amended"},
                        {"id": 27, "rt_id": "153569", "change_type": "amended"},
                        {"id": 28, "rt_id": "153569", "change_type": "amended"},
                        {"id": 29, "rt_id": "153569", "change_type": "amended"},
                        {"id": 30, "rt_id": "153569", "change_type": "amended"},
                    ],
                    "total": 30,
                    "next_offset": None,
                    **_env_fields(),
                },
                rpc_id=2,
            ),
        ])
        rc_cross, out_cross, err_cross = _run(["changes", "since=2026-07-01T00:00:00Z", "rt_id=153569", "limit=50"], transport=t_cross)
        self.assertEqual(rc_cross, lm.EXIT_ERROR)
        self.assertEqual(out_cross, "")
        self.assertIn("duplicate event id", err_cross)

    def test_sse_preserves_unicode_line_separators_and_handles_cr_lf_crlf(self) -> None:
        # Literal U+2028 / U+2029 inside JSON string must not split SSE lines (T-010)
        text_with_u2028 = "Esimene lause\u2028teine lause\u2029kolmas lause."
        payload = {
            "status": "valid",
            "in_force": True,
            "act_id": 42,
            "rt_id": "12345",
            "paragraph": "1",
            "text": text_with_u2028,
            "url": "https://www.riigiteataja.ee/akt/12345",
            **_env_fields(),
        }
        rpc = json.dumps({"jsonrpc": "2.0", "id": 1, "result": {"structuredContent": payload, "isError": False}}, ensure_ascii=False)
        for sep in ("\n", "\r\n", "\r"):
            sse_bytes = f": ping{sep}{sep}event: message{sep}data: {rpc}{sep}{sep}".encode("utf-8")
            t = FakeTransport([lm.HttpResponse(200, "text/event-stream; charset=utf-8", sse_bytes)])
            rc, out, err = _run(["citation", "act_id=42", "paragraph=1"], transport=t)
            self.assertEqual(rc, 0, f"sep={sep!r} err={err}")
            self.assertEqual(json.loads(out)["text"], text_with_u2028)

    def test_act_rt_id_accepts_canonical_or_redaction_id_and_rejects_unrelated(self) -> None:
        # Canonical rt_id lookup succeeds
        t_canon = FakeTransport([
            _json_resp({
                "status": "available",
                "act": {"id": 101, "rt_id": "130062026010", "redaction_id": "130062026010", "valid_from": "2026-01-01"},
                "next_offset": None,
                **_env_fields(),
            })
        ])
        rc, out, err = _run(["act", "rt_id=130062026010"], transport=t_canon)
        self.assertEqual(rc, 0, err)
        self.assertEqual(json.loads(out)["act"]["id"], 101)

        # Redaction rt_id lookup succeeds when .act.redaction_id matches requested id
        t_red = FakeTransport([
            _json_resp({
                "status": "available",
                "act": {"id": 102, "rt_id": "130062026010", "redaction_id": "130062027010", "valid_from": "2027-01-01"},
                "next_offset": None,
                **_env_fields(),
            })
        ])
        rc, out, err = _run(["act", "rt_id=130062027010"], transport=t_red)
        self.assertEqual(rc, 0, err)
        parsed = json.loads(out)
        self.assertEqual(parsed["act"]["id"], 102)
        self.assertEqual(parsed["act"]["rt_id"], "130062026010")
        self.assertEqual(parsed["act"]["redaction_id"], "130062027010")

        # Unrelated/mismatched redaction_id or missing redaction_id must be rejected
        for bad_act in (
            {"id": 101, "rt_id": "130062026010", "redaction_id": "130062026010", "valid_from": "2026-01-01"},
            {"id": 101, "rt_id": "130062026010", "valid_from": "2026-01-01"},
            {"id": 102, "rt_id": "130062026010", "redaction_id": None, "valid_from": "2027-01-01"},
            {"id": 102, "rt_id": "999999999999", "redaction_id": "888888888888", "valid_from": "2027-01-01"},
        ):
            t_bad = FakeTransport([
                _json_resp({"status": "available", "act": bad_act, "next_offset": None, **_env_fields()})
            ])
            rc, out, err = _run(["act", "rt_id=130062027010"], transport=t_bad)
            self.assertEqual(rc, lm.EXIT_ERROR, f"expected EXIT_ERROR for {bad_act}")
            self.assertEqual(out, "")
            self.assertIn("mismatched act identity", err)


if __name__ == "__main__":
    unittest.main()
