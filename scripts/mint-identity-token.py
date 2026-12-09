#!/usr/bin/env python3
"""Prints a short-lived identity token for local testing, for the example app's in-app screen.

    TRANTHOR_IDENTITY_SECRET='tr_idsec_...' scripts/mint-identity-token.py <userId> [seconds]

The secret is read from the environment so it is never in a command line or a file here. A real app gets
tokens from its own server: an identity secret must never be shipped in an app.
"""
import base64
import hashlib
import hmac
import json
import os
import sys
import time


def part(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def main() -> int:
    secret = os.environ.get("TRANTHOR_IDENTITY_SECRET", "")
    if not secret or len(sys.argv) not in (2, 3) or not sys.argv[1]:
        print(__doc__, file=sys.stderr)
        return 2
    now = int(time.time())
    try:
        lifetime = int(sys.argv[2]) if len(sys.argv) == 3 else 3600
    except ValueError:
        print("The lifetime is a whole number of seconds.", file=sys.stderr)
        return 2
    if not 60 <= lifetime <= 7 * 86400:
        print("The lifetime is 60 seconds to 7 days; Tranthor refuses longer.", file=sys.stderr)
        return 2
    head = part(json.dumps({"alg": "HS256", "typ": "JWT"}, separators=(",", ":")).encode())
    claims = part(json.dumps({"sub": sys.argv[1], "iat": now, "exp": now + lifetime}, separators=(",", ":")).encode())
    signature = part(hmac.new(secret.encode(), f"{head}.{claims}".encode(), hashlib.sha256).digest())
    print(f"{head}.{claims}.{signature}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
