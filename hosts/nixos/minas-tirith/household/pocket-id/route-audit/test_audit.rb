#!/usr/bin/env ruby
require 'minitest/autorun'
require_relative 'audit'

# Optional controller-produced input exercises these same mutations against the
# real renderer. Without it, this is a synthetic checker test, not Nix evidence.
AUDIT_INPUT = ARGV.empty? ? nil : JSON.parse(File.read(ARGV.shift))

class RouteAuditTest < Minitest::Test
  def fixture
    routes = RoutePolicy::ROUTES.to_h do |name, _|
      host = name.start_with?('bigcapital') ? 'accounting' : name
      [name, { 'hosts' => ["#{host}.saldivar.io"] }]
    end
    protected_names = RoutePolicy::ROUTES.select { |_, p| p['gated'] }.keys
    files = routes.map do |name, route|
      router = {
        'rule' => "Host(`#{route['hosts'].first}`)", 'entryPoints' => ['https'],
        'priority' => 1, 'service' => "k8s-#{name}",
        'middlewares' => protected_names.include?(name) ? ["#{RouteAudit::GATE}@file"] : []
      }
      { 'name' => "k8s-#{name}.yml", 'text' => JSON.generate('http' => {
        'routers' => { "k8s-#{name}" => router }, 'services' => { "k8s-#{name}" => {} }
      }) }
    end
    protected_hosts = protected_names.flat_map { |n| routes[n]['hosts'] }.uniq + ['traefik.saldivar.io']
    files << { 'name' => 'k8s-authentik-gate.yml', 'text' => JSON.generate('http' => {
      'routers' => {
        RouteAudit::DASHBOARD => {
          'rule' => 'Host(`traefik.saldivar.io`)', 'entryPoints' => ['https'],
          'priority' => 9000, 'service' => 'api@internal', 'middlewares' => ["#{RouteAudit::GATE}@file"]
        },
        RouteAudit::CALLBACK => {
          'rule' => '(' + protected_hosts.map { |h| "Host(`#{h}`)" }.join(' || ') + ') && PathPrefix(`/outpost.goauthentik.io/`)',
          'entryPoints' => ['https'], 'priority' => 10000, 'service' => 'authentik-outpost'
        }
      },
      'middlewares' => { RouteAudit::GATE => { 'forwardAuth' => {
        'address' => "#{RouteAudit::OUTPOST}/outpost.goauthentik.io/auth/traefik",
        'authResponseHeaders' => ['X-authentik-email']
      } } },
      'services' => { 'authentik-outpost' => { 'loadBalancer' => { 'servers' => [{ 'url' => RouteAudit::OUTPOST }] } } }
    }) }
    {
      'schema' => 1,
      'libraryPath' => 'synthetic-checker-fixture',
      'catalog' => { 'routes' => routes, 'authentikCandidateRoutes' => protected_names,
                     'authentikRollout' => { 'protectedRoutes' => protected_names, 'publish' => true, 'protectDashboard' => true } },
      'files' => files, 'managedNames' => files.map { |f| f['name'] }, 'sourceHashes' => {},
      'ingressManifest' => File.read(File.expand_path('../../../manifests/traefik.yaml', __dir__))
    }
  end

  def setup
    @input = Marshal.load(Marshal.dump(AUDIT_INPUT || fixture))
  end

  def edit_file(name)
    file = @input.fetch('files').find { |f| f['name'] == name }
    document = RouteAudit.yaml(file.fetch('text'))
    yield document.fetch('http')
    file['text'] = JSON.generate(document)
  end

  def edit_router(name)
    edit_file("#{name}.yml") { |http| yield http.fetch('routers').fetch(name) }
  end

  def rejects(pattern)
    error = assert_raises(RouteAudit::Invalid) { RouteAudit.audit(@input) }
    assert_match pattern, error.message
  end

  def test_inventory_includes_dashboard_and_native_exceptions
    report = RouteAudit.audit(@input)
    assert_equal 15, report.fetch('protectedRouterCount')
    assert_equal report, RouteAudit.audit(@input)
    %w[plex kavita komga audiobookshelf bookorbit readmeabook shelfmark bigcapital-files].each do |name|
      row = report.fetch('routes').find { |r| r['route'] == name }
      refute row.fetch('gated'), name
    end
    assert report.fetch('routes').any? { |r| r['router'] == 'authentik-traefik-dashboard@file' && r['gated'] }
  end

  def test_every_required_gate_is_checked
    RoutePolicy::ROUTES.select { |_, p| p['gated'] }.each_key do |name|
      original = Marshal.dump(@input)
      edit_router("k8s-#{name}") { |r| r['middlewares'] = [] }
      rejects(/missing, additional or forbidden/)
      @input = Marshal.load(original)
    end
  end

  def test_native_routes_cannot_acquire_a_gate
    RoutePolicy::ROUTES.reject { |_, p| p['gated'] }.each_key do |name|
      next unless @input['catalog']['routes'][name].fetch('enabled', true)
      original = Marshal.dump(@input)
      edit_router("k8s-#{name}") { |r| r['middlewares'] = ["#{RouteAudit::GATE}@file"] }
      rejects(/missing, additional or forbidden/)
      @input = Marshal.load(original)
    end
  end

  def test_rollout_and_rendering_cannot_both_silently_drop_a_gate
    @input['catalog']['authentikRollout']['protectedRoutes'].delete('sonarr')
    edit_router('k8s-sonarr') { |r| r['middlewares'] = [] }
    rejects(/rollout/)
  end

  def test_dashboard_cannot_be_missed
    edit_file('k8s-authentik-gate.yml') { |h| h['routers'][RouteAudit::DASHBOARD]['middlewares'] = [] }
    rejects(/dashboard/)
  end

  def test_dashboard_router_cannot_disappear
    edit_file('k8s-authentik-gate.yml') { |h| h['routers'].delete(RouteAudit::DASHBOARD) }
    rejects(/missing or unclassified/)
  end

  def test_callback_covers_every_protected_host
    edit_file('k8s-authentik-gate.yml') do |h|
      h['routers'][RouteAudit::CALLBACK]['rule'].sub!('traefik.saldivar.io', 'wrong.saldivar.io')
    end
    rejects(/callback/)
  end

  def test_callback_cannot_be_widened_or_gated
    original = Marshal.dump(@input)
    edit_file('k8s-authentik-gate.yml') do |h|
      h['routers'][RouteAudit::CALLBACK]['rule'].sub!('/outpost.goauthentik.io/', '/')
    end
    rejects(/callback/)
    @input = Marshal.load(original)
    edit_file('k8s-authentik-gate.yml') { |h| h['routers'][RouteAudit::CALLBACK]['middlewares'] = [RouteAudit::GATE] }
    rejects(/callback/)
  end

  def test_unknown_router_and_duplicate_file_are_rejected
    original = Marshal.dump(@input)
    edit_file('k8s-authentik-gate.yml') { |h| h['routers']['forgotten'] = { 'rule' => 'Host(`extra.saldivar.io`)' } }
    rejects(/missing or unclassified/)
    @input = Marshal.load(original)
    @input['files'] << @input['files'].first
    rejects(/duplicate rendered file/)
  end

  def test_new_catalog_route_requires_classification
    @input['catalog']['routes']['new-app'] = { 'hosts' => ['new.saldivar.io'] }
    rejects(/classified routes/)
  end

  def test_chains_are_resolved_and_cycles_rejected
    edit_file('k8s-authentik-gate.yml') do |h|
      h['middlewares']['admin-chain'] = { 'chain' => { 'middlewares' => [RouteAudit::GATE] } }
    end
    edit_router('k8s-sonarr') { |r| r['middlewares'] = ['admin-chain@file'] }
    assert_equal 15, RouteAudit.audit(@input)['protectedRouterCount']
    edit_file('k8s-authentik-gate.yml') do |h|
      h['middlewares']['admin-chain']['chain']['middlewares'] = ['admin-chain']
    end
    rejects(/chain cycle/)
  end

  def test_unknown_middleware_provider_is_rejected
    edit_router('k8s-sonarr') { |r| r['middlewares'] = ['auth@docker'] }
    rejects(/unreviewed middleware provider/)
  end

  def test_missing_middleware_definition_is_rejected
    edit_router('k8s-sonarr') { |r| r['middlewares'] = ['missing@file'] }
    rejects(/unresolved middleware/)
  end

  def test_new_provider_requires_wider_inventory
    @input['ingressManifest'] = @input['ingressManifest'].sub('--providers.file.directory=/etc/traefiks', '--providers.docker=true')
    rejects(/provider scope/)
  end

  def test_beszel_header_cannot_disappear
    edit_file('k8s-authentik-gate.yml') { |h| h['middlewares'][RouteAudit::GATE]['forwardAuth']['authResponseHeaders'] = [] }
    rejects(/Beszel/)
  end

  def test_route_cannot_override_callback_priority
    edit_router('k8s-sonarr') { |r| r['priority'] = 10001 }
    rejects(/priority/)
  end

  def test_gate_cannot_point_to_another_backend
    edit_file('k8s-authentik-gate.yml') { |h| h['middlewares'][RouteAudit::GATE]['forwardAuth']['address'] = 'http://wrong.invalid/' }
    rejects(/ForwardAuth endpoint/)
  end
end
