# Pocket ID gateway candidate for one browser route

This directory holds an offline candidate for moving **one** Authentik ForwardAuth
route, `anime.saldivar.io` (catalog key `animearr`), to Pocket ID through
oauth2-proxy. Nothing here is wired in: no catalog, renderer or delivery module
reads this directory, Authentik keeps gating every route listed in
`authentikRollout.protectedRoutes`, and `test_gateway.rb` fails if either fact
changes without this README being revised. There is no image digest, secret value
or live command in this directory. The parent [Pocket ID README](../README.md)
states that its setup "is not authority to migrate clients, change ForwardAuth or
place a gateway in front of existing apps"; this candidate does not change that.

## Why this route

Constraints were read from `traefik-routes/catalog.nix`, `traefik-routes/render.nix`,
`manifests/authentik.yaml`, `manifests/node-services.yaml` and the
[Authentik runbook](../../../../../../docs/runbooks/minas-tirith/authentik.md):

- `animearr` is an accepted Authentik candidate and is protected today, so the
  ingress baseline already expects a `302` to an identity host for it.
- It is **not** in `legacyBasicAuthFallbackRoutes`: Sonarr's own forms login stays
  on behind the edge gate. A gateway fault therefore exposes a login page, not an
  application. Scrutiny and Beszel have no login of their own and Beszel trusts
  the `X-authentik-email` header, so neither is a first candidate.
- One host, no path allowlist, no exclusions, no `serversTransport`, no route
  middlewares, and no `intercept_header_auth` exception in its Authentik provider.
- Its only browser clients are people; ARR-to-ARR and Maintainerr traffic uses
  cluster DNS and never crosses Traefik. Phone clients are out of scope by design.

## Design

| Piece | File | Role |
| --- | --- | --- |
| Gateway workload | `oauth2-proxy.yaml.in` | oauth2-proxy in namespace `pocket-id`, one replica on Minas, non-root, read-only root, default-deny plus three exact NetworkPolicies. |
| Renderer | `render.rb` | Substitutes the one image token after validating `quay.io/oauth2-proxy/oauth2-proxy:vX.Y.Z[-alpine]@sha256:<64 hex>`. Emits nothing on invalid input. |
| Traefik gate | `traefik-gate.yml` | `pocket-gate-animearr` ForwardAuth middleware, the ungated `/oauth2/` router on the host at priority 10000, and the gateway service. |
| Expected route | `k8s-animearr.candidate.yml` | What `render.nix` must emit for `animearr` once it carries `pocket-gate-animearr@file` instead of `authentik-forward-auth@file`. Byte-derived from the template in the test. |
| Contract | `test_gateway.rb` | Offline checks, including rejection of unsafe mutations. |

Request flow after integration: Traefik's `k8s-animearr` router calls the gateway's
proxy handler through ForwardAuth. Without a valid session the gateway answers
`302` to `https://id.saldivar.io/authorize` and Traefik returns that to the
browser. The callback, start and sign-out paths under `/oauth2/` on the same host
reach the gateway directly. On a valid session the static upstream answers `202`
and Traefik forwards the request to Sonarr with no identity headers.

Server-side OIDC calls use `https://id.saldivar.io` through the existing
private issuer proxy. The Pod maps this name to `10.43.0.42` and may reach
only the issuer Pods on TCP 8443. Verify the certificate, issuer, fixed Service
address and endpoint paths before enrollment. Require the dedicated Pocket ID group
`gateway-animearr`, enforced both on the Pocket ID client and by `--allowed-group`.
Session state is a host-only `__Host-` cookie; the gateway shares nothing with
other hosts and trusts forwarded headers from Traefik only, which the ingress
policy makes the sole peer.

## Exact prerequisites, none satisfied by this directory

1. **Image pin.** Resolve the digest of the chosen `quay.io/oauth2-proxy/oauth2-proxy`
   release tag from the registry, record tag and digest in the delivery change, and
   confirm every flag in `oauth2-proxy.yaml.in` appears in that binary's `--help`.
   The renderer checks format only.
2. **Pocket ID client.** Confidential client, exactly one callback
   `https://anime.saldivar.io/oauth2/callback`, PKCE enabled, access restricted to
   a new group `gateway-animearr` that starts with no members. Confirm through the
   public discovery document that `authorization_endpoint` is `/authorize` and that
   `token_endpoint`, `jwks_uri` and `userinfo_endpoint` are the three paths in the
   manifest. Confirm an ID token for this client carries `email` and `groups`.
3. **Runtime Secret.** `pocket-id/gateway-animearr-oidc` with keys `client-id`,
   `client-secret` and `cookie-secret` (32 random bytes, base64). Deliver it the
   way `komga-oidc` is delivered: prefixed keys `gateway_animearr_oidc_*` in
   `secrets/household.yaml`, an application entry in
   `hosts/nixos/pelargir/secrets/household.nix` behind a new release gate that
   defaults to `false`, and both applier callers reading that gate. Values stay
   out of git, the Nix store, arguments and logs.
