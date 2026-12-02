#!/usr/bin/env python3
"""Set TestFlight 'What to Test' notes for a build via the App Store Connect API."""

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

# PyJWT is not assumed; build an ES256 JWT with the cryptography package
# or the jwt CLI. The CI job installs PyJWT + cryptography.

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


def main() -> int:
    version = os.environ["MARKETING_VERSION"]
    build = os.environ["BUILD_NUMBER"]
    bundle = os.environ["BUNDLE_ID"]
    notes = Path(os.environ["NOTES_FILE"]).read_text(encoding="utf-8").strip()
    token = jwt_token(os.environ["ASC_ISSUER_ID"], os.environ["ASC_KEY_ID"], os.environ["ASC_KEY_P8"])

    status, apps = request(token, "GET", "/v1/apps?filter[bundleId]=" + urllib.parse.quote(bundle))
    if status != 200 or not apps.get("data"):
        print("Failed to find app", status, file=sys.stderr)
        return 1
    app_id = apps["data"][0]["id"]

    deadline = time.time() + 25 * 60
    build_id = None
    processing = None
    while time.time() < deadline:
        q = (
            f"/v1/builds?filter[app]={app_id}"
            f"&filter[version]={urllib.parse.quote(build)}"
            f"&filter[preReleaseVersion.version]={urllib.parse.quote(version)}"
            "&limit=5"
        )
        status, payload = request(token, "GET", q)
        if status == 200 and payload.get("data"):
            row = payload["data"][0]
            build_id = row["id"]
            processing = row["attributes"].get("processingState")
            print(f"Build {build} ({version}) state={processing}")
            if processing in {"VALID", "FAILED", "INVALID"}:
                break
        else:
            n = len((payload or {}).get("data") or [])
            print(f"Build not listed yet (HTTP {status}, {n} rows)")
        time.sleep(30)
        token = jwt_token(os.environ["ASC_ISSUER_ID"], os.environ["ASC_KEY_ID"], os.environ["ASC_KEY_P8"])

    if not build_id:
        print("Timed out waiting for the build in App Store Connect", file=sys.stderr)
        return 1
    if processing != "VALID":
        print(f"Build processing state is {processing}, not VALID", file=sys.stderr)
        return 1

    status, locs = request(token, "GET", f"/v1/builds/{build_id}/betaBuildLocalizations")
    if status != 200:
        print("Failed to list localizations", status, file=sys.stderr)
        return 1
    loc = next((x for x in locs.get("data", []) if x["attributes"].get("locale") == "en-US"), None)
    if loc:
        body = {
            "data": {
                "type": "betaBuildLocalizations",
                "id": loc["id"],
                "attributes": {"whatsNew": notes},
            }
        }
        status, payload = request(token, "PATCH", f"/v1/betaBuildLocalizations/{loc['id']}", body)
    else:
        body = {
            "data": {
                "type": "betaBuildLocalizations",
                "attributes": {"whatsNew": notes, "locale": "en-US"},
                "relationships": {
                    "build": {"data": {"type": "builds", "id": build_id}}
                },
            }
        }
        status, payload = request(token, "POST", "/v1/betaBuildLocalizations", body)
    if status not in {200, 201}:
        print("Failed to save What to Test", status, json.dumps(payload)[:1000], file=sys.stderr)
        return 1
    print("What to Test notes saved for", version, build, "en-US")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
