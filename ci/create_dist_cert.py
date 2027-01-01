#!/usr/bin/env python3
"""Create or list Apple signing certificates for PreWorkout iOS CI.

--type picks Apple Distribution (default) or Apple Development. Revoking is
only possible for distribution certificates.

Writes a .p12 and a password file to --out-dir. Never prints key material,
passwords, CSRs, or certificate bodies.

Used by .github/workflows/create-dist-cert.yml. Needs ASC_KEY_ID,
ASC_ISSUER_ID, and ASC_KEY_P8 in the environment (same API key as TestFlight).
"""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

# --type value -> (certificate types to list, type to create, name)
KINDS = {
    "distribution": ({"DISTRIBUTION", "IOS_DISTRIBUTION"}, "DISTRIBUTION", "Apple Distribution"),
    "development": ({"DEVELOPMENT", "IOS_DEVELOPMENT"}, "DEVELOPMENT", "Apple Development"),
}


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
    import json as json_mod
    import urllib.error
    import urllib.request

    url = "https://api.appstoreconnect.apple.com" + path
    data = None if body is None else json_mod.dumps(body).encode()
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
            return resp.status, json_mod.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            payload = json_mod.loads(raw) if raw else {}
        except json_mod.JSONDecodeError:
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


def token() -> str:
    return jwt_token(os.environ["ASC_ISSUER_ID"], os.environ["ASC_KEY_ID"], os.environ["ASC_KEY_P8"])


def openssl_bin() -> str:
    explicit = os.environ.get("OPENSSL_BIN", "").strip()
    if explicit:
        return explicit
    mac = Path("/usr/bin/openssl")
    if sys.platform == "darwin" and mac.exists():
        return str(mac)
    found = shutil.which("openssl")
    if not found:
        raise SystemExit("openssl is not available")
    return found


def run_openssl(args: list[str], *, cwd: Path | None = None) -> None:
    cmd = [openssl_bin(), *args]
    # Never log argv: some openssl flags can point at password files or keys.
    result = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True)
    if result.returncode != 0:
        err = (result.stderr or result.stdout or "").strip().splitlines()
        # Keep only a short, non-secret hint.
        hint = err[-1] if err else f"exit {result.returncode}"
        raise SystemExit(f"openssl failed: {hint}")


def cert_summary(row: dict) -> dict:
    attrs = row.get("attributes") or {}
    return {
        "id": row.get("id"),
        "type": attrs.get("certificateType"),
        "name": attrs.get("name") or attrs.get("displayName"),
        "serial": attrs.get("serialNumber"),
        "expires": attrs.get("expirationDate"),
    }


def format_expiry(value: str | None) -> str:
    if not value:
        return "?"
    text = value.replace("Z", "+00:00")
    # App Store Connect sometimes uses +0000 without a colon.
    if len(text) >= 5 and text[-5] in "+-" and text[-3] != ":":
        text = text[:-2] + ":" + text[-2:]
    try:
        dt = datetime.fromisoformat(text)
    except ValueError:
        return value
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M UTC")


def list_certificates(tok: str, kind: str) -> list[dict]:
    rows: list[dict] = []
    path = "/v1/certificates?limit=200"
    while path:
        status, payload = request(tok, "GET", path)
        if status != 200:
            raise SystemExit(f"Failed to list certificates: HTTP {status} {error_text(payload)}")
        for row in payload.get("data") or []:
            typ = (row.get("attributes") or {}).get("certificateType")
            if typ in KINDS[kind][0]:
                rows.append(row)
        nxt = (payload.get("links") or {}).get("next")
        path = nxt[len("https://api.appstoreconnect.apple.com") :] if nxt else ""
    return rows


def print_certs(rows: list[dict], kind: str) -> None:
    print(f"{KINDS[kind][2]} certificates: {len(rows)}")
    if not rows:
        print("  (none)")
        return
    for row in rows:
        info = cert_summary(row)
        print(
            f"  - {info['type']}  id={info['id']}  expires={format_expiry(info['expires'])}  "
            f"name={info['name']}  serial={info['serial']}"
        )


