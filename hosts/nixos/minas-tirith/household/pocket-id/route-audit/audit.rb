#!/usr/bin/env ruby
require 'json'
require 'yaml'
require 'digest'
require_relative 'policy'

module RouteAudit
  class Invalid < StandardError; end
  GATE = 'authentik-forward-auth'
  DASHBOARD = 'authentik-traefik-dashboard'
  CALLBACK = 'authentik-callback'
  OUTPOST = 'http://authentik-server.authentik.svc.cluster.local:9000'

  def self.check(condition, message)
    raise Invalid, message unless condition
  end

  def self.yaml(text)
    YAML.safe_load(text, permitted_classes: [], permitted_symbols: [], aliases: false)
  end

  def self.hosts(rule)
    rule.scan(/Host\(`([^`]+)`\)/).flatten.uniq.sort
  end

  def self.audit(input)
    check(input.fetch('schema') == 1, 'unsupported inventory schema')
    catalog = input.fetch('catalog')
    routes = catalog.fetch('routes')
    rollout = catalog.fetch('authentikRollout')
    policy = RoutePolicy::ROUTES
    check(routes.keys.sort == policy.keys.sort, 'catalog differs from classified routes; review additions/removals')
    expected = policy.select { |_, p| p['gated'] }.keys.sort
    check(rollout.fetch('protectedRoutes').sort == expected, 'rollout misses or adds a reviewed gate')
    check(catalog.fetch('authentikCandidateRoutes').sort == expected, 'candidate routes differ from reviewed gates')
    check(rollout.fetch('publish') && rollout.fetch('protectDashboard'), 'identity publication or dashboard gate disabled')

    files = input.fetch('files')
    filenames = files.map { |f| f.fetch('name') }
    expected_files = routes.keys.map { |name| "k8s-#{name}.yml" } + ['k8s-authentik-gate.yml']
    check(filenames.sort == expected_files.sort, 'missing, extra or duplicate rendered file')
    check(input.fetch('managedNames').sort == filenames.sort, 'managed file coverage differs from rendering')
    routers, middlewares, services, owners = {}, {}, {}, {}
    files.each do |file|
      http = yaml(file.fetch('text')).fetch('http')
      { 'routers' => routers, 'middlewares' => middlewares, 'services' => services }.each do |kind, target|
        http.fetch(kind, {}).each do |name, object|
          check(!target.key?(name), "duplicate #{kind}: #{name}")
          target[name] = object
          owners[name] = file['name'] if kind == 'routers'
        end
      end
    end

    # Resolve chains, including @file qualification, so an indirect gate cannot
    # disappear from the inventory. Unknown providers/definitions fail closed.
    expand = lambda do |references, seen = []|
      references.flat_map do |reference|
        name, provider = reference.split('@', 2)
        check(provider.nil? || provider == 'file', "unreviewed middleware provider: #{reference}")
        check(!seen.include?(name), "middleware chain cycle: #{name}")
        definition = middlewares.fetch(name) { raise Invalid, "unresolved middleware: #{reference}" }
        children = definition.fetch('chain', {}).fetch('middlewares', [])
        [name] + expand.call(children, seen + [name])
      end
    end
    resolved = routers.transform_values { |r| expand.call(r.fetch('middlewares', [])) }
    expected_routers = routes.select { |_, r| r.fetch('enabled', true) }.keys.map { |n| "k8s-#{n}" }
    expected_routers += [DASHBOARD, CALLBACK]
    check(routers.keys.sort == expected_routers.sort, 'missing or unclassified rendered router (including dashboard/callback)')

    forward = middlewares.fetch(GATE).fetch('forwardAuth')
    check(forward.fetch('address') == "#{OUTPOST}/outpost.goauthentik.io/auth/traefik", 'unexpected ForwardAuth endpoint')
    check(forward.fetch('authResponseHeaders').include?('X-authentik-email'), 'Beszel identity response header missing')

    rows = routes.keys.sort.map do |name|
      source = routes.fetch(name)
      classification = policy.fetch(name)
      router_name = "k8s-#{name}"
      enabled = source.fetch('enabled', true)
      check(enabled || !classification['gated'], "protected route disabled: #{name}")
      router = routers.fetch(router_name, {})
      if enabled
        check(owners.fetch(router_name) == "#{router_name}.yml", "wrong router file: #{name}")
        check(hosts(router.fetch('rule')) == source.fetch('hosts').sort, "hostname coverage mismatch: #{name}")
        check(router.fetch('entryPoints') == ['https'], "non-HTTPS route: #{name}")
        check(router.fetch('priority') == 1, "application priority may override callback/dashboard: #{name}")
        check(router.fetch('service') == router_name && services.key?(router_name), "missing backend: #{name}")
        names = resolved.fetch(router_name)
        auth = names.select { |n| (middlewares[n].keys & %w[forwardAuth basicAuth digestAuth]).any? }
        check(auth == (classification['gated'] ? [GATE] : []), "missing, additional or forbidden native-login gate: #{name}")
      end
      classification.merge(
        'route' => name, 'router' => enabled ? "#{router_name}@file" : nil,
        'enabled' => enabled, 'source' => "k8s-#{name}.yml", 'hosts' => source.fetch('hosts'),
        'rule' => router['rule'], 'priority' => router['priority'], 'service' => router['service'],
        'middlewares' => router.fetch('middlewares', []), 'resolvedMiddlewares' => resolved.fetch(router_name, [])
      )
    end

    dashboard = routers.fetch(DASHBOARD)
    check([DASHBOARD, CALLBACK].all? { |name| owners.fetch(name) == 'k8s-authentik-gate.yml' },
          'dashboard/callback generated in unexpected file')
    check(dashboard.fetch('rule') == 'Host(`traefik.saldivar.io`)' &&
          dashboard.fetch('service') == 'api@internal' && dashboard.fetch('priority') == 9000 &&
          dashboard.fetch('entryPoints') == ['https'] && resolved.fetch(DASHBOARD) == [GATE],
          'dashboard gate/rule/service/priority mismatch')
    rows << RoutePolicy::DASHBOARD.merge(
      'route' => 'dashboard', 'router' => "#{DASHBOARD}@file", 'enabled' => true,
      'source' => owners.fetch(DASHBOARD), 'hosts' => hosts(dashboard.fetch('rule')),
      'rule' => dashboard['rule'], 'priority' => dashboard['priority'], 'service' => dashboard['service'],
      'middlewares' => dashboard['middlewares'], 'resolvedMiddlewares' => resolved.fetch(DASHBOARD)
    )

    protected_hosts = rows.select { |r| r['gated'] }.flat_map { |r| r['hosts'] }.uniq.sort
    callback = routers.fetch(CALLBACK)
    # Compare the entire expression, not just extracted hosts: catches a widened
    # callback bypass such as PathPrefix(`/`) or an extra OR clause.
    callback_hosts = hosts(callback.fetch('rule'))
    host_expression = callback.fetch('rule').split(') && PathPrefix', 2).first
    check(callback_hosts == protected_hosts &&
          callback['rule'] == "#{host_expression}) && PathPrefix(`/outpost.goauthentik.io/`)" &&
          host_expression == '(' + callback['rule'].scan(/Host\(`[^`]+`\)/).join(' || ') &&
          callback.fetch('priority') == 10000 && callback.fetch('entryPoints') == ['https'] &&
          callback.fetch('service') == 'authentik-outpost' && resolved.fetch(CALLBACK).empty?,
          'callback coverage, bypass rule or priority mismatch')
    check(services.fetch('authentik-outpost').dig('loadBalancer', 'servers') == [{ 'url' => OUTPOST }],
          'callback does not reach the embedded outpost')

    # Static provider configuration bounds this inventory's completeness claim.
    # A new discovery provider or entrypoint-wide middleware needs a wider audit.
    manifest = yaml(input.fetch('ingressManifest'))
    check(manifest.fetch('kind') == 'Deployment', 'unexpected ingress manifest kind')
    args = manifest.fetch('spec').fetch('template').fetch('spec').fetch('containers')
                     .find { |c| c['name'] == 'traefik' }.fetch('args')
    check(args.select { |a| a.downcase.start_with?('--providers.') } ==
          ['--providers.file.directory=/etc/traefiks'], 'provider scope changed; inventory may miss routers')
    check(args.include?('--api.insecure=false'), 'dashboard insecure entrypoint enabled or unspecified')
    check(args.none? { |a| a.downcase.include?('.http.middlewares') || a.downcase.start_with?('--configfile') },
          'entrypoint middleware or external static config requires review')

    {
      'schema' => 1, 'scope' => 'Repository-declared file-provider routers; not live state',
      'libraryPath' => input.fetch('libraryPath'),
      'sourceHashes' => input.fetch('sourceHashes'),
      'auditHashes' => %w[audit.rb policy.rb].to_h { |name| [name, Digest::SHA256.file(File.join(__dir__, name)).hexdigest] },
      'protectedRouterCount' => rows.count { |r| r['gated'] },
      'routes' => rows.sort_by { |r| r['route'] },
      'callback' => callback.merge('router' => "#{CALLBACK}@file", 'source' => owners.fetch(CALLBACK)),
      'limitations' => [
        'No live provider files, stale files, DNS, sessions, application settings or backend reachability inspected.',
        'Path rules are recorded, not interpreted as a general Traefik rule language.',
        'Hazards require client tests; inventory does not authorize migration or establish gateway compatibility.'
      ]
    }
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    abort "usage: ruby #{File.basename(__FILE__)} INVENTORY.json" unless ARGV.length == 1
    result = RouteAudit.audit(JSON.parse(File.read(ARGV.fetch(0))))
    puts JSON.pretty_generate(result)
  rescue RouteAudit::Invalid, KeyError, TypeError, NoMethodError, ArgumentError, JSON::ParserError, Psych::Exception => e
    warn "route audit failed: #{e.message}"
    exit 1
  end
end
