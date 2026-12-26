#!/usr/bin/env python3
"""After a TestFlight upload: wait for processing, set English What to Test
notes, add the build to a beta group (default: friends), and submit it for
Beta App Review when needed.

Uses the same App Store Connect API key as the iOS upload workflow.
Never prints secrets.
"""

from __future__ import annotations

import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path


def jwt_token(iss: str, kid: str, p8: str) -> str:
    import jwt  # PyJWT

    now = datetime.now(timezone.utc)
    return jwt.encode(
        {
            "iss": iss,
            "iat": now,
            "exp": now + timedelta(minutes=15),
            "aud": "appstoreconnect-v1",
        },
        p8,
        algorithm="ES256",
        headers={"kid": kid, "typ": "JWT"},
    )


def request(token: str, method: str, path: str, body: dict | None = None):
    url = "https://api.appstoreconnect.apple.com" + path
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={
            "Authorization": "Bearer " + token,
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            payload = json.loads(raw) if raw else {}
        except json.JSONDecodeError:
            payload = {"error": raw.decode("utf-8", "replace")[:500]}
        return e.code, payload


def error_text(payload: dict) -> str:
    parts = []
    for err in payload.get("errors") or []:
        if not isinstance(err, dict):
            continue
        bits = [err.get("code") or "", err.get("title") or "", err.get("detail") or ""]
        parts.append(": ".join(b for b in bits if b))
    return "; ".join(parts) or json.dumps(payload)[:800]


def is_already(payload: dict, *needles: str) -> bool:
    text = error_text(payload).lower()
    return any(n in text for n in needles)


def token() -> str:
    return jwt_token(os.environ["ASC_ISSUER_ID"], os.environ["ASC_KEY_ID"], os.environ["ASC_KEY_P8"])


def list_groups(tok: str, app_id: str) -> list[dict]:
    groups: list[dict] = []
    path = (
        f"/v1/apps/{app_id}/betaGroups?limit=200"
        "&fields[betaGroups]=name,isInternalGroup"
    )
    while path:
        status, payload = request(tok, "GET", path)
        if status != 200:
            print("Failed to list beta groups", status, error_text(payload), file=sys.stderr)
            return []
        groups.extend(payload.get("data") or [])
        nxt = (payload.get("links") or {}).get("next")
        path = nxt[len("https://api.appstoreconnect.apple.com") :] if nxt else ""
    return groups


def print_groups(groups: list[dict]) -> None:
    print("TestFlight groups:")
    if not groups:
        print("  (none)")
        return
    for g in groups:
        attrs = g.get("attributes") or {}
        kind = "internal" if attrs.get("isInternalGroup") else "external"
        print(f"  - {attrs.get('name')} ({kind})")


def find_group(groups: list[dict], name: str) -> dict | None:
    exact = [g for g in groups if (g.get("attributes") or {}).get("name") == name]
    if exact:
        return exact[0]
    lowered = name.casefold()
    fuzzy = [
        g
        for g in groups
        if str((g.get("attributes") or {}).get("name") or "").casefold() == lowered
    ]
    return fuzzy[0] if fuzzy else None


def wait_for_build(tok: str, app_id: str, version: str, build: str) -> tuple[str, str] | tuple[None, None]:
    deadline = time.time() + 25 * 60
    current = tok
    while time.time() < deadline:
        q = (
            f"/v1/builds?filter[app]={app_id}"
            f"&filter[version]={urllib.parse.quote(build)}"
            f"&filter[preReleaseVersion.version]={urllib.parse.quote(version)}"
            "&limit=5"
        )
        status, payload = request(current, "GET", q)
        rows = (payload or {}).get("data") or []
        if status == 200 and rows:
            row = rows[0]
            state = row["attributes"].get("processingState")
            print(f"Build {build} ({version}) state={state}")
            if state in {"VALID", "FAILED", "INVALID"}:
                return row["id"], state
        else:
            print(f"Build not listed yet (HTTP {status}, {len(rows)} rows)")
        time.sleep(30)
        current = token()
    return None, None


def set_notes(tok: str, build_id: str, notes: str) -> bool:
    status, locs = request(tok, "GET", f"/v1/builds/{build_id}/betaBuildLocalizations")
    if status != 200:
        print("Failed to list localizations", status, error_text(locs), file=sys.stderr)
        return False
    loc = next(
        (x for x in locs.get("data") or [] if x["attributes"].get("locale") == "en-US"),
        None,
    )
    if loc:
        body = {
            "data": {
                "type": "betaBuildLocalizations",
                "id": loc["id"],
                "attributes": {"whatsNew": notes},
            }
        }
        status, payload = request(tok, "PATCH", f"/v1/betaBuildLocalizations/{loc['id']}", body)
    else:
        body = {
            "data": {
                "type": "betaBuildLocalizations",
                "attributes": {"whatsNew": notes, "locale": "en-US"},
                "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
            }
        }
        status, payload = request(tok, "POST", "/v1/betaBuildLocalizations", body)
    if status not in {200, 201}:
        print("Failed to save What to Test", status, error_text(payload), file=sys.stderr)
        return False
    print("What to Test notes saved (en-US)")
    return True


def add_to_group(tok: str, group_id: str, group_name: str, build_id: str) -> bool:
    status, existing = request(tok, "GET", f"/v1/builds/{build_id}/betaGroups?limit=200")
    if status == 200:
        names = [
            (g.get("attributes") or {}).get("name") for g in existing.get("data") or []
        ]
        if group_name in names or any(
            str(n).casefold() == group_name.casefold() for n in names if n
        ):
            print(f"Build already in group '{group_name}'")
            return True
    body = {"data": [{"type": "builds", "id": build_id}]}
    status, payload = request(
        tok, "POST", f"/v1/betaGroups/{group_id}/relationships/builds", body
    )
    if status in {204, 200, 201}:
        print(f"Build added to group '{group_name}'")
        return True
    if status == 409 and is_already(
        payload, "already", "exists", "duplicate", "has already been added"
    ):
        print(f"Build already in group '{group_name}'")
        return True
    print("Failed to add build to group", status, error_text(payload), file=sys.stderr)
    return False


def submit_review(tok: str, build_id: str) -> bool:
    status, existing = request(tok, "GET", f"/v1/builds/{build_id}/betaAppReviewSubmission")
    if status == 200 and existing.get("data"):
        state = (existing["data"].get("attributes") or {}).get("betaReviewState")
        print(f"Beta App Review already submitted (state={state})")
        return True
    body = {
        "data": {
            "type": "betaAppReviewSubmissions",
            "relationships": {"build": {"data": {"type": "builds", "id": build_id}}},
        }
    }
    status, payload = request(tok, "POST", "/v1/betaAppReviewSubmissions", body)
    if status in {200, 201}:
        state = ((payload.get("data") or {}).get("attributes") or {}).get("betaReviewState")
        print(f"Submitted for Beta App Review (state={state})")
        return True
    if is_already(
        payload,
        "already",
        "not required",
        "not needed",
        "in review",
        "already been approved",
        "has already been submitted",
    ):
        print("Beta App Review not required or already submitted:", error_text(payload))
        return True
    print("Failed to submit for Beta App Review", status, error_text(payload), file=sys.stderr)
    return False


def resolve_notes(version: str) -> str | None:
    explicit = os.environ.get("NOTES_FILE", "").strip()
    path = Path(explicit) if explicit else Path(f"docs/release-notes/what-to-test-{version}.txt")
    if path.is_file():
        notes = path.read_text(encoding="utf-8").strip()
        if not notes:
            print(f"Warning: {path} is empty; skipping What to Test notes")
            return None
        print(f"Using notes file {path}")
        return notes
    if explicit:
        print(f"Notes file not found: {path}", file=sys.stderr)
        sys.exit(1)
    print(f"Warning: {path} is missing; skipping What to Test notes")
    return None


def main() -> int:
    bundle = os.environ["BUNDLE_ID"]
    group_name = os.environ.get("BETA_GROUP", "friends").strip() or "friends"
    list_only = os.environ.get("LIST_GROUPS_ONLY", "").lower() in {"1", "true", "yes"}

    tok = token()
    status, apps = request(tok, "GET", "/v1/apps?filter[bundleId]=" + urllib.parse.quote(bundle))
    if status != 200 or not apps.get("data"):
        print("Failed to find app", status, error_text(apps), file=sys.stderr)
        return 1
    app_id = apps["data"][0]["id"]

    groups = list_groups(tok, app_id)
    if not groups:
        return 1
    print_groups(groups)

    if list_only:
        return 0

    version = os.environ["MARKETING_VERSION"]
    build = os.environ["BUILD_NUMBER"]
    group = find_group(groups, group_name)
    if not group:
        print(f"Beta group '{group_name}' was not found", file=sys.stderr)
        return 1
    if group["attributes"].get("isInternalGroup"):
        print(
            f"Beta group '{group_name}' is an internal group; expected External Testing",
            file=sys.stderr,
        )
        return 1
    print(f"Using external group '{group['attributes']['name']}'")

    build_id, state = wait_for_build(tok, app_id, version, build)
    tok = token()
    if not build_id:
        print("Timed out waiting for the build in App Store Connect", file=sys.stderr)
        return 1
    if state != "VALID":
        print(f"Build processing state is {state}, not VALID", file=sys.stderr)
        return 1

    notes = resolve_notes(version)
    if notes and not set_notes(tok, build_id, notes):
        return 1

    if not add_to_group(tok, group["id"], group["attributes"]["name"], build_id):
        return 1
    internal = find_group(groups, os.environ.get("INTERNAL_GROUP", "me"))
    if internal and internal["attributes"].get("isInternalGroup"):
        # A group with access to all builds refuses a manual add; it has the build anyway.
        add_to_group(tok, internal["id"], internal["attributes"]["name"], build_id)
    if not submit_review(tok, build_id):
        return 1
    print(f"Done: {version} ({build}) is in '{group['attributes']['name']}'")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
