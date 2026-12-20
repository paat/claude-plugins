#!/usr/bin/env python3
"""Stdlib-only HTTPS MCP client for Ärikratt ``legal_evidence``."""

from __future__ import annotations

import datetime as dt, http.client, json, os, re, socket, ssl, sys, time, unicodedata
from dataclasses import dataclass
from typing import Any, Callable, Mapping, Sequence

MCP_HOST, MCP_PORT, MCP_PATH, MCP_PROTOCOL_VERSION = "arikratt.ee", 443, "/mcp", "2026-07-28"
MCP_METHOD, MCP_TOOL_NAME, API_KEY_ENV, USER_AGENT = "tools/call", "legal_evidence", "ARIKRATT_API_KEY", "paat-lawyer-mcp/2.0"
MCP_REQUEST_META = {
    "io.modelcontextprotocol/protocolVersion": MCP_PROTOCOL_VERSION,
    "io.modelcontextprotocol/clientCapabilities": {},
}
REQUEST_TIMEOUT, TOTAL_TIMEOUT = 20.0, 60.0
MAX_REQUEST_BYTES, MAX_RESPONSE_BYTES, MAX_CITATION_BYTES, READ_CHUNK_BYTES = 8000, 131072, 524288, 8192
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
_is_int = lambda v: isinstance(v, int) and not isinstance(v, bool)
_has_ctrl = lambda s: any(ord(c) < 32 or ord(c) == 127 for c in s)


def _sanitize(text: str, secret: str | None = None, max_len: int = 200) -> str:
    s = _BEARER_RE.sub("Bearer [REDACTED]", str(text).replace(secret, "[REDACTED]") if secret else str(text))
    s = " ".join("".join(" " if (ord(c) < 32 or ord(c) == 127) else c for c in s).split())
    return s[: max_len - 3].rstrip() + "..." if len(s) > max_len else s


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
        raise ClientError(EXIT_USAGE, "usage: lawyer-mcp.py ACTION [name=value ...] | --self-test")
    if argv[0] == "--self-test":
        if len(argv) != 1:
            raise ClientError(EXIT_USAGE, "--self-test takes no additional arguments")
        return "__self_test__", {}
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

    def _remaining() -> float:
        rem = deadline - clock()
        if rem <= 0:
            raise ClientError(EXIT_UNAVAILABLE, "request timeout exceeded")
        return rem

    def _sync_timeout(conn_obj: Any, resp_obj: Any = None) -> None:
        rem = _remaining()
        candidates = [getattr(conn_obj, "sock", None)]
        raw = getattr(getattr(resp_obj, "fp", None), "raw", None)
        if raw is not None:
            candidates.append(getattr(raw, "_sock", raw))
        for sock in candidates:
            if sock is not None and hasattr(sock, "settimeout"):
                sock.settimeout(rem)

    ctx = ssl.create_default_context()
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    conn = http.client.HTTPSConnection(MCP_HOST, MCP_PORT, timeout=_remaining(), context=ctx)
    headers = {
        "Host": MCP_HOST, "Authorization": f"Bearer {api_key}", "MCP-Protocol-Version": MCP_PROTOCOL_VERSION,
        "Mcp-Method": MCP_METHOD, "Mcp-Name": MCP_TOOL_NAME, "Content-Type": "application/json",
        "Accept": "application/json, text/event-stream", "User-Agent": USER_AGENT,
    }
    resp = None
    try:
        conn.request("POST", MCP_PATH, body=body, headers=headers)
        _sync_timeout(conn)
        resp = conn.getresponse()
        read_fn = resp.read1 if hasattr(resp, "read1") else resp.read
        buf = bytearray()
        while len(buf) <= MAX_RESPONSE_BYTES:
            _sync_timeout(conn, resp)
            chunk = read_fn(min(READ_CHUNK_BYTES, MAX_RESPONSE_BYTES + 1 - len(buf)))
            if not chunk:
                break
            buf.extend(chunk)
        _remaining()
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


def decode_mcp_response(resp: HttpResponse, expected_id: int, secret: str | None = None) -> dict[str, Any]:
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
    if secret and len(secret) >= 6 and secret in body_text:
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
    def __init__(self, api_key: str, *, transport: TransportFn = https_post_mcp, clock: Callable[[], float] = time.monotonic) -> None:
        self._api_key, self._transport, self._clock, self._rpc_id = api_key, transport, clock, 0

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
        timeout = REQUEST_TIMEOUT if deadline is None else min(REQUEST_TIMEOUT, deadline - self._clock())
        if timeout <= 0:
            raise ClientError(EXIT_UNAVAILABLE, "total pagination timeout exceeded")
        return decode_mcp_response(self._transport(body, self._api_key, timeout), self._rpc_id, self._api_key)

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


def main(argv: Sequence[str] | None = None, *, env: Mapping[str, str] | None = None, transport: TransportFn = https_post_mcp, clock: Callable[[], float] = time.monotonic, stdout: Any = None, stderr: Any = None) -> int:
    out, err, api_key = stdout or sys.stdout, stderr or sys.stderr, None
    try:
        action, params = parse_cli(sys.argv[1:] if argv is None else argv)
        key = (os.environ if env is None else env).get(API_KEY_ENV)
        if not key or not key.strip() or key != key.strip() or _has_ctrl(key):
            raise ClientError(EXIT_AUTH, f"missing or invalid {API_KEY_ENV}")
        api_key = key
        res = LawyerMcpClient(api_key, transport=transport, clock=clock).execute(action, params)
        out.write(json.dumps(res, ensure_ascii=False, separators=(",", ":")) + "\n")
        return EXIT_OK
    except ClientError as exc:
        err.write(_sanitize(exc.message, api_key) + "\n")
        return exc.code


if __name__ == "__main__":
    raise SystemExit(main())
