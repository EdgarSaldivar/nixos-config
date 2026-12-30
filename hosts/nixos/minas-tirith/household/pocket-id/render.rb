#!/usr/bin/env ruby
# Offline rendering only: never contacts a cluster, DNS, registry, or secret store.
require 'json'
require 'optparse'

module PocketID
  TEMPLATE = File.join(__dir__, 'pocket-id.yaml.in')
  TOKEN = '@@ISSUER_JSON@@'.freeze

  def self.validate_issuer!(issuer)
    # Deliberately accept one canonical origin spelling, without normalization.
    # No paths, ports (including :443), IP literals, userinfo, query or fragment.
    unless issuer.is_a?(String) && issuer.ascii_only? &&
           issuer.match?(/\Ahttps:\/\/[a-z0-9.-]+\z/)
      raise ArgumentError, 'issuer must be an exact lowercase HTTPS DNS origin with no path, port, or suffix'
    end
    host = issuer.delete_prefix('https://')
    labels = host.split('.', -1)
    unless host.length <= 253 && labels.length >= 2 &&
           labels.all? { |label| label.match?(/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/) } &&
           labels.last.match?(/\A[a-z]{2,63}\z/)
      raise ArgumentError, 'issuer must have a fully qualified DNS hostname'
    end
    reserved = %w[localhost local internal invalid test example]
    if reserved.include?(labels.last) ||
       host.match?(/(?:\A|\.)example\.(?:com|net|org)\z/) ||
       %w[auth.saldivar.io id-test.saldivar.io].include?(host)
      raise ArgumentError, 'issuer cannot use a placeholder, experiment origin, or the existing Authentik origin'
    end
    issuer
  end

  def self.render(issuer, template = File.read(TEMPLATE))
    validate_issuer!(issuer)
    unless template.scan(TOKEN).length == 1
      raise ArgumentError, 'template must contain exactly one issuer token'
    end
    result = template.sub(TOKEN, JSON.generate(issuer))
    raise ArgumentError, 'unresolved template token' if result.include?('@@')

    result
  end
end

if $PROGRAM_NAME == __FILE__
  options = {}
  parser = OptionParser.new do |p|
    p.banner = 'Usage: ruby render.rb --issuer CONFIRMED_FINAL_HTTPS_ORIGIN'
    p.on('--issuer URL', 'Required; no default or public routing is supplied') do |value|
      raise OptionParser::InvalidArgument, 'issuer supplied twice' if options.key?(:issuer)

      options[:issuer] = value
    end
  end
  begin
    parser.parse!
    raise ArgumentError, 'unexpected positional arguments' unless ARGV.empty?

    # Compute the entire output before writing; invalid input emits no manifest.
    $stdout.write(PocketID.render(options[:issuer]))
  rescue ArgumentError, OptionParser::ParseError => e
    warn "#{e.message}\n#{parser}"
    exit 2
  end
end