def expiry_sort_key(row: dict) -> str:
    return (row.get("attributes") or {}).get("expirationDate") or ""


def revoke(tok: str, row: dict) -> None:
    info = cert_summary(row)
    status, payload = request(tok, "DELETE", f"/v1/certificates/{info['id']}")
    if status not in {204, 200}:
        raise SystemExit(
            f"Failed to revoke {info['type']} {info['id']}: HTTP {status} {error_text(payload)}"
        )
    print(
        f"Revoked {info['type']} id={info['id']} expires={format_expiry(info['expires'])} "
        "(private key was not available; it was created on an ephemeral CI runner)"
    )


def is_limit_error(payload: dict) -> bool:
    text = error_text(payload).lower()
    needles = (
        "maximum",
        "limit",
        "already have",
        "too many",
        "quota",
        "allowed number",
        "exceed",
    )
    return any(n in text for n in needles)


def create_certificate(tok: str, csr_pem: str, kind: str) -> tuple[dict | None, int, dict]:
    body = {
        "data": {
            "type": "certificates",
            "attributes": {
                "certificateType": KINDS[kind][1],
                "csrContent": csr_pem,
            },
        }
    }
    status, payload = request(tok, "POST", "/v1/certificates", body)
    if status in {200, 201} and payload.get("data"):
        return payload["data"], status, payload
    return None, status, payload


def write_p12(
    out_dir: Path, key_path: Path, der_path: Path, password_path: Path, kind: str
) -> Path:
    cert_pem = out_dir / "cert.pem"
    p12_path = out_dir / "cert.p12"
    run_openssl(
        ["x509", "-inform", "DER", "-in", str(der_path), "-out", str(cert_pem)]
    )
    export_args = [
        "pkcs12",
        "-export",
        "-inkey",
        str(key_path),
        "-in",
        str(cert_pem),
        "-out",
        str(p12_path),
        "-passout",
        f"file:{password_path}",
        "-name",
        f"{KINDS[kind][2]}: PreWorkout CI",
    ]
    # OpenSSL 3 may need -legacy for a p12 that macOS security(1) will import.
    try:
        run_openssl(export_args + ["-legacy"])
    except SystemExit:
        run_openssl(export_args)
    if not p12_path.is_file() or p12_path.stat().st_size < 32:
        raise SystemExit("Failed to write the .p12 file")
    return p12_path


def generate_key_and_csr(out_dir: Path, kind: str) -> tuple[Path, Path]:
    key_path = out_dir / "cert.key"
    csr_path = out_dir / "cert.csr"
    run_openssl(["genrsa", "-out", str(key_path), "2048"])
    os.chmod(key_path, 0o600)
    run_openssl(
        [
            "req",
            "-new",
            "-key",
            str(key_path),
            "-out",
            str(csr_path),
            "-subj",
            f"/CN=PreWorkout CI {kind.title()}/C=PL",
        ]
    )
    return key_path, csr_path


