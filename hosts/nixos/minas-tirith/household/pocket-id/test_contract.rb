#!/usr/bin/env ruby
# Offline, standard-library tests. No external gems, Nix, network, or cluster.
require 'minitest/autorun'
require 'yaml'
require 'open3'
require 'rbconfig'
require_relative 'render'

class PocketIDContractTest < Minitest::Test
  # Synthetic input only: this is not a hostname decision or a DNS assertion.
  ISSUER = 'https://identity.contract-fixture.net'.freeze
  IMAGE = 'ghcr.io/pocket-id/pocket-id:v3.5.0@sha256:020da8d8b8c851c068fde0aa57940dd4cf85570d0970288fe6b838870b54b72b'.freeze

  def documents
    YAML.load_stream(PocketID.render(ISSUER))
  end

  def pod(docs)
    docs[3].fetch('spec').fetch('template').fetch('spec')
  end

  def container(docs)
    pod(docs).fetch('containers').fetch(0)
  end

  def check_contract(docs)
    assert_equal [
      ['v1', 'Namespace', 'pocket-id', nil],
      ['networking.k8s.io/v1', 'NetworkPolicy', 'pocket-id-default-deny', 'pocket-id'],
      ['v1', 'PersistentVolumeClaim', 'pocket-id-data', 'pocket-id'],
      ['apps/v1', 'Deployment', 'pocket-id', 'pocket-id'],
      ['v1', 'Service', 'pocket-id', 'pocket-id']
    ], docs.map { |d| [d['apiVersion'], d['kind'], d.dig('metadata', 'name'), d.dig('metadata', 'namespace')] }
    [docs[0], docs[2]].each do |d|
      assert_equal 'false', d.dig('metadata', 'labels', 'objectset.rio.cattle.io/prune')
      refute d.fetch('metadata').key?('ownerReferences'), 'durable object must not be garbage collected with a workload'
    end
    assert_equal({ 'podSelector' => {}, 'policyTypes' => %w[Ingress Egress] }, docs[1]['spec'])
    assert_equal({
      'accessModes' => ['ReadWriteOnce'], 'storageClassName' => 'local-path-retain',
      'resources' => { 'requests' => { 'storage' => '5Gi' } }
    }, docs[2]['spec'])
    deployment = docs[3].fetch('spec')
    assert_equal 1, deployment['replicas']
    assert_equal({ 'type' => 'Recreate' }, deployment['strategy'])
    labels = { 'app' => 'pocket-id' }
    assert_equal({ 'matchLabels' => labels }, deployment['selector'])
    assert_equal labels, deployment.dig('template', 'metadata', 'labels')
    spec = pod(docs)
    assert_equal({ 'kubernetes.io/hostname' => 'minas-tirith' }, spec['nodeSelector'])
    assert_equal false, spec['automountServiceAccountToken']
    assert_equal false, spec['enableServiceLinks']
    %w[hostNetwork hostPID hostIPC initContainers ephemeralContainers].each { |key| refute spec.key?(key) }
    assert_equal({
      'runAsNonRoot' => true, 'runAsUser' => 65532, 'runAsGroup' => 65532,
      'fsGroup' => 65532, 'seccompProfile' => { 'type' => 'RuntimeDefault' }
    }, spec['securityContext'])
    assert_equal 1, spec['containers'].length
    c = container(docs)
    assert_equal IMAGE, c['image']
    assert_equal 'IfNotPresent', c['imagePullPolicy']
    %w[envFrom command args lifecycle].each { |key| refute c.key?(key) }
    assert_equal [{ 'name' => 'http', 'containerPort' => 1411, 'protocol' => 'TCP' }], c['ports']
    assert_equal({
      'allowPrivilegeEscalation' => false, 'readOnlyRootFilesystem' => true,
      'capabilities' => { 'drop' => ['ALL'] }
    }, c['securityContext'])
    env = c.fetch('env')
    assert env.all? { |entry| entry.keys.sort == %w[name value] && entry['value'].is_a?(String) }
    assert_equal env.length, env.map { |entry| entry['name'] }.uniq.length
    assert_equal({
      'APP_URL' => ISSUER,
      'ENCRYPTION_KEY_FILE' => '/run/secrets/pocket-id/encryption-key',
      'DB_CONNECTION_STRING' => '/app/data', 'UPLOAD_PATH' => '/app/data/uploads',
      'CACHE_PATH' => '/app/cache', 'ALLOW_USER_SIGNUPS' => 'disabled',
      'EMAIL_LOGIN_CODES' => 'disabled', 'EMAIL_LOGIN_CODES_FOR_ADMINS' => 'false',
      'SMTP_ENABLED' => 'false', 'LDAP_ENABLED' => 'false', 'TRUST_PROXY' => 'false',
      'FIDO_MDS_URL' => 'disabled', 'FIDO_CMDS_URL' => 'disabled',
      'ICON_LIBRARY_URL' => 'disabled', 'VERSION_CHECK_DISABLED' => 'true',
      'ANALYTICS_DISABLED' => 'true'
    }, env.to_h { |entry| [entry['name'], entry['value']] })
    assert_equal [
      { 'name' => 'data', 'persistentVolumeClaim' => { 'claimName' => 'pocket-id-data' } },
      { 'name' => 'cache', 'emptyDir' => {} },
      { 'name' => 'tmp', 'emptyDir' => {} },
      { 'name' => 'encryption-key', 'secret' => {
        'secretName' => 'pocket-id-runtime', 'optional' => false, 'defaultMode' => 0o440,
        'items' => [{ 'key' => 'encryption-key', 'path' => 'encryption-key' }]
      } }
    ], spec['volumes']
    assert_equal [
      { 'name' => 'data', 'mountPath' => '/app/data' },
      { 'name' => 'cache', 'mountPath' => '/app/cache' },
      { 'name' => 'tmp', 'mountPath' => '/tmp' },
      { 'name' => 'encryption-key', 'mountPath' => '/run/secrets/pocket-id', 'readOnly' => true }
    ], c['volumeMounts']
    %w[startupProbe readinessProbe livenessProbe].each do |name|
      assert_equal({ 'command' => ['/app/pocket-id', 'healthcheck'] }, c.dig(name, 'exec'))
      assert_equal 5, c.dig(name, 'timeoutSeconds')
      refute c.fetch(name).key?('httpGet'), 'avoid kubelet Pod-IP Host header'
    end
    assert_equal({
      'requests' => { 'cpu' => '100m', 'memory' => '128Mi' },
      'limits' => { 'cpu' => '1', 'memory' => '512Mi' }
    }, c['resources'])
    assert_equal({
      'type' => 'ClusterIP', 'selector' => labels,
      'ports' => [{ 'name' => 'http', 'port' => 1411, 'targetPort' => 'http', 'protocol' => 'TCP' }]
    }, docs[4]['spec'])
  end

  def test_manifest_contract
    check_contract(documents)
  end

  def test_issuer_is_exact_and_output_is_deterministic
    assert_equal ISSUER, PocketID.validate_issuer!(ISSUER)
    assert_equal PocketID.render(ISSUER), PocketID.render(ISSUER)
    refute_includes PocketID.render(ISSUER), '@@'
    other = 'https://accounts.contract-fixture.net'
    expected = documents
    container(expected)['env'].find { |e| e['name'] == 'APP_URL' }['value'] = other
    assert_equal expected, YAML.load_stream(PocketID.render(other)), 'issuer must change only APP_URL'
  end

  def test_rejects_ambiguous_unsafe_and_placeholder_issuers
    invalid = [
      nil, '', 'http://id.saldivar.io', 'HTTPS://id.saldivar.io', 'https://ID.saldivar.io',
      ' https://id.saldivar.io', "https://id.saldivar.io\n", 'https://id.saldivar.io/',
      'https://id.saldivar.io/path', 'https://id.saldivar.io:443', 'https://id.saldivar.io:8443',
      'https://id.saldivar.io?', 'https://id.saldivar.io#', 'https://user@id.saldivar.io',
      'https://127.0.0.1', 'https://[::1]', 'https://localhost', 'https://id.local',
      'https://id.internal', 'https://id.invalid', 'https://id.test', 'https://id.example',
      'https://example.com', 'https://id.example.org', 'https://auth.saldivar.io',
      'https://id-test.saldivar.io', 'https://id.saldivar.io.', 'https://id..saldivar.io',
      'https://-id.saldivar.io', 'https://id-.saldivar.io', 'https://id_name.saldivar.io',
      "https://#{'a' * 64}.saldivar.io", "https://#{(['a' * 63] * 4).join('.')}.io",
      'https://idé.saldivar.io', 'https://*.saldivar.io', 'https://id%2esaldivar.io',
      "https://id.saldivar.io\n---\nkind: Secret"
    ]
    invalid.each { |value| assert_raises(ArgumentError, value.inspect) { PocketID.render(value) } }
  end

  def test_template_tokens_fail_closed
    ['', '@@ISSUER_JSON@@ @@ISSUER_JSON@@', '@@ISSUER_JSON@@ @@OTHER@@'].each do |template|
      assert_raises(ArgumentError) { PocketID.render(ISSUER, template) }
    end
  end

  def test_cli_failure_never_emits_a_partial_manifest
    [[], ['--issuer', 'http://id.saldivar.io'], ['--issuer', ISSUER, 'extra'],
     ['--issuer', ISSUER, '--issuer', ISSUER], ['--unknown']].each do |args|
      out, err, status = Open3.capture3(RbConfig.ruby, File.join(__dir__, 'render.rb'), *args)
      assert_equal 2, status.exitstatus
      assert_empty out
      refute_empty err
    end
    out, err, status = Open3.capture3(RbConfig.ruby, File.join(__dir__, 'render.rb'), '--issuer', ISSUER, chdir: '/')
    assert status.success?
    assert_empty err
    assert_equal documents, YAML.load_stream(out)
  end

  def test_contract_rejects_unsafe_mutations
    mutations = {
      'public service' => ->(d) { d[4]['spec']['type'] = 'LoadBalancer' },
      'external IP' => ->(d) { d[4]['spec']['externalIPs'] = ['192.0.2.1'] },
      'public route' => ->(d) { d << { 'kind' => 'Ingress', 'metadata' => { 'name' => 'pocket-id' } } },
      'literal secret' => ->(d) { d << { 'kind' => 'Secret', 'metadata' => { 'name' => 'pocket-id-runtime' } } },
      'wrong namespace' => ->(d) { d[3]['metadata']['namespace'] = 'authentik' },
      'second writer' => ->(d) { d[3]['spec']['replicas'] = 2 },
      'rolling update' => ->(d) { d[3]['spec']['strategy']['type'] = 'RollingUpdate' },
      'open signup' => ->(d) { container(d)['env'].find { |e| e['name'] == 'ALLOW_USER_SIGNUPS' }['value'] = 'open' },
      'proxy trust' => ->(d) { container(d)['env'].find { |e| e['name'] == 'TRUST_PROXY' }['value'] = 'true' },
      'mutable image' => ->(d) { container(d)['image'] = 'ghcr.io/pocket-id/pocket-id:latest' },
      'wrong claim' => ->(d) { pod(d)['volumes'][0]['persistentVolumeClaim']['claimName'] = 'authentik-data' },
      'delete storage' => ->(d) { d[2]['spec']['storageClassName'] = 'local-path' },
      'prunable claim' => ->(d) { d[2]['metadata'].delete('labels') },
      'prunable namespace' => ->(d) { d[0]['metadata'].delete('labels') },
      'wrong secret' => ->(d) { pod(d)['volumes'][3]['secret']['secretName'] = 'authentik-secrets' },
      'optional key' => ->(d) { pod(d)['volumes'][3]['secret']['optional'] = true },
      'host network' => ->(d) { pod(d)['hostNetwork'] = true },
      'root container' => ->(d) { container(d)['securityContext']['runAsUser'] = 0 },
      'broad ingress' => ->(d) { d[1]['spec']['ingress'] = [{}] },
      'broad egress' => ->(d) { d[1]['spec']['egress'] = [{}] },
      'late isolation' => ->(d) { d.push(d.delete_at(1)) }
    }
    mutations.each do |name, change|
      altered = documents
      change.call(altered)
      assert_raises(Minitest::Assertion, name) { check_contract(altered) }
    end
  end
end
