#!/usr/bin/env ruby
# Offline rendering only: never contacts a cluster, DNS, registry, or secret store.
# The image digest is an input. This file neither knows nor guesses one.
require 'json'
require 'optparse'

module PocketIDGateway
  TEMPLATE = File.join(__dir__, 'oauth2-proxy.yaml.in')
  TOKEN = '@@OAUTH2_PROXY_IMAGE_JSON@@'.freeze
  REPOSITORY = 'quay.io/oauth2-proxy/oauth2-proxy'.freeze
  IMAGE_FORMAT = /\A#{Regexp.escape(REPOSITORY)}:v[0-9]+\.[0-9]+\.[0-9]+(?:-alpine)?@sha256:[0-9a-f]{64}\z/.freeze

  def self.validate_image!(image)
    # Upstream repository, release tag and digest together, lowercase hex only.
    # Format is all that can be checked here; resolving the digest is live work.
    unless image.is_a?(String) && image.ascii_only? && image.match?(IMAGE_FORMAT)
      raise ArgumentError, "image must be #{REPOSITORY}:vX.Y.Z[-alpine]@sha256:<64 lowercase hex>"
    end
    image
  end

  def self.render(image, template = File.read(TEMPLATE))
    validate_image!(image)
    unless template.scan(TOKEN).length == 1
      raise ArgumentError, 'template must contain exactly one image token'
    end
    result = template.sub(TOKEN, JSON.generate(image))
    raise ArgumentError, 'unresolved template token' if result.include?('@@')

    result
  end
end

if $PROGRAM_NAME == __FILE__
  options = {}
  parser = OptionParser.new do |p|
    p.banner = 'Usage: ruby render.rb --image REPOSITORY:TAG@sha256:DIGEST'
    p.on('--image REF', 'Required; the controller resolves and records this pin') do |value|
      raise OptionParser::InvalidArgument, 'image supplied twice' if options.key?(:image)

      options[:image] = value
    end
  end
  begin
    parser.parse!
    raise ArgumentError, 'unexpected positional arguments' unless ARGV.empty?

    # Compute the entire output before writing; invalid input emits no manifest.
    $stdout.write(PocketIDGateway.render(options[:image]))
  rescue ArgumentError, OptionParser::ParseError => e
    warn "#{e.message}\n#{parser}"
    exit 2
  end
end
