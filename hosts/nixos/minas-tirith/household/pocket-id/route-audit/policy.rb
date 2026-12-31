# Review policy, deliberately independent of the rollout switches. Changes to
# protection or newly added routers require classification before an audit passes.
module RoutePolicy
  GROUPS = [
    [%w[sonarr radarr lidarr animearr prowlarr], true, 'api-key-clients',
     'ARR APIs/indexers and automation may send API keys without browser cookies; preserve native authentication, review each external client.'],
    [%w[deluge-vpn deluge-books gluetun], true, 'download-rpc',
     'Download WebUI RPC/API sessions and automation can break on redirects; retain native login and test JSON/RPC responses.'],
    [%w[maintainerr], true, 'browser-and-api',
     'Exercise browser API calls and integrations; no acceptable native fallback when the edge gate is removed.'],
    [%w[scrutiny], true, 'collector-api',
     'No native login. Keep the public dashboard gated; collectors use the separate tailnet path, never a blanket public API bypass.'],
    [%w[beszel], true, 'trusted-header-and-streams',
     'Identity depends on X-authentik-email and the mTLS backend gate; a replacement must preserve verified identity, strip spoofed headers, and test streams.'],
    [%w[opencode], true, 'shell-api-and-streams',
     'Shell-capable API, CLI and streaming clients need review; keep native password plus the edge gate.'],
    [%w[bigcapital bigcapital-api], true, 'accounting-api',
     'SPA and /api share the gate plus native login; test Accounting users and administrator access separately, including denied users.'],
    [%w[plex], false, 'native-plex',
     'Preserve Plex accounts, tokens, devices and playback. Anonymous root 401 is expected; no browser gateway redirect.'],
    [%w[kavita komga audiobookshelf bookorbit readmeabook shelfmark], false, 'native-reader',
     'Preserve reader/request-app login and any configured OIDC, OPDS, mobile, token, download and playback flows; do not add an edge login.'],
    [%w[jellyfin overseerr tautulli wrapperr tracearr], false, 'native-media',
     'Preserve application/Plex-linked login, API tokens and media clients; test applicable native login and playback flows.'],
    [%w[nextcloud immich], false, 'native-sync',
     'Preserve native login, mobile uploads and DAV/sync clients; interactive edge redirects break machine traffic.'],
    [%w[authentik pocket-id], false, 'identity-endpoint',
     'Identity login, discovery and callbacks must remain reachable without a recursive edge gate. Pocket ID is an OIDC issuer, not a ForwardAuth replacement by itself.'],
    [%w[pin-collector dungeon-scriber], false, 'native-application-api',
     'Preserve application authentication, tokens, streaming/uploads and existing path restrictions.'],
    [%w[pin-collector-website dungeon-scriber-website], false, 'public-static',
     'Preserve public front pages and disjoint path rules.'],
    [%w[bigcapital-files], false, 'signed-object-api',
     'Keep the bucket route ungated: server uploads lack browser cookies and downloads use expiring signed URLs. Preserve bucket-only rules and path traversal rejection.']
  ].freeze

  ROUTES = GROUPS.each_with_object({}) do |(names, gated, hazard, guidance), result|
    names.each { |name| result[name] = { 'gated' => gated, 'hazard' => hazard, 'guidance' => guidance } }
  end.freeze

  DASHBOARD = {
    'gated' => true, 'hazard' => 'operator-dashboard-api',
    'guidance' => 'Gate both /dashboard/ and /api; test anonymous denial and authorized JSON/API access, not only the HTML page.'
  }.freeze
end