4. **Application login.** Confirm in Sonarr that authentication is Forms and
   required for all requests. Without it the route is not low risk.
5. **Pocket ID state.** The [parent README](../README.md) steps are complete: two
   administrators with tested passkeys, verified restore, signup disabled.
6. **Baseline.** Prepare the ingress baseline line for `anime.saldivar.io` to read
   `302  id.saldivar.io` in the same change as the route switch.

## Integration, as separate reviewed changes

Each step is its own PR under the [deploy rules](../../../../../../AGENTS.md):
master only, Pelargir before Minas, `kubectl diff` empty for `manifests/traefik.yaml`.

1. **Pelargir:** append the rendered gateway documents to the existing
   `minas-household-pocket-id.yaml` AddOn in `household/catalog.nix` behind the
   new release gate, exactly as `bookorbit-issuer.yaml` is appended. Never a new
   basename. Deliver the Secret. Wait for the Pod to be Ready and for its log to
   show the provider initialised with no discovery fetch.
2. **Minas:** render `traefik-gate.yml` as a managed file beside
   `k8s-authentik-gate.yml` in `render.nix` and `delivery.nix`; remove `"animearr"`
   from `authentikRollout.protectedRoutes`; give the `animearr` route
   `middlewares = [ "pocket-gate-animearr@file" ];`; update the baseline line; and
   update `test_existing_gate_is_kept_by_default_and_the_candidate_is_inert` to
   state the new wiring. Before switching, `nix build` the `animearr` route file and
   `diff` it against `k8s-animearr.candidate.yml`; it must be identical.
3. Leave the Authentik `provider-anime` application and outpost assignment in
   `manifests/authentik.yaml` until acceptance, so rollback is a one-line catalog
   revert. Removing them later is a Pelargir change on its own.

## Negative tests before acceptance

Run from outside the LAN after step 2, with no cookies unless stated. Every line
must hold; one failure means roll back.

- `GET https://anime.saldivar.io/` answers `302` with `Location` on
  `https://id.saldivar.io/authorize`, never `200`, never `auth.saldivar.io`.
- `GET https://anime.saldivar.io/api/v3/system/status` with no cookie answers the
  same `302`, not Sonarr's `401`.
- The same requests with forged `X-Auth-Request-Email`, `X-authentik-email` and
  a garbage `__Host-gateway-animearr` cookie still answer `302`.
- `GET /oauth2/callback?code=x&state=x` answers `403`, not `500` and not `302`
  into the application.
- A sign-in started with `rd=https://example.net/` ends on `anime.saldivar.io`.
- A passkey user outside `gateway-animearr` is refused by Pocket ID; if Pocket ID
  admits them, the gateway must still answer `403`. Both layers are required.
- `sonarr.saldivar.io`, `scrutiny.saldivar.io` and `traefik.saldivar.io` still
  redirect to `auth.saldivar.io`; the ingress acceptance run is green against the
  updated baseline.
- While the gateway Pod is not Ready, the route answers `5xx`, never `200`.
- From an unrelated namespace, TCP 4180 on the gateway and TCP 1411 on Pocket ID
  are refused.

Positive acceptance: a member of the group signs in with a passkey, lands on the
requested deep link, Sonarr's own login then appears and works, the SignalR
connection stays up, sign-out at `/oauth2/sign_out` makes the next request `302`
again, and the Sonarr main instance is unaffected.

## Rollback

Re-add `"animearr"` to `protectedRoutes`, drop its `middlewares` line, restore the
baseline line and rebuild Minas from master. The route file returns to
`authentik-forward-auth@file`; the Authentik provider was never removed. The
gateway documents, Secret and Pocket ID client may stay in place, closed by
emptying the group. Never `kubectl scale` the gateway or delete the AddOn.

## Offline checks and limits

```sh
ruby hosts/nixos/minas-tirith/household/pocket-id/gateway/test_gateway.rb
ruby hosts/nixos/minas-tirith/household/pocket-id/gateway/render.rb --image "$OAUTH2_PROXY_IMAGE"
```

The tests parse the rendered YAML and the two Traefik candidates, derive the host,
namespace, port and candidate lists from `catalog.nix`, the issuer from
`release.nix`, the endpoint paths from `bookorbit-issuer.yaml`, and the route file
from the template in `render.nix`. They prove scope, isolation, hardening, exact
flags, secret references, gate shape and that unsafe mutations are rejected.

They do not prove the image exists, that the pinned binary accepts these flags,
Pocket ID's endpoint paths or claims, Traefik's handling of the ForwardAuth `302`,
CNI enforcement, or any live behaviour. Those belong to the controller's flake
checks, closure comparison and the live tests above.
