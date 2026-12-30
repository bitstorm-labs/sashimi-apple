#!/usr/bin/env ruby
# frozen_string_literal: true

# Fails when an app would be built with a Swift compiler that loses results in
# optimised builds (#1260) and without the setting that prevents it. Unit tests
# run unoptimised, so they can't see it.
#
# Reads the Release flags of every app target from the generated project, builds
# scripts/optimiser-canary.swift with them and the selected Xcode, and runs it.
# Run after `xcodegen generate`.

require 'json'
require 'open3'
require 'shellwords'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
CANARY = File.join(__dir__, 'optimiser-canary.swift')
APP_TYPES = %w[com.apple.product-type.application com.apple.product-type.app-extension].freeze

def release_flags
  out, err, status = Open3.capture3('xcodebuild', '-project', File.join(ROOT, 'Sashimi.xcodeproj'), '-alltargets',
                                    '-configuration', 'Release', '-showBuildSettings', '-json')
  abort "::error::Could not read the build settings: #{err}" unless status.success?
  apps = JSON.parse(out).select { |t| APP_TYPES.include?(t['buildSettings']['PRODUCT_TYPE']) }
  abort '::error::No app target in Sashimi.xcodeproj' if apps.empty?
  apps.to_h { |t| [t['target'], t['buildSettings'].values_at('SWIFT_OPTIMIZATION_LEVEL', 'OTHER_SWIFT_FLAGS').compact.join(' ')] }
end

def canary(flags)
  Dir.mktmpdir do |dir|
    binary = File.join(dir, 'canary')
    out, built = Open3.capture2e('xcrun', '--sdk', 'macosx', 'swiftc', '-parse-as-library', '-swift-version', '5',
                                 *Shellwords.split(flags), CANARY, '-o', binary)
    abort "::error::The canary doesn't build with #{flags}:\n#{out}" unless built.success?
    out, ran = Open3.capture2e(binary)
    [ran.success?, out]
  end
end

if __FILE__ == $PROGRAM_NAME
  $stdout.sync = true
  puts `xcrun swiftc --version`.lines.first
  release_flags.group_by(&:last).each do |flags, targets|
    names = targets.map(&:first).join(', ')
    ok, out = canary(flags)
    puts "#{names} (#{flags}):", out
    abort "::error::#{names}: optimised builds lose the results of async work. See OTHER_SWIFT_FLAGS in project.yml (#1260)." unless ok
  end
  puts '::notice::This compiler no longer needs OTHER_SWIFT_FLAGS in project.yml (#1260).' if canary('-O').first
end
