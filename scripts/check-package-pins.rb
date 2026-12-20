# frozen_string_literal: true

# Fails if project.yml (what XcodeGen, CI and the shipped builds resolve) and
# Package.swift (what Dependabot reads and bumps) disagree on a package's
# pinned version. Dependabot only edits Package.swift, so without this check a
# bump goes green while every build still compiles the old version.
#
# Every package is pinned exactly (project.yml `exactVersion:`, Package.swift
# `exact:`): the generated project commits no resolved file, so a range would
# float on every release build. A package that appears only in project.yml
# (MPVKit) is deliberately out of Dependabot's reach; one that appears only in
# Package.swift, or with a different version, is drift.
#
#   ruby scripts/check-package-pins.rb
require "yaml"

ROOT = File.expand_path("..", __dir__)

def normalize(url)
  url.to_s.downcase.sub(/\.git\z/, "").chomp("/")
end

swift = File.read(File.join(ROOT, "Package.swift"))
swift_pins = swift.scan(/\.package\(\s*url:\s*"([^"]+)"\s*,\s*(exact|from):\s*"([^"]+)"/)
                  .to_h { |url, kind, version| [normalize(url), [kind, version]] }

packages = YAML.safe_load_file(File.join(ROOT, "project.yml"))["packages"] || {}
yml_pins = packages.values.to_h do |pkg|
  [normalize(pkg["url"]), pkg.key?("exactVersion") ? ["exact", pkg["exactVersion"].to_s] : ["from", pkg["from"].to_s]]
end

errors = []
yml_pins.each do |url, (kind, version)|
  errors << "#{url}: project.yml pins it with #{kind}: #{version.inspect}; use exactVersion" unless kind == "exact"
end
swift_pins.each do |url, (kind, version)|
  errors << "#{url}: Package.swift pins it with #{kind}: #{version.inspect}; use exact:" unless kind == "exact"
  yml = yml_pins[url]
  if yml.nil?
    errors << "#{url}: in Package.swift (#{version.inspect}) but not in project.yml"
  elsif yml[1] != version
    errors << "#{url}: Package.swift #{version.inspect}, project.yml #{yml[1].inspect}"
  end
end

if errors.empty?
  puts "Package pins match (#{swift_pins.size} package(s) shared; #{(yml_pins.keys - swift_pins.keys).size} project.yml-only)."
else
  warn "Package.swift and project.yml disagree:"
  errors.each { |e| warn "  #{e}" }
  warn "Update both (Dependabot only bumps Package.swift)."
  exit 1
end
