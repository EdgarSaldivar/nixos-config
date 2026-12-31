#!/usr/bin/env ruby
# Offline, standard-library tests. No external gems, Nix, network, or cluster.
# Route, middleware and endpoint constraints are read from the repository files
# that own them, so a drift in any of them fails here before it reaches a host.
require 'minitest/autorun'
require 'yaml'
require 'open3'
require 'rbconfig'
require_relative 'render'

class PocketIDGatewayTest < Minitest::Test
  MINAS = File.expand_path('../../..', __dir__)
  POCKET = File.expand_path('..', __dir__)
  ROUTE = 'animearr'.freeze
  GATEWAY = 'gateway-animearr'.freeze
  GATE = 'pocket-gate-animearr'.freeze
  GROUP = 'gateway-animearr'.freeze
  SECRET = 'gateway-animearr-oidc'.freeze
  # Synthetic fixture: format only. It is not a pin and must never be deployed.
  IMAGE = "quay.io/oauth2-proxy/oauth2-proxy:v0.0.0@sha256:#{'0' * 64}".freeze
  POCKET_ID = 'https://id.saldivar.io'.freeze
  GATEWAY_URL = "http://#{GATEWAY}.pocket-id.svc.cluster.local:4180".freeze

  def self.read(*parts)
    File.read(File.join(*parts))
  end

  # ── repository-derived constraints ──────────────────────────────────────────
  CATALOG = read(MINAS, 'traefik-routes', 'catalog.nix')
  RENDER = read(MINAS, 'traefik-routes', 'render.nix')
  RELEASE = read(POCKET, '..', 'release.nix')
  ISSUER = RELEASE[/issuer = "([^"]+)";/, 1].freeze
  ROUTE_BLOCK = CATALOG[/\n    #{ROUTE} = \{\n(.*?)\n    \};/m, 1].freeze
  HOST = ROUTE_BLOCK[/hosts = \[ "([^"]+)" \];/, 1].freeze
  NAMESPACE = ROUTE_BLOCK[/namespace = "([^"]+)";/, 1].freeze
  PORT = ROUTE_BLOCK[/port = ([0-9]+);/, 1].freeze

  def list(source, name)
    source[/#{name} = \[\n(.*?)\n  *\];/m, 1].scan(/"([^"]+)"/).flatten
  end

  def documents
    YAML.load_stream(PocketIDGateway.render(IMAGE))
  end

  def gate
    YAML.safe_load(self.class.read(__dir__, 'traefik-gate.yml'))
  end

  def route_text
    self.class.read(__dir__, 'k8s-animearr.candidate.yml')
  end

  def object(docs, kind, name)
    docs.find { |doc| doc['kind'] == kind && doc.dig('metadata', 'name') == name } ||
      flunk("missing #{kind}/#{name}")
  end

  def pod(docs)
    object(docs, 'Deployment', GATEWAY).fetch('spec').fetch('template').fetch('spec')
  end

  def container(docs)
    pod(docs).fetch('containers').fetch(0)
  end

  def flags(docs)
    args = container(docs).fetch('args')
    assert args.all? { |arg| arg.is_a?(String) && arg.match?(/\A--[a-z][a-z0-9-]*=\S.*\z/) }, 'every arg is --flag=value'
    pairs = args.map { |arg| arg.delete_prefix('--').split('=', 2) }
    assert_equal pairs.length, pairs.map(&:first).uniq.length, 'no flag is repeated'
    pairs.to_h
  end

  def expected_flags
    {
      'http-address' => '0.0.0.0:4180',
      'reverse-proxy' => 'true',
      'upstream' => 'static://202',
      'provider' => 'oidc',
      'oidc-issuer-url' => ISSUER,
      'skip-oidc-discovery' => 'true',
      'login-url' => "#{ISSUER}/authorize",
      'redeem-url' => "#{POCKET_ID}/api/oidc/token",
      'oidc-jwks-url' => "#{POCKET_ID}/.well-known/jwks.json",
      'profile-url' => "#{POCKET_ID}/api/oidc/userinfo",
      'client-secret-file' => "/run/secrets/#{GATEWAY}/client-secret",
      'redirect-url' => "https://#{HOST}/oauth2/callback",
      'scope' => 'openid email profile groups',
      'code-challenge-method' => 'S256',
      'email-domain' => '*',
      'oidc-groups-claim' => 'groups',
      'allowed-group' => GROUP,
      'skip-provider-button' => 'true',
      'whitelist-domain' => HOST,
      'cookie-name' => "__Host-#{GATEWAY}",
      'cookie-secure' => 'true',
      'cookie-httponly' => 'true',
      'cookie-samesite' => 'lax',
      'cookie-expire' => '12h',
      'silence-ping-logging' => 'true'
    }
  end

  def probe(path = '/ping')
    { 'path' => path, 'port' => 'http', 'httpHeaders' => [{ 'name' => 'Host', 'value' => HOST }] }
  end

  def check_contract(docs)
    assert_equal [
      ['networking.k8s.io/v1', 'NetworkPolicy', 'gateway-animearr-ingress'],
      ['networking.k8s.io/v1', 'NetworkPolicy', 'gateway-animearr-egress'],
      ['networking.k8s.io/v1', 'NetworkPolicy', 'pocket-id-gateway-animearr-ingress'],
      ['v1', 'Service', GATEWAY],
      ['apps/v1', 'Deployment', GATEWAY]
    ], docs.map { |d| [d['apiVersion'], d['kind'], d.dig('metadata', 'name')] }
    assert docs.all? { |d| d.dig('metadata', 'namespace') == 'pocket-id' }, 'everything lives in pocket-id'
    assert docs.none? { |d| d['kind'] == 'Secret' }, 'no literal Secret'

    labels = { 'app' => GATEWAY }
    traefik = { 'namespaceSelector' => { 'matchLabels' => { 'kubernetes.io/metadata.name' => 'traefik' } },
                'podSelector' => { 'matchLabels' => { 'app' => 'traefik' } } }
    assert_equal({ 'podSelector' => { 'matchLabels' => labels }, 'policyTypes' => ['Ingress'],
                   'ingress' => [{ 'from' => [traefik], 'ports' => [{ 'protocol' => 'TCP', 'port' => 4180 }] }] },
                 object(docs, 'NetworkPolicy', 'gateway-animearr-ingress')['spec'])
    assert_equal({ 'podSelector' => { 'matchLabels' => labels }, 'policyTypes' => ['Egress'], 'egress' => [
                   { 'to' => [{ 'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit-issuer' } } }],
                     'ports' => [{ 'protocol' => 'TCP', 'port' => 8443 }] },
                 ] }, object(docs, 'NetworkPolicy', 'gateway-animearr-egress')['spec'])
    assert_equal({ 'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit-issuer' } }, 'policyTypes' => ['Ingress'],
                   'ingress' => [{ 'from' => [{ 'podSelector' => { 'matchLabels' => labels } }],
                                   'ports' => [{ 'protocol' => 'TCP', 'port' => 8443 }] }] },
                 object(docs, 'NetworkPolicy', 'pocket-id-gateway-animearr-ingress')['spec'])

    assert_equal({ 'type' => 'ClusterIP', 'selector' => labels,
                   'ports' => [{ 'name' => 'http', 'port' => 4180, 'targetPort' => 'http', 'protocol' => 'TCP' }] },
                 object(docs, 'Service', GATEWAY)['spec'])

    deployment = object(docs, 'Deployment', GATEWAY).fetch('spec')
    assert_equal 1, deployment['replicas']
    assert_equal({ 'type' => 'Recreate' }, deployment['strategy'])
    assert_equal({ 'matchLabels' => labels }, deployment['selector'])
    assert_equal labels, deployment.dig('template', 'metadata', 'labels')
    spec = pod(docs)
    assert_equal({ 'kubernetes.io/hostname' => 'minas-tirith' }, spec['nodeSelector'])
    assert_equal false, spec['automountServiceAccountToken']
    assert_equal false, spec['enableServiceLinks']
    assert_equal [{ 'ip' => '10.43.0.42', 'hostnames' => ['id.saldivar.io'] }], spec['hostAliases']
    %w[hostNetwork hostPID hostIPC initContainers ephemeralContainers].each { |key| refute spec.key?(key), key }
    assert_equal({ 'runAsNonRoot' => true, 'runAsUser' => 2000, 'runAsGroup' => 2000, 'fsGroup' => 2000,
                   'seccompProfile' => { 'type' => 'RuntimeDefault' } }, spec['securityContext'])
    assert_equal 1, spec['containers'].length
    c = container(docs)
    assert_equal IMAGE, c['image']
    assert_equal 'IfNotPresent', c['imagePullPolicy']
    %w[envFrom command lifecycle].each { |key| refute c.key?(key), key }
    assert_equal [{ 'name' => 'http', 'containerPort' => 4180, 'protocol' => 'TCP' }], c['ports']
    assert_equal({ 'allowPrivilegeEscalation' => false, 'readOnlyRootFilesystem' => true,
                   'capabilities' => { 'drop' => ['ALL'] } }, c['securityContext'])
    assert_equal expected_flags, flags(docs)
    assert_equal [
      { 'name' => 'OAUTH2_PROXY_CLIENT_ID',
        'valueFrom' => { 'secretKeyRef' => { 'name' => SECRET, 'key' => 'client-id', 'optional' => false } } },
      { 'name' => 'OAUTH2_PROXY_COOKIE_SECRET',
        'valueFrom' => { 'secretKeyRef' => { 'name' => SECRET, 'key' => 'cookie-secret', 'optional' => false } } }
    ], c['env']
    assert_equal [{ 'name' => 'oidc', 'mountPath' => "/run/secrets/#{GATEWAY}", 'readOnly' => true }], c['volumeMounts']
    assert_equal [{ 'name' => 'oidc', 'secret' => {
      'secretName' => SECRET, 'optional' => false, 'defaultMode' => 0o440,
      'items' => [{ 'key' => 'client-secret', 'path' => 'client-secret' }]
    } }], spec['volumes']
    %w[startupProbe readinessProbe livenessProbe].each do |name|
      assert_equal probe, c.dig(name, 'httpGet'), name
      assert_equal 5, c.dig(name, 'timeoutSeconds'), name
      refute c.fetch(name).key?('exec'), name
    end
    assert_equal({ 'requests' => { 'cpu' => '25m', 'memory' => '32Mi' },
                   'limits' => { 'cpu' => '250m', 'memory' => '128Mi' } }, c['resources'])
  end

  def check_gate(doc)
    http = doc.fetch('http')
    assert_equal %w[middlewares routers services], http.keys.sort
    assert_equal({ GATE => { 'forwardAuth' => {
      'address' => "#{GATEWAY_URL}/", 'trustForwardHeader' => false, 'authResponseHeaders' => []
    } } }, http['middlewares'])
    assert_equal({ "#{GATE}-oauth2" => {
      'rule' => "Host(`#{HOST}`) && PathPrefix(`/oauth2/`)", 'entryPoints' => ['https'],
      'priority' => 10000, 'service' => GATE
    } }, http['routers'])
    assert_equal({ GATE => { 'loadBalancer' => { 'servers' => [{ 'url' => GATEWAY_URL }] } } }, http['services'])
    refute_match(/authentik|basicAuth|errors|chain/i, doc.to_yaml)
  end

  def check_route(doc)
    router = doc.dig('http', 'routers', "k8s-#{ROUTE}")
    assert_equal "Host(`#{HOST}`)", router['rule']
    assert_equal ['https'], router['entryPoints']
    assert_equal 1, router['priority']
    assert_equal ["#{GATE}@file"], router['middlewares'], 'exactly one gate, the Pocket ID one'
    assert_equal({ "k8s-#{ROUTE}" => { 'loadBalancer' => { 'servers' => [
      { 'url' => "http://#{ROUTE}.#{NAMESPACE}.svc.cluster.local:#{PORT}" }
    ] } } }, doc.dig('http', 'services'))
  end

  # The renderer's template, with this route's values substituted, must equal the
  # committed candidate byte for byte: that is the diff the controller takes after
  # the catalog change.
  def expected_route_text
    marker = %q{pkgs.writeText "k8s-${name}.yml" ''}
    start = RENDER.index(marker) + marker.length + 1
    finish = RENDER.index("\n      ''", start)
    template = RENDER[start...finish] + "\n"
    template = template.gsub(/\$\{\n(?:.*\n)*?[ ]*\}/, '') # multi-line optional blocks: empty here
    {
      '${name}' => ROUTE,
      '${routeRule r}' => "Host(`#{HOST}`)",
      '${builtins.toJSON (effectiveMiddlewares name r)}' => "[\"#{GATE}@file\"]",
      '${r.scheme or "http"}' => 'http',
      '${r.serviceName or name}' => ROUTE,
      '${r.namespace}' => NAMESPACE,
      '${toString r.port}' => PORT
    }.each { |token, value| template = template.gsub(token, value) }
    refute_includes template, '${', 'render.nix grew an interpolation this derivation does not know'
    template.lines.map { |line| line.strip.empty? ? "\n" : line.delete_prefix('        ') }.join
  end

  def test_constraints_are_derived_from_the_repository
    assert_equal 'https://id.saldivar.io', ISSUER
    assert_equal 'anime.saldivar.io', HOST
    assert_equal 'media', NAMESPACE
    assert_equal '8989', PORT
    refute_match(/serviceName|middlewares|allowedPath|excludedPath|serversTransport|scheme/, ROUTE_BLOCK,
                 'the chosen route has no extra routing constraints')
    assert_includes list(CATALOG, 'authentikCandidateRoutes'), ROUTE
    refute_includes list(CATALOG, 'legacyBasicAuthFallbackRoutes'), ROUTE,
                    'low risk depends on the application keeping its own login behind the gate'
    assert_includes self.class.read(MINAS, 'traefik-hostnames.nix'), "\"#{HOST}\""
    pocket_service = YAML.load_stream(self.class.read(POCKET, 'pocket-id.yaml.in').sub('@@ISSUER_JSON@@', '""')).last
    assert_equal 1411, pocket_service.dig('spec', 'ports', 0, 'port')
    assert_equal 'pocket-id', pocket_service.dig('metadata', 'name')
  end

  def test_existing_gate_is_kept_by_default_and_the_candidate_is_inert
    assert_includes list(CATALOG, 'protectedRoutes'), ROUTE, 'Authentik still gates the route at HEAD'
    household = self.class.read(POCKET, '..', 'catalog.nix')
    refute_includes household, 'gateway', 'no catalog reads this directory yet'
    %w[catalog.nix render.nix delivery.nix].each do |file|
      refute_includes self.class.read(MINAS, 'traefik-routes', file), GATE
    end
    refute_includes RENDER, 'gateway'
  end

  def test_manifest_contract
    check_contract(documents)
  end

  def test_server_side_endpoints_match_the_issuer_proxy_allowlist
    issuer_proxy = self.class.read(POCKET, 'bookorbit-issuer.yaml')
    allowlisted = issuer_proxy.scan(/location = (\S+) \{/).flatten
    f = flags(documents)
    %w[redeem-url oidc-jwks-url profile-url].each do |flag|
      uri = URI.parse(f.fetch(flag))
      assert_equal 'https', uri.scheme
      assert_equal 'id.saldivar.io', uri.host
      assert_equal 443, uri.port
      assert_includes allowlisted, uri.path, flag
      assert_nil uri.query
    end
    assert_equal "#{ISSUER}/authorize", f['login-url'], 'login URL uses the public origin'
    assert_equal URI.parse(ISSUER).host, URI.parse(f['login-url']).host
  end

  def test_traefik_gate_candidate
    check_gate(gate)
    assert_equal 1, RENDER.scan('priority = 10000;').length, 'same precedence as authentik-callback'
  end

  def test_route_candidate_matches_the_renderer_template
    assert_equal expected_route_text, route_text
    check_route(YAML.safe_load(route_text))
    refute_includes route_text, 'authentik-forward-auth@file'
    refute_includes route_text, 'basic-auth@file'
  end

  def test_rejects_unpinned_or_foreign_images
    invalid = [
      nil, '', 'quay.io/oauth2-proxy/oauth2-proxy', 'quay.io/oauth2-proxy/oauth2-proxy:latest',
      'quay.io/oauth2-proxy/oauth2-proxy:v7.0.0', "quay.io/oauth2-proxy/oauth2-proxy@sha256:#{'0' * 64}",
      "quay.io/oauth2-proxy/oauth2-proxy:latest@sha256:#{'0' * 64}",
      "quay.io/oauth2-proxy/oauth2-proxy:v7.0.0@sha256:#{'0' * 63}",
      "quay.io/oauth2-proxy/oauth2-proxy:v7.0.0@sha256:#{'A' * 64}",
      "quay.io/oauth2-proxy/oauth2-proxy:v7.0.0@sha512:#{'0' * 64}",
      "docker.io/bitnami/oauth2-proxy:v7.0.0@sha256:#{'0' * 64}",
      "ghcr.io/oauth2-proxy/oauth2-proxy:v7.0.0@sha256:#{'0' * 64}",
      " #{IMAGE}", "#{IMAGE}\n", "#{IMAGE}\n---\nkind: Secret", IMAGE.upcase
    ]
    invalid.each { |value| assert_raises(ArgumentError, value.inspect) { PocketIDGateway.render(value) } }
    assert_equal IMAGE, PocketIDGateway.validate_image!(IMAGE)
    assert_equal PocketIDGateway.render(IMAGE), PocketIDGateway.render(IMAGE)
  end

  def test_template_tokens_fail_closed
    ['', '@@OAUTH2_PROXY_IMAGE_JSON@@ @@OAUTH2_PROXY_IMAGE_JSON@@', '@@OAUTH2_PROXY_IMAGE_JSON@@ @@OTHER@@'].each do |template|
      assert_raises(ArgumentError) { PocketIDGateway.render(IMAGE, template) }
    end
  end

  def test_cli_failure_never_emits_a_partial_manifest
    [[], ['--image', 'quay.io/oauth2-proxy/oauth2-proxy:latest'], ['--image', IMAGE, 'extra'],
     ['--image', IMAGE, '--image', IMAGE], ['--unknown']].each do |args|
      out, err, status = Open3.capture3(RbConfig.ruby, File.join(__dir__, 'render.rb'), *args)
      assert_equal 2, status.exitstatus, args.inspect
      assert_empty out
      refute_empty err
    end
    out, err, status = Open3.capture3(RbConfig.ruby, File.join(__dir__, 'render.rb'), '--image', IMAGE, chdir: '/')
    assert status.success?
    assert_empty err
    assert_equal documents, YAML.load_stream(out)
  end

  def set_flag(docs, flag, value)
    args = container(docs)['args']
    args.reject! { |arg| arg.start_with?("--#{flag}=") }
    args << "--#{flag}=#{value}" unless value.nil?
  end

  def test_contract_rejects_unsafe_mutations
    mutations = {
      'gateway proxies the application' => ->(d) { set_flag(d, 'upstream', "http://#{ROUTE}.#{NAMESPACE}.svc.cluster.local:#{PORT}") },
      'no group restriction' => ->(d) { set_flag(d, 'allowed-group', nil) },
      'any email domain without a group' => ->(d) { set_flag(d, 'allowed-group', nil); set_flag(d, 'email-domain', 'saldivar.io') },
      'issuer check skipped' => ->(d) { set_flag(d, 'insecure-oidc-skip-issuer-verification', 'true') },
      'unverified email accepted' => ->(d) { set_flag(d, 'insecure-oidc-allow-unverified-email', 'true') },
      'tls verification skipped' => ->(d) { set_flag(d, 'ssl-insecure-skip-verify', 'true') },
      'api paths bypass the gate' => ->(d) { set_flag(d, 'skip-auth-route', '^/api') },
      'preflight bypass' => ->(d) { set_flag(d, 'skip-auth-preflight', 'true') },
      'bearer tokens accepted' => ->(d) { set_flag(d, 'skip-jwt-bearer-tokens', 'true') },
      'insecure cookie' => ->(d) { set_flag(d, 'cookie-secure', 'false') },
      'script-readable cookie' => ->(d) { set_flag(d, 'cookie-httponly', 'false') },
      'cookie shared across hosts' => ->(d) { set_flag(d, 'cookie-domain', 'saldivar.io') },
      'plain cookie name' => ->(d) { set_flag(d, 'cookie-name', GATEWAY) },
      'callback on another host' => ->(d) { set_flag(d, 'redirect-url', 'https://sonarr.saldivar.io/oauth2/callback') },
      'open redirect' => ->(d) { set_flag(d, 'whitelist-domain', '.saldivar.io') },
      'different issuer' => ->(d) { set_flag(d, 'oidc-issuer-url', 'https://auth.saldivar.io') },
      'token redemption skips TLS' => ->(d) { set_flag(d, 'redeem-url', 'http://pocket-id.pocket-id.svc.cluster.local:1411/api/oidc/token') },
      'no pkce' => ->(d) { set_flag(d, 'code-challenge-method', nil) },
      'literal client secret' => ->(d) { set_flag(d, 'client-secret', 'x') },
      'literal secret env' => ->(d) { container(d)['env'][1] = { 'name' => 'OAUTH2_PROXY_COOKIE_SECRET', 'value' => 'x' } },
      'optional secret' => ->(d) { pod(d)['volumes'][0]['secret']['optional'] = true },
      'wrong secret' => ->(d) { pod(d)['volumes'][0]['secret']['secretName'] = 'pocket-id-runtime' },
      'secret document' => ->(d) { d << { 'kind' => 'Secret', 'metadata' => { 'name' => SECRET, 'namespace' => 'pocket-id' } } },
      'mutable image' => ->(d) { container(d)['image'] = 'quay.io/oauth2-proxy/oauth2-proxy:latest' },
      'second replica' => ->(d) { object(d, 'Deployment', GATEWAY)['spec']['replicas'] = 2 },
      'rolling update' => ->(d) { object(d, 'Deployment', GATEWAY)['spec']['strategy']['type'] = 'RollingUpdate' },
      'root container' => ->(d) { pod(d)['securityContext']['runAsUser'] = 0 },
      'host network' => ->(d) { pod(d)['hostNetwork'] = true },
      'service links' => ->(d) { pod(d)['enableServiceLinks'] = true },
      'wrong namespace' => ->(d) { object(d, 'Deployment', GATEWAY)['metadata']['namespace'] = NAMESPACE },
      'public service' => ->(d) { object(d, 'Service', GATEWAY)['spec']['type'] = 'LoadBalancer' },
      'ingress from any pod' => ->(d) { object(d, 'NetworkPolicy', 'gateway-animearr-ingress')['spec']['ingress'] = [{}] },
      'ingress from any traefik namespace pod' => lambda { |d|
        object(d, 'NetworkPolicy', 'gateway-animearr-ingress')['spec']['ingress'][0]['from'][0].delete('podSelector')
      },
      'egress anywhere' => ->(d) { object(d, 'NetworkPolicy', 'gateway-animearr-egress')['spec']['egress'] = [{}] },
      'pocket id open to the namespace' => lambda { |d|
        object(d, 'NetworkPolicy', 'pocket-id-gateway-animearr-ingress')['spec']['ingress'][0]['from'] = [{ 'podSelector' => {} }]
      },
      'isolation after the workload' => ->(d) { d.push(d.shift) },
      'missing policy' => ->(d) { d.delete_at(2) }
    }
    mutations.each do |name, change|
      altered = documents
      change.call(altered)
      assert_raises(Minitest::Assertion, name) { check_contract(altered) }
    end
  end

  def test_gate_and_route_reject_unsafe_mutations
    gate_mutations = {
      'oauth2 paths gated' => ->(g) { g['http']['routers']["#{GATE}-oauth2"]['middlewares'] = ["#{GATE}@file"] },
      'callback on every host' => ->(g) { g['http']['routers']["#{GATE}-oauth2"]['rule'] = 'PathPrefix(`/oauth2/`)' },
      'callback ties with the route' => ->(g) { g['http']['routers']["#{GATE}-oauth2"]['priority'] = 1 },
      'identity headers copied' => ->(g) { g['http']['middlewares'][GATE]['forwardAuth']['authResponseHeaders'] = ['X-Auth-Request-Email'] },
      'forwarded headers trusted' => ->(g) { g['http']['middlewares'][GATE]['forwardAuth']['trustForwardHeader'] = true },
      'authentik reused' => ->(g) { g['http']['middlewares'][GATE]['forwardAuth']['address'] = 'http://authentik-server.authentik.svc.cluster.local:9000/outpost.goauthentik.io/auth/traefik' },
      'oauth2 paths reach the application' => ->(g) { g['http']['services'][GATE]['loadBalancer']['servers'][0]['url'] = "http://#{ROUTE}.#{NAMESPACE}.svc.cluster.local:#{PORT}" },
      'basic auth fallback added' => ->(g) { g['http']['middlewares']['basic-auth'] = { 'basicAuth' => { 'users' => [] } } }
    }
    gate_mutations.each do |name, change|
      altered = gate
      change.call(altered)
      assert_raises(Minitest::Assertion, name) { check_gate(altered) }
    end
    route_mutations = {
      'no gate' => ->(r) { r['http']['routers']["k8s-#{ROUTE}"]['middlewares'] = [] },
      'both gates' => ->(r) { r['http']['routers']["k8s-#{ROUTE}"]['middlewares'] << 'authentik-forward-auth@file' },
      'basic auth instead' => ->(r) { r['http']['routers']["k8s-#{ROUTE}"]['middlewares'] = ['basic-auth@file'] },
      'rule widened' => ->(r) { r['http']['routers']["k8s-#{ROUTE}"]['rule'] = 'HostRegexp(`.*`)' },
      'priority raised' => ->(r) { r['http']['routers']["k8s-#{ROUTE}"]['priority'] = 10000 },
      'backend changed' => ->(r) { r['http']['services']["k8s-#{ROUTE}"]['loadBalancer']['servers'][0]['url'] = GATEWAY_URL }
    }
    route_mutations.each do |name, change|
      altered = YAML.safe_load(route_text)
      change.call(altered)
      assert_raises(Minitest::Assertion, name) { check_route(altered) }
    end
  end
end
