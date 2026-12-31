#!/usr/bin/env ruby
# Local manifest contract only: no cluster, network, credentials, or delivery.
require 'json'
require 'minitest/autorun'
require 'yaml'

class BookOrbitAcquisitionTest < Minitest::Test
  MINAS = File.expand_path('../../..', __dir__)
  NIXOS = File.dirname(MINAS)

  def setup
    @candidate_docs = YAML.load_stream(File.read(File.join(__dir__, 'egress-candidate.yaml')))
    @candidate = @candidate_docs.fetch(0)
    @book = JSON.parse(File.read(File.expand_path('../bookorbit.json', __dir__))).fetch('items')
    @prowlarr = source('prowlarr.yaml')
    @books = source('books-netns.yaml')
    @services = source('readmeabook.yaml')
  end

  def source(name)
    YAML.load_stream(File.read(File.join(MINAS, 'manifests', name))).compact
  end

  def object(docs, kind, name)
    matches = docs.select { |doc| doc['kind'] == kind && doc.dig('metadata', 'name') == name }
    assert_equal 1, matches.length, "expected one #{kind}/#{name}"
    matches.fetch(0)
  end

  def edge(namespace, labels, port)
    {
      'to' => [{
        'namespaceSelector' => { 'matchLabels' => { 'kubernetes.io/metadata.name' => namespace } },
        'podSelector' => { 'matchLabels' => labels }
      }],
      'ports' => [{ 'protocol' => 'TCP', 'port' => port }]
    }
  end

  def test_exact_candidate_object_and_edges
    # Exact shape rejects omitted/empty selectors, split OR peers, ipBlock,
    # extra ports, endPort, UDP, ingress, additional objects and broad rules.
    assert_equal 1, @candidate_docs.length
    assert_equal({
      'apiVersion' => 'networking.k8s.io/v1',
      'kind' => 'NetworkPolicy',
      'metadata' => { 'name' => 'allow-app-to-acquisition-candidate', 'namespace' => 'bookorbit' },
      'spec' => {
        'podSelector' => { 'matchLabels' => { 'app' => 'bookorbit' } },
        'policyTypes' => ['Egress'],
        'egress' => [edge('media', { 'app' => 'prowlarr' }, 9696),
                     edge('books', { 'app' => 'books-netns' }, 8080)]
      }
    }, @candidate)
  end

  def test_source_app_selector_excludes_database
    app = object(@book, 'Deployment', 'bookorbit')
    assert_equal app.dig('metadata', 'namespace'), @candidate.dig('metadata', 'namespace')
    assert_equal app.dig('spec', 'selector'), @candidate.dig('spec', 'podSelector')
    assert_equal app.dig('spec', 'template', 'metadata', 'labels'),
                 @candidate.dig('spec', 'podSelector', 'matchLabels')
    db = object(@book, 'StatefulSet', 'bookorbit-db')
    refute_equal db.dig('spec', 'template', 'metadata', 'labels'),
                 @candidate.dig('spec', 'podSelector', 'matchLabels')
    refute app.dig('spec', 'template', 'spec', 'hostNetwork')
  end

  def test_destinations_match_source_services_and_resolved_pod_ports
    namespaces = source('namespaces.yaml')
    targets = [
      [@prowlarr, @prowlarr, 'prowlarr', 'prowlarr', 'prowlarr', 'http', 9696],
      [@books, @services, 'books-netns', 'gluetun', 'qbittorrent-books', 'qbittorrent', 8080]
    ]
    derived = targets.map do |workloads, services, deployment_name, service_name, container_name, port_name, service_port|
      workload = object(workloads, 'Deployment', deployment_name)
      service = object(services, 'Service', service_name)
      namespace = workload.fetch('metadata').fetch('namespace')
      object(namespaces, 'Namespace', namespace)
      assert_equal namespace, service.dig('metadata', 'namespace')
      assert_equal 'ClusterIP', service.fetch('spec').fetch('type', 'ClusterIP')
      labels = workload.dig('spec', 'template', 'metadata', 'labels')
      assert_equal labels, workload.dig('spec', 'selector', 'matchLabels')
      assert_equal labels, service.dig('spec', 'selector')
      pod = workload.dig('spec', 'template', 'spec')
      refute pod['hostNetwork']
      container = pod.fetch('containers').select { |c| c['name'] == container_name }
      assert_equal 1, container.length
      ports = service.fetch('spec').fetch('ports').select { |p| p['name'] == port_name }
      assert_equal 1, ports.length
      port = ports.fetch(0)
      assert_equal service_port, port.fetch('port')
      assert_equal 'TCP', port.fetch('protocol', 'TCP')
      assert_equal 'http', port.fetch('targetPort')
      resolved = container.fetch(0).fetch('ports').select { |p| p['name'] == port['targetPort'] }
      assert_equal 1, resolved.length
      assert_equal 'TCP', resolved.fetch(0).fetch('protocol', 'TCP')
      edge(namespace, labels, resolved.fetch(0).fetch('containerPort'))
    end
    assert_equal derived, @candidate.dig('spec', 'egress')
    alias_service = object(@services, 'Service', 'prowlarr')
    assert_equal 'books', alias_service.dig('metadata', 'namespace')
    assert_equal 'ExternalName', alias_service.dig('spec', 'type')
    assert_equal 'prowlarr.media.svc.cluster.local', alias_service.dig('spec', 'externalName')
  end

  def test_existing_isolation_remains_a_prerequisite
    deny = object(@book, 'NetworkPolicy', 'default-deny')
    assert_equal({ 'podSelector' => {}, 'policyTypes' => %w[Ingress Egress],
                   'ingress' => [], 'egress' => [] }, deny['spec'])
    dns = object(@book, 'NetworkPolicy', 'allow-dns')
    assert_equal @candidate.dig('spec', 'podSelector'), dns.dig('spec', 'podSelector')
    # The candidate must not already be in the production object list.
    refute @book.any? { |item| item.dig('metadata', 'name') == @candidate.dig('metadata', 'name') }
  end

  def test_documented_download_storage_gap_matches_source
    pod = object(@books, 'Deployment', 'books-netns').dig('spec', 'template', 'spec')
    qbt = pod.fetch('containers').find { |c| c['name'] == 'qbittorrent-books' }
    mount = qbt.fetch('volumeMounts').find { |m| m['mountPath'] == '/downloads' }
    refute_nil mount
    volume = pod.fetch('volumes').find { |v| v['name'] == mount['name'] }
    assert_equal({ 'path' => '/storage/Media/Torrents', 'type' => 'Directory' }, volume['hostPath'])
    refute mount.key?('subPath'), 'download isolation changed; review prerequisite documentation'
    app = object(@book, 'Deployment', 'bookorbit').dig('spec', 'template', 'spec')
    refute app.fetch('volumes').any? { |v| v.key?('hostPath') }
    mounts = app.fetch('containers').fetch(0).fetch('volumeMounts')
    { '/books/dock' => 'bookorbit-dock', '/books/library' => 'bookorbit-managed-library' }.each do |path, claim|
      app_mount = mounts.find { |m| m['mountPath'] == path }
      refute_nil app_mount
      app_volume = app.fetch('volumes').find { |v| v['name'] == app_mount['name'] }
      assert_equal claim, app_volume.dig('persistentVolumeClaim', 'claimName')
    end
    refute mounts.any? { |m| m['mountPath'] == '/downloads' }
  end

  def test_candidate_is_outside_explicit_delivery_inputs
    catalog_path = File.join(MINAS, 'household', 'catalog.nix')
    catalog = File.read(catalog_path)
    assert_includes catalog, 'book = (builtins.fromJSON (builtins.readFile ./bookorbit/bookorbit.json)).items;'
    [catalog_path, File.join(MINAS, 'household', 'release.nix'),
     File.join(NIXOS, 'pelargir', 'manifests.nix')].each do |path|
      text = File.read(path)
      refute_includes text, 'acquisition'
      refute_includes text, 'egress-candidate'
      refute_includes text, @candidate.dig('metadata', 'name')
      refute_match(/readDir|readDirectory/, text, 'directory discovery requires a delivery review')
    end
  end
end
