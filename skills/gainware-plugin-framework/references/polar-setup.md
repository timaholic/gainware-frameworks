# Polar.sh: the store (one-time setup)

Polar (polar.sh) is a **merchant of record**: it runs checkout, charges the
card, handles sales tax/VAT worldwide, emails the receipt, issues license
keys, enforces seat limits, and gives customers a portal to find keys,
download installers and free seats. The developer runs **no server and no
database**, and the plugin ships **no secret**.

Fees change. Check polar.sh/pricing before setting a price.

## Concepts

| Polar thing | What it is for a plugin |
|---|---|
| Organization | the developer's store. Its **Organization ID** (a UUID) is public and goes into the plugin. |
| Product | what is sold: one-time ("lifetime license") or a subscription |
| Benefit: **License Keys** | each purchase grants a key with an **activation limit** (seats = computers) |
| Benefit: **File Downloads** | the installer buyers can download from their portal |
| Checkout link | the "Buy" URL the plugin and website open (`https://buy.polar.sh/polar_cl_…`) |
| Customer portal | `https://polar.sh/<org-slug>/portal`: email login, keys, seats, downloads |
| Organization Access Token | `polar_oat_…`, for the developer's **scripts only**. Never in the plugin. |

## 0. Sandbox first

`sandbox.polar.sh` is a separate copy of Polar with its own accounts, org ids
and test cards (4242 4242 4242 4242, any future date, any CVC). Set it up
there first, run the test matrix below, then repeat in production. With
`POLAR_ENV=sandbox` in `release.env` (and `sandbox = true` in the plugin's
`PolarConfig`), the plugin and scripts use
`sandbox-api.polar.sh`. **Sandbox and production org ids differ.** Release
builds must carry the production values.

## 1. Create the organization (browser)

Sign up at polar.sh → create an organization (its slug becomes the portal
URL) → complete payout setup (Stripe Connect) so sales can be paid out. The
**Organization ID** is in Settings → General. Put it in `release.env` as
`POLAR_ORG_ID`.

If computer use is available, offer to do these clicks with the developer
watching. The developer signs in themselves.

## 2. Create the product: dashboard or API

**Dashboard:** Products → New Product → name, price, one-time or recurring →
Benefits → **+ License Keys**:
- **Activation limit**: e.g. 2 or 3 (laptop + studio Mac). Every
  format and every DAW on one computer shares ONE seat. Customers free seats
  themselves, so it is a working set, not a lifetime total.
- **Allow customers to deactivate** (customer admin): on.
- **Expiry**: none for a perpetual license.
- **Prefix** (optional): e.g. `MYPLUG`.

Then copy the product's **checkout link** (Checkout Links → New).

**API (scripted):** create an Organization Access Token (Settings →
Developers → New Token) with scopes `products:read products:write
benefits:read benefits:write checkout_links:read checkout_links:write
files:read files:write`. Save it where the scripts look, **without pasting it
into the chat**: the developer runs
`pbpaste > .polar-token && chmod 600 .polar-token` after copying it (the
`.gitignore` snippet already excludes `.polar-token`). Then:

```sh
packaging/polar-setup.sh --name "My Plugin" --price-cents 4900 --seats 2 --prefix MYPLUG --dry-run
packaging/polar-setup.sh --name "My Plugin" --price-cents 4900 --seats 2 --prefix MYPLUG
```

It prints `POLAR_PRODUCT_ID`, `POLAR_ACCEPTED_BENEFIT_IDS` and
`POLAR_CHECKOUT_URL` for `release.env`. If Polar's API rejects a field (it
evolves), check polar.sh/docs/api-reference and fall back to the dashboard.

## 3. Fill release.env (public values only)

```sh
POLAR_ENV="production"
POLAR_ORG_ID="<organization uuid>"
POLAR_PRODUCT_ID="<product uuid>"
POLAR_CHECKOUT_URL="https://buy.polar.sh/polar_cl_..."
POLAR_PORTAL_URL="https://polar.sh/<org-slug>/portal"
POLAR_ACCEPTED_BENEFIT_IDS="<license benefit uuid>"   # needed when the org sells more than one product
```

These go into the plugin's `PolarConfig` (see plugin-licensing.md). The
license check turns on only when the org id is set. Until then every build
runs unlocked.

## Installer downloads

Buyers expect a download link in their receipt and portal. A File Downloads
benefit can't be created empty, so the first upload creates it:

```sh
POLAR_CREATE_BENEFIT=1 packaging/polar-upload.sh   # uploads the .pkg, creates + attaches the benefit
# → put the printed id in release.env: POLAR_INSTALLER_BENEFIT_ID
```

After that, `publish-plugin.sh` runs `polar-upload.sh` each release (when
`POLAR_INSTALLER_BENEFIT_ID` is set): it uploads the new `.pkg` and points the benefit at it. **Past
buyers' portals update too.** The benefit's label becomes
"<Product> <version> Installer".

Polar file-API traps (all handled in `polar-upload.sh`):

| Trap | Symptom |
|---|---|
| `chunk_end` is **exclusive** (`[0, size)`) | 400 or a truncated file |
| dropping any header from `part.headers` on the storage PUT | 403 SignatureDoesNotMatch |
| skipping `POST /v1/files/{id}/uploaded` | the file never appears for buyers |
| PATCH without `"type": "downloadables"` | 422 |
| `properties.files` is the FULL list, not an append | the old file is still served |
| `organization_id` in a create/PATCH body with an org token | 422 |
| Python's default `User-Agent` | Cloudflare 403, `error code: 1010` |

## Test matrix (sandbox, before the first real sale)

| # | Do | Expect |
|---|---|---|
| 1 | Buy with the test card, paste the key into the plugin, Activate | unlocked; the portal shows 1 seat used with this Mac's name |
| 1b | Open the OTHER formats (VST3 after AU) and a second DAW | unlocked, no second seat used (a plugin that was already open unlocks when its editor is reopened) |
| 2 | Turn Wi-Fi off, reopen the DAW session | still unlocked, no delay, no audio dropout |
| 3 | Activate on more Macs than the limit | "Every seat on this license is in use…" |
| 4 | Deactivate This Mac, activate on another | works |
| 5 | Refund the order with benefits revoked (or revoke the key), reopen the session online | the running session continues; the NEXT load locks with "no longer active" |
| 6 | Release this Mac's seat from the portal, reload | locks at the next load: "activation was released" |
| 7 | Type the key in lower case | activates (upper-case retry) |
| 8 | A key from another product in the org | "for a different product", no seat used |
| 9 | A typo | "wasn't found", no seat used |

## Support answers

- **Lost key:** the customer portal (email login) lists every key and
  download. Or Polar dashboard → Customers.
- **New Mac / dead Mac:** free the seat in the portal, or Deactivate This Computer
  in the plugin's license panel.
- **Refund:** issue it in Polar and tick **revoke the customer's benefits**
  (a refund alone may leave the key active), or revoke the key itself under
  the customer's license keys. The plugin locks at its next load after it
  comes online.
- **"Will it work offline?"** Yes, after one activation online, for 30 days
  between checks (`offlineGraceMs` in `PolarLicense.h`).