def secure_unlink(path: Path) -> None:
    if not path.exists():
        return
    try:
        size = path.stat().st_size
        if size > 0 and path.is_file():
            with path.open("ba+", buffering=0) as fh:
                fh.seek(0)
                fh.write(os.urandom(size))
                fh.flush()
                os.fsync(fh.fileno())
    except OSError:
        pass
    path.unlink(missing_ok=True)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--list", action="store_true", help="List certificates and exit")
    parser.add_argument(
        "--type",
        choices=sorted(KINDS),
        default="distribution",
        help="Which certificate to list or create (default: distribution)",
    )
    parser.add_argument(
        "--create",
        action="store_true",
        help="Create a certificate of --type and write a .p12 to --out-dir",
    )
    parser.add_argument(
        "--revoke-others",
        action="store_true",
        help="Revoke every distribution certificate except the one recorded in --out-dir/info.json",
    )
    parser.add_argument(
        "--out-dir",
        type=Path,
        help="Directory for cert.p12, password.txt, and info.json (required with --create)",
    )
    parser.add_argument(
        "--revoke-existing",
        action="store_true",
        help="With --create: if the certificate limit is hit, revoke the oldest one and retry",
    )
    args = parser.parse_args()
    if not args.list and not args.create and not args.revoke_others:
        parser.error("pass --list, --create or --revoke-others")
    if (args.create or args.revoke_others) and not args.out_dir:
        parser.error("--create and --revoke-others require --out-dir")
    if args.type != "distribution" and (args.revoke_existing or args.revoke_others):
        parser.error("revoking is only supported for distribution certificates")

    tok = token()
    rows = list_certificates(tok, args.type)
    print_certs(rows, args.type)

    if args.revoke_others:
        keep = json.loads((args.out_dir / "info.json").read_text(encoding="utf-8"))["id"]
        # Never revoke anything unless the certificate to keep is really there.
        if not any(row.get("id") == keep for row in rows):
            raise SystemExit(f"Certificate id={keep} is not listed; nothing revoked")
        for row in sorted(rows, key=expiry_sort_key):
            if row.get("id") != keep:
                revoke(tok, row)
        return 0

    if not args.create:
        return 0

    out_dir: Path = args.out_dir
    out_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(out_dir, 0o700)

    password_path = out_dir / "password.txt"
    # URL-safe, no punctuation that is awkward in security(1) -P.
    password = os.urandom(24).hex()
    password_path.write_text(password, encoding="ascii")
    os.chmod(password_path, 0o600)
    del password

    key_path, csr_path = generate_key_and_csr(out_dir, args.type)
    csr_pem = csr_path.read_text(encoding="ascii")

    created, status, payload = create_certificate(tok, csr_pem, args.type)
    if created is None and is_limit_error(payload) and args.revoke_existing:
        tok = token()
        rows = list_certificates(tok, args.type)
        print("Create hit the certificate limit; current certificates:")
        print_certs(rows, args.type)
        if not rows:
            raise SystemExit(f"Failed to create certificate: HTTP {status} {error_text(payload)}")
        oldest = sorted(rows, key=expiry_sort_key)[0]
        print("Revoking the oldest distribution certificate to make room.")
        revoke(tok, oldest)
        tok = token()
        created, status, payload = create_certificate(tok, csr_pem, args.type)
    if created is None:
        if is_limit_error(payload) and not args.revoke_existing:
            if args.type == "distribution":
                print("Certificate limit reached: revoke one by hand or run with --revoke-existing.")
            else:
                print("Certificate limit reached: revoke an Apple Development certificate by hand.")
        raise SystemExit(f"Failed to create certificate: HTTP {status} {error_text(payload)}")

    info = cert_summary(created)
    content = (created.get("attributes") or {}).get("certificateContent")
    if not content:
        raise SystemExit("Create response did not include certificateContent")
    import base64

    der_path = out_dir / "cert.der"
    der_path.write_bytes(base64.b64decode(content))
    p12_path = write_p12(out_dir, key_path, der_path, password_path, args.type)

    info_path = out_dir / "info.json"
    info_path.write_text(
        json.dumps(
            {
                "id": info["id"],
                "type": info["type"],
                "name": info["name"],
                "serial": info["serial"],
                "expires": info["expires"],
                "expires_utc": format_expiry(info["expires"]),
                "p12_bytes": p12_path.stat().st_size,
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )

    # Drop everything except p12, password, and info. The public cert is in Apple's account.
    for path in (key_path, csr_path, der_path, out_dir / "cert.pem"):
        secure_unlink(path)

    print(
        f"Created {info['type']} id={info['id']} expires={format_expiry(info['expires'])} "
        f"name={info['name']} serial={info['serial']}"
    )
    print(f"Wrote .p12, password, and info.json under {out_dir} (contents not printed)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
