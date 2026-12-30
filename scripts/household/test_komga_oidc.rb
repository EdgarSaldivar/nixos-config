require 'minitest/autorun'
require 'yaml'

class KomgaOidcContractTest < Minitest::Test
  MANIFEST = File.expand_path('../../hosts/nixos/minas-tirith/manifests/komga.yaml', __dir__)

  def setup
    @docs = YAML.load_stream(File.read(MANIFEST))
    @deployment, @service = @docs
    @container = @deployment.dig('spec', 'template', 'spec', 'containers').fetch(0)
    @env = @container.fetch('env')
  end

  def test_app_shape_and_direct_port
    assert_equal 2, @docs.length
    assert_equal ['Deployment', 'Service'], [@deployment, @service].map { |doc| doc.fetch('kind') }
    [@deployment, @service].each do |doc|
      assert_equal 'media', doc.dig('metadata', 'namespace')
      assert_equal 'komga', doc.dig('metadata', 'name')
    end
    assert_equal 1, @deployment.dig('spec', 'replicas')
    assert_equal 'Recreate', @deployment.dig('spec', 'strategy', 'type')
    assert_equal({ 'app' => 'komga' }, @deployment.dig('spec', 'selector', 'matchLabels'))
    assert_equal({ 'kubernetes.io/hostname' => 'minas-tirith' },
                 @deployment.dig('spec', 'template', 'spec', 'nodeSelector'))
    assert_equal false, @deployment.dig('spec', 'template', 'spec', 'enableServiceLinks')
    assert_equal 'komga', @container.fetch('name')
    assert_equal [{ 'name' => 'http', 'containerPort' => 25600, 'hostPort' => 25600 }],
                 @container.fetch('ports')
    assert_equal({ 'app' => 'komga' }, @service.dig('spec', 'selector'))
    assert_equal [{ 'name' => 'http', 'port' => 25600, 'targetPort' => 'http' }],
                 @service.dig('spec', 'ports')
  end

  def test_pocket_id_registration_and_local_account_policy
    names = @env.map { |entry| entry.fetch('name') }
    assert_equal names.uniq, names
    assert_equal %w[
      TZ JAVA_TOOL_OPTIONS KOMGA_OAUTH2ACCOUNTCREATION
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_PROVIDER
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_CLIENTNAME
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_SCOPE
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_AUTHORIZATIONGRANTTYPE
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_REDIRECTURI
      SPRING_SECURITY_OAUTH2_CLIENT_PROVIDER_POCKETID_ISSUERURI
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_CLIENTID
      SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_CLIENTSECRET
    ].sort, names.sort
    values = @env.to_h { |entry| [entry.fetch('name'), entry['value']] }
    assert_equal 'false', values.fetch('KOMGA_OAUTH2ACCOUNTCREATION')
    assert_equal 'pocketid', values.fetch('SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_PROVIDER')
    assert_equal 'Pocket ID', values.fetch('SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_CLIENTNAME')
    assert_equal 'openid,profile,email', values.fetch('SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_SCOPE')
    assert_equal 'authorization_code', values.fetch('SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_AUTHORIZATIONGRANTTYPE')
    assert_equal 'https://id.saldivar.io', values.fetch('SPRING_SECURITY_OAUTH2_CLIENT_PROVIDER_POCKETID_ISSUERURI')
    assert_equal 'https://komga.saldivar.io/login/oauth2/code/pocketid',
                 values.fetch('SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_REDIRECTURI')
  end

  def test_credentials_only_reference_required_secret_keys
    { 'CLIENTID' => 'client-id', 'CLIENTSECRET' => 'client-secret' }.each do |property, key|
      entry = @env.find { |item| item['name'] == "SPRING_SECURITY_OAUTH2_CLIENT_REGISTRATION_POCKETID_#{property}" }
      assert_nil entry['value']
      assert_equal({ 'secretKeyRef' => { 'name' => 'komga-oidc', 'key' => key } }, entry.fetch('valueFrom'))
    end
  end
end
