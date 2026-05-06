# grafana-orgswitch-repro

Minimal reproduction for https://github.com/grafana/grafana/pull/120942.

## What this reproduces

When Grafana is configured for **header-mode JWT auth** (`auth.jwt.header_name`)
and the JWT header is injected on every upstream request — typical of a
gateway like Teleport app access in front of Grafana — navigating to
`/?orgId=N` issues a `302 Found` redirect that should not exist.

Two bugs combine to cause this:

1. `pkg/services/authn/authnimpl/service.go::orgIDFromQuery` reads only
   `?targetOrgId`, never `?orgId`. The Grafana frontend (and any normal
   browser navigation) sends `?orgId`, so `r.OrgID` is `0` for those
   requests.
2. `pkg/services/authn/clients/jwt.go` does not propagate `r.OrgID` to
   `id.OrgID`. Even with #1 fixed, the identity has no requested org, so
   `OrgRedirect` sees `urlOrgId != ctx.OrgID`, calls `userSvc.Update` to
   set the user's default org, and issues a 302.

In this minimal local repro the bug surfaces as **one** 302 per fresh
cross-org navigation: `OrgRedirect` updates the user's default org, the
next request resolves the identity to that newly-set default, and the
loop terminates after one cycle. In production setups the same defect
compounds into the infinite redirect loop reported in the PR, because:

- A real browser fires several parallel requests for a single page load
  (`/`, `/api/dashboards`, `/api/folders`, etc.) — they race against
  `userSvc.Update` so each can re-trigger the 302.
- `auth.jwt.cache_ttl > 0` (default 60m) means JWT auth caches the
  identity with `OrgID = 0`, so even after the user's default org is
  updated in the DB, the cached identity keeps producing mismatches.
- Multi-replica DB setups can serve stale `last_used_org_id` reads.

The PR fixes the bug at the source: `id.OrgID = r.OrgID` makes
`OrgRedirect` see a match on the very first request, so the 302 never
fires regardless of caching or race timing.

## Why the original reviewer setup didn't reproduce it

`url_login = true` + `?auth_token=` hides the bug because:

- The first request authenticates and Grafana sets `grafana_session`.
- Subsequent navigations from inside Grafana's UI don't carry `auth_token`
  in the URL and there is no `header_name` configured, so the JWT client
  short-circuits and the cookie wins.

In header-mode behind a gateway (Teleport, oauth2-proxy with header
forwarding, custom proxies), the JWT header is present on every upstream
request, so JWT auth runs every time and the cookie is bypassed. This
repro uses `curl` without a cookie jar to mimic that exact behaviour.

## Running

```sh
docker compose up -d --build
./repro.sh
```

Expected output on `grafana/grafana:13.0.1` (default image, contains the
bugs):

```
----- redirect chain -----
< HTTP/1.1 302 Found
< Location: /?orgId=3
< HTTP/1.1 200 OK
--------------------------
```

## Verifying the fix

The PR branch lives at `QuentinBisson/grafana-upstream:fix/jwt-org-switching`
(head of grafana#120942). Build a Grafana image from it and re-run:

```sh
git clone https://github.com/QuentinBisson/grafana-upstream.git
( cd grafana-upstream && git checkout fix/jwt-org-switching && make build-docker-full )

# point the compose stack at whatever tag your local build produced
GRAFANA_IMAGE=grafana/grafana:dev docker compose up -d --force-recreate grafana
./repro.sh
```

Expected output on the PR branch:

```
----- redirect chain -----
< HTTP/1.1 200 OK
--------------------------
```

If you don't want a full image build, the changeset is four lines in two
Go files (`pkg/services/authn/authnimpl/service.go` and
`pkg/services/authn/clients/jwt.go`) — you can patch your existing dev
build and re-run `./repro.sh` against it.

## Layout

- `docker-compose.yml`     — Grafana + a tiny JWK issuer (file-based JWKS via shared volume)
- `issuer/`                — Go binary, mints RS256 JWTs, writes JWKS for Grafana to read
- `repro.sh`               — bootstraps two orgs, mints a token, drives the curl

## Safety notes

This is a **local-only** test stack. Specifically:

- The token issuer accepts `?user=&groups=` from any caller and mints a
  signed JWT for that identity. Combined with Grafana's `auto_sign_up`,
  anyone able to reach the issuer can authenticate as any user.
- Grafana is launched with the default `admin:admin` credential.

Both ports (`3000` and `8080`) are bound to `127.0.0.1` only so they are
not reachable from your network. Do not change those bindings or run
this stack on a shared host without further isolation.

## License

Apache 2.0 — see `LICENSE`.
