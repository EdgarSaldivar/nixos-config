#!/usr/bin/env ruby
# Offline issuer-proxy contract. Uses only Ruby's standard library.
require 'minitest/autorun'
require 'yaml'

class BookOrbitIssuerTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)
  MANIFEST = File.join(__dir__, 'bookorbit-issuer.yaml')
  IMAGE = 'nginxinc/nginx-unprivileged:1.29.3-alpine@sha256:5aea7cc516b419e3526f47dd1531be31a56a046cfe44754d94f9383e13e2ee99'.freeze

  def setup
    @docs = YAML.load_stream(File.read(MANIFEST))
  end

  def object(kind, name = 'bookorbit-issuer')
    @docs.find { |doc| doc['kind'] == kind && doc.dig('metadata', 'name') == name } ||
      flunk("missing #{kind}/#{name}")
  end

  def test_documents_are_scoped_and_appended_to_existing_addon
    assert_equal %w[ConfigMap Certificate Service NetworkPolicy NetworkPolicy NetworkPolicy Deployment],
                 @docs.map { |doc| doc['kind'] }
    assert @docs.all? { |doc| doc.dig('metadata', 'namespace') == 'pocket-id' }
    assert_equal %w[bookorbit-issuer-ingress bookorbit-issuer-egress pocket-id-bookorbit-issuer-ingress],
                 @docs.select { |doc| doc['kind'] == 'NetworkPolicy' }.map { |doc| doc.dig('metadata', 'name') }
    catalog = File.read(File.join(ROOT, 'catalog.nix'))
    assert_includes catalog, 'bookorbitIssuer = lib.splitString "\\n---\\n" (builtins.readFile ./pocket-id/bookorbit-issuer.yaml);'
    assert_includes catalog, 'if release.pocketIdEnabled then pocket ++ [ operatorIngress ] ++ bookorbitIssuer else isolation'
    assert_includes catalog, 'assert builtins.length pocket == 5;'
  end

  def test_certificate_and_private_service
    assert_equal({ 'secretName' => 'bookorbit-issuer-tls', 'dnsNames' => ['id.saldivar.io'],
                   'issuerRef' => { 'name' => 'letsencrypt', 'kind' => 'ClusterIssuer' } },
                 object('Certificate')['spec'])
    assert_equal({ 'type' => 'ClusterIP', 'clusterIP' => '10.43.0.42',
                   'selector' => { 'app' => 'bookorbit-issuer' },
                   'ports' => [{ 'name' => 'https', 'port' => 443,
                                 'targetPort' => 8443, 'protocol' => 'TCP' }] },
                 object('Service')['spec'])
  end

  def test_nginx_allows_only_explicit_methods_paths_and_headers
    config = object('ConfigMap').dig('data', 'default.conf.template')
    assert_match(/listen 8443 ssl default_server;.*?ssl_reject_handshake on;/m, config)
    assert_equal 2, config.scan('ssl_protocols TLSv1.2 TLSv1.3;').length
    assert_includes config, 'server_name id.saldivar.io;'
    assert_includes config, 'if ($http_host != "id.saldivar.io") { return 421; }'
    assert_equal 2, config.scan('access_log off;').length
    assert_includes config, 'location / { return 404; }'
    routes = config.scan(/location = (\S+) \{\s*if \(\$request_method != (GET|POST)\) \{ return 405; \}\s*proxy_pass http:\/\/\$\{POCKET_ID_SERVICE_HOST\}:1411;\s*\}/)
    assert_equal [
      ['/.well-known/openid-configuration', 'GET'],
      ['/.well-known/jwks.json', 'GET'],
      ['/api/oidc/userinfo', 'GET'],
      ['/api/oidc/token', 'POST']
    ], routes
    assert_equal 4, config.scan('proxy_pass http://').length
    assert_includes config, 'proxy_pass_request_headers off;'
    assert_equal [
      'Host id.saldivar.io', 'Authorization $http_authorization',
      'Content-Type $http_content_type', 'Accept $http_accept', 'Connection ""'
    ], config.scan(/proxy_set_header ([^;]+);/).flatten
    refute_match(/proxy_set_header\s+(?:Cookie|X-|Forwarded|Proxy-Authorization)/i, config)
    assert_match(/map \$ssl_server_name \$issuer_cert \{\s*default \/run\/secrets\/bookorbit-issuer\/tls.crt;\s*\}/, config)
    assert_match(/map \$ssl_server_name \$issuer_key \{\s*default \/run\/secrets\/bookorbit-issuer\/tls.key;\s*\}/, config)
    assert_includes config, 'ssl_certificate $issuer_cert;'
    assert_includes config, 'ssl_certificate_key $issuer_key;'
    refute_includes config, 'subPath'
  end

  def test_pod_is_nonroot_and_mounts_rotating_secret_only_here
    spec = object('Deployment').dig('spec', 'template', 'spec')
    assert_equal({ 'kubernetes.io/hostname' => 'minas-tirith' }, spec['nodeSelector'])
    assert_equal false, spec['automountServiceAccountToken']
    assert_equal true, spec['enableServiceLinks']
    assert_equal({ 'runAsNonRoot' => true, 'runAsUser' => 101, 'runAsGroup' => 101,
                   'fsGroup' => 101, 'seccompProfile' => { 'type' => 'RuntimeDefault' } },
                 spec['securityContext'])
    container = spec.fetch('containers').fetch(0)
    assert_equal IMAGE, container['image']
    assert_equal({ 'allowPrivilegeEscalation' => false, 'readOnlyRootFilesystem' => true,
                   'capabilities' => { 'drop' => ['ALL'] } }, container['securityContext'])
    assert_equal [{ 'name' => 'NGINX_ENVSUBST_FILTER', 'value' => '^POCKET_ID_SERVICE_HOST$' }], container['env']
    assert_equal({ 'tcpSocket' => { 'port' => 'https' }, 'periodSeconds' => 5 }, container['readinessProbe'])
    assert_equal({ 'command' => ['nginx', '-t'] }, container.dig('startupProbe', 'exec'))
    assert_equal %w[config rendered-config tls tmp], spec['volumes'].map { |v| v['name'] }
    assert_equal 'bookorbit-issuer-tls', spec['volumes'][2].dig('secret', 'secretName')
    assert_equal 0o440, spec['volumes'][2].dig('secret', 'defaultMode')
    assert_equal [{ 'key' => 'tls.crt', 'path' => 'tls.crt' }, { 'key' => 'tls.key', 'path' => 'tls.key' }],
                 spec['volumes'][2].dig('secret', 'items')
    assert_equal({ 'name' => 'tls', 'mountPath' => '/run/secrets/bookorbit-issuer', 'readOnly' => true },
                 container['volumeMounts'][2])
    assert spec['volumes'].all? { |volume| !volume.key?('subPath') }
    assert container['volumeMounts'].all? { |mount| !mount.key?('subPath') }
    refute @docs.any? { |doc| doc['kind'] == 'Secret' }
  end

  def test_network_policies_have_exact_peers_and_ports
    ingress = object('NetworkPolicy', 'bookorbit-issuer-ingress')['spec']
    assert_equal({ 'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit-issuer' } },
                   'policyTypes' => ['Ingress'], 'ingress' => [{
                     'from' => [{ 'namespaceSelector' => { 'matchLabels' => {
                       'kubernetes.io/metadata.name' => 'bookorbit' } },
                                  'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit' } } }],
                     'ports' => [{ 'protocol' => 'TCP', 'port' => 8443 }] }] }, ingress)
    egress = object('NetworkPolicy', 'bookorbit-issuer-egress')['spec']
    assert_equal({ 'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit-issuer' } },
                   'policyTypes' => ['Egress'], 'egress' => [{
                     'to' => [{ 'podSelector' => { 'matchLabels' => { 'app' => 'pocket-id' } } }],
                     'ports' => [{ 'protocol' => 'TCP', 'port' => 1411 }] }] }, egress)
    pocket_ingress = object('NetworkPolicy', 'pocket-id-bookorbit-issuer-ingress')['spec']
    assert_equal({ 'podSelector' => { 'matchLabels' => { 'app' => 'pocket-id' } },
                   'policyTypes' => ['Ingress'], 'ingress' => [{
                     'from' => [{ 'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit-issuer' } } }],
                     'ports' => [{ 'protocol' => 'TCP', 'port' => 1411 }] }] }, pocket_ingress)
  end
end
