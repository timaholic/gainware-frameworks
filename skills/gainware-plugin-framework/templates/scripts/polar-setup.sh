#!/usr/bin/env bash
# polar-setup.sh: create the Polar.sh product, its license-key benefit and a
# checkout link through Polar's API, then print the PUBLIC values for
# release.env. One time per product. (You can also click all of this in the
# Polar dashboard; see references/polar-setup.md.)
#
#   packaging/polar-setup.sh --name "My Plugin" --price-cents 4900 --seats 2 --prefix MYPLUG --dry-run
#   packaging/polar-setup.sh --name "My Plugin" --price-cents 4900 --seats 2 --prefix MYPLUG
#
# Options:
#   --name N            product name shown at checkout
#   --price-cents C     one-time price in cents (4900 = $49.00)
#   --currency usd      price currency (default usd)
#   --monthly|--yearly  a subscription instead of a one-time purchase
#   --seats N           Macs per license key (plugins: 2-3 is usual) (activation limit), default 2
#   --prefix P          license-key prefix, e.g. MYPLUG (keys look like MYPLUG-XXXX-...)
#   --description D     product description
#   --dry-run           print the requests, send nothing
#
# Auth: an Organization Access Token (polar_oat_...), never shipped in the app.
# Create it: Polar dashboard > Settings > Developers > New Token, with scopes
#   products:read products:write benefits:read benefits:write
#   checkout_links:read checkout_links:write files:read files:write
# then EITHER export POLAR_ACCESS_TOKEN=... OR save it to <project>/.polar-token
# (git-ignored, chmod 600). POLAR_ENV=sandbox in release.env uses the sandbox.
source "$(dirname "$0")/lib.sh"

NAME="" PRICE="" CURRENCY="usd" INTERVAL="" SEATS=2 PREFIX="" DESC="" DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="$2"; shift 2 ;;
    --price-cents) PRICE="$2"; shift 2 ;;
    --currency) CURRENCY="$2"; shift 2 ;;
    --monthly) INTERVAL=month; shift ;;
    --yearly) INTERVAL=year; shift ;;
    --seats) SEATS="$2"; shift 2 ;;
    --prefix) PREFIX="$2"; shift 2 ;;
    --description) DESC="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    *) die "unknown option $1 (see the header of this script)" ;;
  esac
done
[ -n "$NAME" ] && [ -n "$PRICE" ] || die "--name and --price-cents are required"

TOKEN="${POLAR_ACCESS_TOKEN:-}"
[ -z "$TOKEN" ] && [ -f "$ROOT/.polar-token" ] && TOKEN="$(tr -d '[:space:]' < "$ROOT/.polar-token")"
[ -n "$TOKEN" ] || [ "$DRY" = 1 ] || die "no Polar token: export POLAR_ACCESS_TOKEN or create .polar-token (see this script's header)"
git -C "$ROOT" check-ignore -q .polar-token 2>/dev/null || warn ".polar-token is NOT git-ignored in this repo. Add it to .gitignore now."

API="https://api.polar.sh"; [ "${POLAR_ENV:-production}" = "sandbox" ] && API="https://sandbox-api.polar.sh"

GMF_TOKEN="$TOKEN" GMF_API="$API" GMF_NAME="$NAME" GMF_PRICE="$PRICE" GMF_CURRENCY="$CURRENCY" \
GMF_INTERVAL="$INTERVAL" GMF_SEATS="$SEATS" GMF_PREFIX="$PREFIX" GMF_DESC="$DESC" GMF_DRY="$DRY" \
GMF_UA="$APP_SLUG-release/1.0" python3 -I - <<'PY'
import json, os, sys, urllib.error, urllib.request

def short(text, n=42):
    """Polar caps benefit descriptions at 42 characters."""
    return text if len(text) <= n else text[: n - 1].rstrip() + "…"
E = os.environ
API, TOKEN, DRY = E["GMF_API"], E.get("GMF_TOKEN", ""), E["GMF_DRY"] == "1"

def call(method, path, body=None):
    if DRY:
        print(f"DRY {method} {API}{path}\n{json.dumps(body, indent=2)}\n"); return {"id": f"<{path.strip('/').split('/')[1]}-id>", "url": "<checkout-url>"}
    req = urllib.request.Request(API + path, method=method, data=json.dumps(body).encode() if body is not None else None,
        headers={"Authorization": f"Bearer {TOKEN}", "Content-Type": "application/json",
                 # Polar sits behind Cloudflare, which blocks Python's default
                 # User-Agent ("error code: 1010"). Always send a real one.
                 "User-Agent": E["GMF_UA"]})
    try:
        with urllib.request.urlopen(req) as r: return json.load(r)
    except urllib.error.HTTPError as e:
        sys.exit(f"error: {method} {path} -> HTTP {e.code}\n{e.read().decode(errors='replace')[:800]}\n"
                 "(403 insufficient_scope = the token lacks a scope listed in this script's header)")

price = {"amount_type": "fixed", "price_amount": int(E["GMF_PRICE"]), "price_currency": E["GMF_CURRENCY"]}
product = call("POST", "/v1/products/", {
    "name": E["GMF_NAME"],
    "description": E["GMF_DESC"] or None,
    "recurring_interval": E["GMF_INTERVAL"] or None,   # None = one-time purchase
    "prices": [price],
})
# NOTE: never send organization_id in a create body with an org token (422).
benefit = call("POST", "/v1/benefits/", {
    "type": "license_keys",
    "description": short(f"{E['GMF_NAME']} License"),   # Polar allows 42 characters
    "properties": {
        "prefix": E["GMF_PREFIX"] or None,
        "expires": None,                                   # perpetual keys
        "activations": {"limit": int(E["GMF_SEATS"]), "enable_customer_admin": True},
        "limit_usage": None,
    },
})
# benefits is the FULL list the product grants, not an append.
call("POST", f"/v1/products/{product['id']}/benefits", {"benefits": [benefit["id"]]})
link = call("POST", "/v1/checkout-links/", {
    "payment_processor": "stripe",
    "label": E["GMF_NAME"],
    "products": [product["id"]],
    "allow_discount_codes": True,
})
print("\nCreated. Put these PUBLIC values in release.env:\n")
print(f'POLAR_PRODUCT_ID="{product["id"]}"')
print(f'POLAR_ACCEPTED_BENEFIT_IDS="{benefit["id"]}"')
print(f'POLAR_CHECKOUT_URL="{link.get("url", "")}"')
print("\nPOLAR_ORG_ID: Polar dashboard > Settings > General (Organization ID).")
print("POLAR_PORTAL_URL: https://polar.sh/<your-org-slug>/portal (sandbox: https://sandbox.polar.sh/<slug>/portal)")
PY
