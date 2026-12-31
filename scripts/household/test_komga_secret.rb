#!/usr/bin/env ruby
# Offline contracts and shell fixtures only; no Nix, SOPS document, or live API.
# Shell tests substitute synthetic paths into the actual household script body.
# They do not evaluate Nix: the controller must also check disabled/enabled Nix
# evaluation (including an empty config with all gates off) and host closures.
# Set KOMGA_TEST_KEEP_TMPDIR=1 only where the sandbox denies directory removal;
# synthetic fixtures then remain under TMPDIR for the controller to clean up.
require 'minitest/autorun'
require 'open3'
require 'tmpdir'
require 'shellwords'
require 'json'
require 'base64'
require 'rbconfig'

class KomgaSecretTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  SECRETS = File.join(ROOT, 'hosts/nixos/pelargir/secrets')
  KEYS = %w[client-id client-secret].freeze

  def source(name)
    File.read(File.join(SECRETS, name))
  end

  def test_pre_enrollment_gate_and_shared_callers
    helper = source('household.nix')
    assert_includes helper, 'komgaOidcEnabled ? false,'
    assert_includes helper, 'assert builtins.isBool komgaOidcEnabled;'
    block = helper[/\+\+ lib\.optional komgaOidcEnabled \{(.*?)\n    \};/m, 1]
    refute_nil block
    assert_includes block, 'namespace = "media";'
    assert_includes block, 'name = "komga-oidc";'
    assert_includes block, 'prefix = "komga_oidc";'
    assert_equal KEYS, block[/keys = \[(.*?)\];/m, 1].scan(/"([^"]+)"/).flatten
    %w[sops.nix k3s-apply-secrets.nix].each do |name|
      caller = source(name)
      assert_match(/household = import \.\/household\.nix \{.*?inherit lib config;/m, caller)
      assert_includes caller,
                      'komgaOidcEnabled = (import ../../minas-tirith/household/release.nix).komgaOidcEnabled or false;'
    end
    assert_includes source('sops.nix'), '// household.secrets;'
    applier = source('k3s-apply-secrets.nix')
    assert_operator applier.index('${household.script}'), :>, applier.index('get --raw /readyz')
    # No encrypted-document probing or eager Komga path access before enrollment.
    code = helper.lines.reject { |line| line.lstrip.start_with?('#') }.join
    refute_match(/builtins\.(readFile|pathExists)/, code)
    refute_match(/config\.sops\.secrets\.komga/, code)
  end

  def test_declaration_rotation_and_path_only_delivery_contract
    helper = source('household.nix')
    assert_includes helper, 'secretName = app: key: "${app.prefix}_${lib.replaceStrings [ "-" ] [ "_" ] key}";'
    assert_includes helper, 'secretPath = app: key: config.sops.secrets.${secretName app key}.path;'
    assert_match(/lib\.nameValuePair \(secretName app key\) \{\s*sopsFile = \.\.\/\.\.\/\.\.\/\.\.\/secrets\/household\.yaml;\s*key = secretName app key;\s*restartUnits = \[ "k3s-apply-secrets.service" \];/m, helper)
    assert_includes helper, ') app.keys'
    assert_includes helper, ') applications'
    assert_includes helper, 'sources = lib.concatMapStringsSep " " (key: lib.escapeShellArg (secretPath app key)) app.keys;'
    assert_includes helper, '${lib.escapeShellArg "${key}=${secretPath app key}"}'
    refute_includes helper, '--from-literal'
    assert_includes source('k3s-apply-secrets.nix'), 'set -euo pipefail'
  end

  # Extract the production shell rather than maintaining a second implementation.
  # Only Nix interpolation is replaced here; its mapping is checked above.
  def script(paths)
    body = source('household.nix').split("    ''\n", 2).fetch(1).split("    ''\n", 2).first
    substitutions = {
      '${sources}' => paths.values.map { |path| Shellwords.escape(path) }.join(' '),
      '${app.namespace}' => 'media',
      '${app.name}' => 'komga-oidc',
      '${files}' => paths.map { |key, path| "\n  --from-file=#{Shellwords.escape("#{key}=#{path}")} \\" }.join
    }
    substitutions.each { |token, value| body = body.gsub(token) { value } }
    refute_includes body, '${'
    "set -euo pipefail\n#{body}"
  end

  def with_fixture
    dir = Dir.mktmpdir('komga-secret-')
    begin
      # Deliberately include spaces, quotes, shell metacharacters and newlines.
      paths = KEYS.to_h { |key| [key, File.join(dir, "#{key} ' $ fixture")] }
      paths.each { |key, path| File.binwrite(path, "synthetic #{key}\n' $() \\ trailing\n\n") }
      mock = <<~'RUBY'
        require 'json'
        require 'base64'
        File.open(ENV.fetch('CALLS'), 'a') { |f| f.puts(JSON.generate(ARGV)) }
        case ARGV[0, 3]
        when %w[kubectl get namespace]
          exit(ENV['FAIL'] == 'namespace' ? 1 : 0)
        when %w[kubectl create secret]
          exit 1 if ENV['FAIL'] == 'create'
          data = ARGV.grep(/^--from-file=/).to_h do |arg|
            key, path = arg.delete_prefix('--from-file=').split('=', 2)
            [key, Base64.strict_encode64(File.binread(path))]
          end
          puts JSON.generate('data' => data)
        when %w[kubectl apply -f]
          input = STDIN.read
          exit 1 if ENV['FAIL'] == 'apply'
          File.write(ENV.fetch('APPLIED'), input) unless input.empty?
        else
          abort 'unexpected mock invocation'
        end
      RUBY
      # Namespace retries need no Ruby process; keep the bounded-wait test fast
      # even on hosts where starting an interpreter is expensive.
      File.write(File.join(dir, 'k3s'), <<~SH)
        #!/bin/sh
        if [ "$*" = 'kubectl get namespace media' ]; then
          printf '%s\\n' '["kubectl","get","namespace","media"]' >> "$CALLS"
          [ "$FAIL" != namespace ]
          exit $?
        fi
        exec #{Shellwords.escape(RbConfig.ruby)} -e #{Shellwords.escape(mock)} -- "$@"
      SH
      File.chmod(0o700, File.join(dir, 'k3s'))
      File.write(File.join(dir, 'sleep'), "#!/bin/sh\nexit 0\n")
      File.chmod(0o700, File.join(dir, 'sleep'))
      env = {
        'PATH' => "#{dir}:/usr/bin:/bin", 'CALLS' => File.join(dir, 'calls'),
        'APPLIED' => File.join(dir, 'applied'), 'FAIL' => ''
      }
      yield paths, env
    ensure
      FileUtils.remove_entry(dir) unless ENV['KOMGA_TEST_KEEP_TMPDIR'] == '1'
    end
  end

  def calls(env)
    File.exist?(env['CALLS']) ? File.readlines(env['CALLS']).map { |line| JSON.parse(line) } : []
  end

  def test_success_delivers_exact_keys_and_bytes_without_logging_values
    with_fixture do |paths, env|
      out, err, status = Open3.capture3(env, 'bash', '-c', script(paths))
      assert status.success?, err
      assert_empty out
      assert_empty err
      data = JSON.parse(File.read(env['APPLIED'])).fetch('data')
      assert_equal KEYS.sort, data.keys.sort
      paths.each { |key, path| assert_equal File.binread(path), Base64.strict_decode64(data.fetch(key)) }
      create = calls(env).find { |args| args[1] == 'create' }
      assert_equal %w[kubectl create secret generic komga-oidc --namespace media --type=Opaque] +
                   paths.map { |key, path| "--from-file=#{key}=#{path}" } +
                   %w[--dry-run=client -o yaml], create
      assert_includes calls(env), %w[kubectl apply -f -]
      paths.each_value { |path| refute_includes File.read(env['CALLS']), File.binread(path) }
    end
  end

  def test_either_missing_source_fails_before_any_api_call
    KEYS.each do |missing|
      with_fixture do |paths, env|
        File.unlink(paths.fetch(missing))
        out, err, status = Open3.capture3(env, 'bash', '-c', script(paths))
        refute status.success?
        assert_empty out
        assert_includes err, 'required tmpfs secret source missing'
        assert_empty calls(env)
        refute File.exist?(env['APPLIED'])
      end
    end
  end

  def test_missing_namespace_is_bounded_and_does_not_apply
    with_fixture do |paths, env|
      env['FAIL'] = 'namespace'
      _, err, status = Open3.capture3(env, 'bash', '-c', script(paths))
      refute status.success?
      assert_includes err, 'media namespace not ready after 2m'
      assert_equal 61, calls(env).size
      assert calls(env).all? { |args| args == %w[kubectl get namespace media] }
      refute File.exist?(env['APPLIED'])
    end
  end

  def test_create_and_apply_errors_propagate
    %w[create apply].each do |failure|
      with_fixture do |paths, env|
        env['FAIL'] = failure
        _, _, status = Open3.capture3(env, 'bash', '-c', script(paths))
        refute status.success?, "#{failure} failure was swallowed"
        refute File.exist?(env['APPLIED'])
      end
    end
  end
end
