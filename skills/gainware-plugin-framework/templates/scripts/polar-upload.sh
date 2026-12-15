#!/usr/bin/env bash
# polar-upload.sh: make the Polar purchase download serve this release's
# installer. New buyers AND every past buyer's download page get it.
#
#   packaging/polar-upload.sh                  # uploads <scratch>/dist/<Product>-<version>.pkg
#   packaging/polar-upload.sh path/to/X.pkg    # any file (a plugin .pkg, a zip...)
#   POLAR_CREATE_BENEFIT=1 packaging/polar-upload.sh
#       first time only: creates the "File Downloads" benefit (Polar can't
#       create one empty) and attaches it to POLAR_PRODUCT_ID. Prints its id:
#       put it in release.env as POLAR_INSTALLER_BENEFIT_ID.
#
# Five calls. Each one has a trap noted beside it.
#   1 POST  /v1/files/               create a "downloadable" file record
#   2 PUT   <presigned storage URL>  upload the bytes, keep the ETag
#   3 POST  /v1/files/{id}/uploaded  finalize (skip it and buyers get nothing)
#   4 PATCH /v1/benefits/{id}        point the benefit at the new file
#   5 read back and check
#
# Auth: Organization Access Token with files:read files:write benefits:read
# benefits:write (+ products:read products:write for POLAR_CREATE_BENEFIT=1),
# from POLAR_ACCESS_TOKEN or <project>/.polar-token (git-ignored).
source "$(dirname "$0")/lib.sh"

FILE="${1:-$DIST_DIR/$APP_SLUG-$MARKETING_VERSION.pkg}"
[ -f "$FILE" ] || die "no file at $FILE"
case "$FILE" in *.dmg|*.pkg)
  xcrun stapler validate "$FILE" >/dev/null 2>&1 || die "$FILE is not notarized + stapled; buyers would hit Gatekeeper." ;;
esac
TOKEN="${POLAR_ACCESS_TOKEN:-}"
[ -z "$TOKEN" ] && [ -f "$ROOT/.polar-token" ] && TOKEN="$(tr -d '[:space:]' < "$ROOT/.polar-token")"
[ -n "$TOKEN" ] || die "no Polar token: export POLAR_ACCESS_TOKEN or create .polar-token"
API="https://api.polar.sh"; [ "${POLAR_ENV:-production}" = "sandbox" ] && API="https://sandbox-api.polar.sh"
if [ "${POLAR_CREATE_BENEFIT:-0}" != 1 ]; then
  [ -n "${POLAR_INSTALLER_BENEFIT_ID:-}" ] || die "POLAR_INSTALLER_BENEFIT_ID is empty. First run: POLAR_CREATE_BENEFIT=1 $0"
else
  [ -n "${POLAR_PRODUCT_ID:-}" ] || die "POLAR_CREATE_BENEFIT=1 needs POLAR_PRODUCT_ID in release.env"
fi

say "Uploading $(basename "$FILE") ($(du -h "$FILE" | awk '{print $1}')) to Polar"
GMF_TOKEN="$TOKEN" GMF_API="$API" GMF_FILE="$FILE" GMF_VERSION="$MARKETING_VERSION" GMF_APP="$APP_NAME" \
GMF_BENEFIT="${POLAR_INSTALLER_BENEFIT_ID:-}" GMF_CREATE="${POLAR_CREATE_BENEFIT:-0}" GMF_PRODUCT="${POLAR_PRODUCT_ID:-}" \
GMF_UA="$APP_SLUG-release/1.0" python3 -I - <<'PY'
import base64, hashlib, json, os, sys, urllib.error, urllib.request
E = os.environ
API, UA = E["GMF_API"], E["GMF_UA"]
# Buyers see which version they get. Polar caps it at 42 characters: shorten
# the name, never the version.
_tail = f" {E['GMF_VERSION']} Installer"
_name = E['GMF_APP'] if len(E['GMF_APP']) + len(_tail) <= 42 else E['GMF_APP'][: max(1, 41 - len(_tail))].rstrip() + "…"
LABEL = (_name + _tail)[:42]

def api(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {E['GMF_TOKEN']}", "Content-Type": "application/json",
                 "User-Agent": UA})   # Cloudflare 403s Python's default UA (error 1010)
    try:
        with urllib.request.urlopen(req) as r: return json.load(r)
    except urllib.error.HTTPError as e:
        sys.exit(f"error: {method} {path} -> HTTP {e.code}\n{e.read().decode(errors='replace')[:800]}")

path = E["GMF_FILE"]
data = open(path, "rb").read()
size = len(data)
sha = base64.b64encode(hashlib.sha256(data).digest()).decode()

# 1. chunk_end is EXCLUSIVE: one part covers [0, size). No organization_id in
#    the body with an org token (422).
created = api("POST", "/v1/files/", {
    "service": "downloadable", "name": os.path.basename(path),
    "mime_type": "application/octet-stream", "size": size, "version": E["GMF_VERSION"],
    "checksum_sha256_base64": sha,
    "upload": {"parts": [{"number": 1, "chunk_start": 0, "chunk_end": size, "checksum_sha256_base64": sha}]},
})
file_id, upload = created["id"], created["upload"]
part = upload["parts"][0]

# 2. Send EVERY header in part.headers verbatim: they are part of the
#    presigned signature (a missing one = 403 SignatureDoesNotMatch).
headers = dict(part.get("headers") or {}); headers.setdefault("User-Agent", UA)
try:
    with urllib.request.urlopen(urllib.request.Request(part["url"], data=data, method="PUT", headers=headers)) as r:
        etag = (r.headers.get("ETag") or "").strip('"')
except urllib.error.HTTPError as e:
    sys.exit(f"error: storage PUT -> HTTP {e.code}: {e.read().decode(errors='replace')[:400]}")
if not etag: sys.exit("error: storage returned no ETag")

# 3. Finalize, or the file stays a stub and buyers see nothing.
done = api("POST", f"/v1/files/{file_id}/uploaded", {
    "id": upload["id"], "path": upload["path"],
    "parts": [{"number": 1, "checksum_etag": etag, "checksum_sha256_base64": sha}]})
if not done.get("is_uploaded"): sys.exit(f"error: Polar did not mark the file uploaded: {json.dumps(done)[:300]}")
print(f"    uploaded file {file_id}")

if E["GMF_CREATE"] == "1":
    b = api("POST", "/v1/benefits/", {"type": "downloadables", "description": LABEL,
                                      "properties": {"files": [file_id]}})
    product = api("GET", f"/v1/products/{E['GMF_PRODUCT']}")
    ids = [x["id"] for x in product.get("benefits", [])] + [b["id"]]
    api("POST", f"/v1/products/{E['GMF_PRODUCT']}/benefits", {"benefits": ids})   # FULL list
    print(f"\n  Created the installer benefit and attached it to the product.\n"
          f"  Put this in release.env:  POLAR_INSTALLER_BENEFIT_ID=\"{b['id']}\"")
    sys.exit(0)

# 4. The PATCH must resend "type"; properties.files is the FULL list (not an append).
updated = api("PATCH", f"/v1/benefits/{E['GMF_BENEFIT']}", {
    "type": "downloadables", "description": LABEL, "properties": {"files": [file_id]}})
# 5. Read back.
served = [f["id"] if isinstance(f, dict) else f for f in (updated.get("properties") or {}).get("files", [])]
if served != [file_id]:
    sys.exit(f"error: the benefit serves {served}, expected [{file_id}]. Check the benefit id.")
print(f"\n  OK: Polar now serves {os.path.basename(path)} as '{LABEL}'")
PY
