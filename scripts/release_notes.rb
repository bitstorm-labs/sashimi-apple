# frozen_string_literal: true

# TestFlight "What to Test" notes, short enough for a tester to read.
#
# Used by the beta lanes in fastlane/Fastfile and runnable on its own:
#
#   ruby scripts/release_notes.rb ios                 # notes for HEAD
#   ruby scripts/release_notes.rb tvos ios-v1.6.36-beta1 v1.6.40-beta1
#
# Why this exists: the lanes used to call
# `changelog_from_git_commits(tag_match_pattern: "v*-beta.*")`. Our tags are
# `v1.6.40-beta1` (no dot after "beta"), so the only tag that pattern ever
# matched was the ancient v1.2.0-beta.4 -- every 1.6.x build pasted ~220
# commits (everything since July) into TestFlight.
#
# Rules:
#   * RELEASE_NOTES (the Release workflow's `notes` input) wins, verbatim.
#   * Otherwise: the version so far (#1147), newest build first. This build's
#     part covers the commits since the previous tag OF THE SAME PLATFORM, and
#     each earlier beta of the version has a part of its own.
#   * Only user-facing feat/fix subjects, prefixes/scopes/PR numbers stripped,
#     sentence-cased, de-duplicated, at most MAX_BULLETS bullets per build.
#   * Never longer than TestFlight's 4000-character limit: the oldest builds go
#     first, and the last line says how many changes were left out.
require "open3"
require_relative "release_tag"

module ReleaseNotes
  MAX_CHARS = 4000
  MAX_BULLETS = 6
  MAX_BULLET_CHARS = 200
  HEADER = "What to test:"
  FALLBACK = "General fixes and improvements"

  # git-describe --match globs, one per platform's tag namespace. `v[0-9]*`
  # (not `v*`) so the tvOS pattern can never pick up an ios-/mac- tag, and no
  # "beta" in the pattern so -beta2 / -rc1 re-releases are found too.
  TAG_PATTERNS = {
    tvos: "v[0-9]*",
    ios: "ios-v[0-9]*",
    mac: "mac-v[0-9]*"
  }.freeze

  TAG_PREFIXES = { tvos: "v", ios: "ios-v", mac: "mac-v" }.freeze

  # A commit scoped to one platform is noise in another platform's notes.
  PLATFORM_SCOPES = {
    tvos: %w[tvos appletv atv],
    ios: %w[ios iphone ipad mobile],
    mac: %w[mac macos catalyst]
  }.freeze

  CONVENTIONAL = /\A(?<type>[a-z]+)(?:\((?<scope>[^)]*)\))?!?:\s*(?<desc>.+)\z/i

  module_function

  # Returns the notes text for `platform` (:tvos, :ios or :mac).
  # `current_tag` is excluded from the previous-tag search, so this works
  # whether or not the release tag already points at HEAD.
  def for_platform(platform, head: "HEAD", current_tag: nil, override: ENV.fetch("RELEASE_NOTES", nil),
                   repo: Dir.pwd)
    return clamp(override.strip) if override && !override.strip.empty?

    version = ReleaseTag.version(current_tag) || project_version(head, repo: repo)
    earlier = earlier_betas(platform, version, head: head, exclude: current_tag, repo: repo)
    # Where the version starts: the platform's last tag of any other version.
    name = "#{TAG_PREFIXES.fetch(platform.to_sym)}#{version}"
    own = version ? [name, "#{name}-*"] : []
    start = previous_tag(platform, head: head, exclude: [current_tag, *own], repo: repo)

    points = [head, *earlier, start]
    builds = points.each_cons(2).map { |to, from| subjects(from, to, repo: repo) }
    betas = [ReleaseTag.beta(current_tag), *earlier.map { |tag| ReleaseTag.beta(tag) }]
    format_version(betas.zip(builds), platform, version)
  end

  # This platform's earlier betas of `version` that `head` contains, newest first.
  def earlier_betas(platform, version, head: "HEAD", exclude: nil, repo: Dir.pwd)
    return [] unless version

    pattern = "#{TAG_PREFIXES.fetch(platform.to_sym)}#{version}-beta*"
    out, status = Open3.capture2e("git", "tag", "--list", pattern, "--merged", head, chdir: repo)
    raise "git tag failed: #{out}" unless status.success?

    (out.split - [exclude]).select { |tag| ReleaseTag.beta(tag) }.sort_by { |tag| -ReleaseTag.beta(tag) }
  end

  # project.yml's version, for a deploy started without a tag. nil without one.
  def project_version(head, repo: Dir.pwd)
    out, status = Open3.capture2e("git", "show", "#{head}:project.yml", chdir: repo)
    status.success? ? out[/^\s*MARKETING_VERSION:\s*"?(\d+\.\d+\.\d+)/, 1] : nil
  end

  # The nearest tag of this platform reachable from `head`, or nil.
  # `exclude`: tags or globs to skip.
  def previous_tag(platform, head: "HEAD", exclude: nil, repo: Dir.pwd)
    pattern = TAG_PATTERNS.fetch(platform.to_sym)
    args = ["git", "describe", "--tags", "--abbrev=0", "--match", pattern]
    Array(exclude).each { |tag| args += ["--exclude", tag] unless tag.to_s.empty? }
    out, status = Open3.capture2e(*args, head, chdir: repo)
    status.success? ? out.strip : nil
  end

  # Commit subjects in previous..head, newest first, merges excluded. With no
  # previous tag, only the last 50 commits (never the whole history).
  def subjects(previous, head = "HEAD", repo: Dir.pwd)
    range = previous ? ["#{previous}..#{head}"] : ["-n", "50", head]
    out, status = Open3.capture2e("git", "log", "--no-merges", "--format=%s", *range, chdir: repo)
    raise "git log failed: #{out}" unless status.success?

    out.lines.map(&:strip).reject(&:empty?)
  end

  # Pure formatting: list of commit subjects -> notes text.
  def format_notes(subject_list, platform)
    format_version([[nil, subject_list]], platform, nil)
  end

  # Pure formatting for a whole version. `builds`: [beta number or nil, commit
  # subjects] pairs, newest build first; the first is the one being shipped.
  def format_version(builds, platform, version)
    seen = {}
    current, *earlier = builds.map { |beta, list| [beta, bullets(list, platform, seen)] }
    earlier.reject! { |_, lines| lines.empty? }

    header = earlier.any? && current[0] ? "What to test in beta #{current[0]}:" : HEADER
    text = clamp(section(header, current[1].empty? ? [FALLBACK] : current[1]))
    until earlier.empty?
      beta, lines = earlier.first
      left_out = earlier_changes(earlier.drop(1).sum { |_, rest| rest.size }, version)
      longer = "#{text}\n\n#{section("Beta #{beta}:", lines)}"
      break if (longer + left_out).length > MAX_CHARS

      text = longer
      earlier.shift
    end
    clamp(text + earlier_changes(earlier.sum { |_, rest| rest.size }, version))
  end

  # The last line, for the builds that didn't fit.
  def earlier_changes(count, version)
    count.zero? ? "" : "\n\nAnd #{count} earlier #{count == 1 ? 'change' : 'changes'} in #{version}"
  end

  # A header and at most MAX_BULLETS bullets, with the rest counted.
  def section(header, lines)
    shown = lines.first(MAX_BULLETS)
    hidden = lines.size - shown.size
    shown += ["And #{hidden} smaller #{hidden == 1 ? 'fix' : 'fixes'}"] if hidden.positive?
    ([header] + shown.map { |line| "• #{line}" }).join("\n")
  end

  # Tester-facing lines for the commit subjects, skipping any already in `seen`.
  def bullets(subject_list, platform, seen)
    subject_list.filter_map do |subject|
      line = user_facing(subject, platform)
      next unless line

      key = line.downcase.gsub(/[^a-z0-9]+/, " ").strip
      next if seen[key]

      seen[key] = true
      line
    end
  end

  # One commit subject -> a tester-facing sentence, or nil to drop it.
  def user_facing(subject, platform)
    match = CONVENTIONAL.match(subject.strip)
    return nil unless match
    return nil unless %w[feat fix].include?(match[:type].downcase)

    scope = match[:scope].to_s.downcase.gsub(/[^a-z]/, "")
    other_platforms = PLATFORM_SCOPES.reject { |p, _| p == platform.to_sym }.values.flatten
    return nil if other_platforms.include?(scope)

    text = match[:desc]
    text = text.gsub(/\s*\(#\d+\)/, "")                 # "(#123)" PR numbers
    text = text.gsub(/[;,]?\s*\b\d+\.\d+\.\d+\b\s*\z/, "") # trailing "; 1.6.40" version stamp
    text = text.sub(/\s*(\.\.\.|…)\z/, "")              # GitHub-truncated titles
    text = text.strip.sub(/[.;,:]\z/, "")
    return nil if text.empty?
    return nil if text =~ /\A(bump|release|version)\b/i

    text = "#{text[0, MAX_BULLET_CHARS - 1].rstrip}…" if text.length > MAX_BULLET_CHARS
    sentence_case(text)
  end

  # "up next works" -> "Up next works", but "iOS", "tvOS", "iPad" stay as-is.
  def sentence_case(text)
    first_word = text[/\A\S+/].to_s
    return text if first_word =~ /\A[a-z]+[A-Z]/

    text[0].upcase + text[1..]
  end

  def clamp(text)
    return text if text.length <= MAX_CHARS

    "#{text[0, MAX_CHARS - 1]}…"
  end
end

if $PROGRAM_NAME == __FILE__
  platform = (ARGV[0] || "ios").to_sym
  abort "usage: #{$PROGRAM_NAME} tvos|ios|mac [from-tag] [to-ref]" unless ReleaseNotes::TAG_PATTERNS.key?(platform)
  if ARGV[1]
    puts ReleaseNotes.format_notes(ReleaseNotes.subjects(ARGV[1], ARGV[2] || "HEAD"), platform)
  else
    puts ReleaseNotes.for_platform(platform, current_tag: ENV.fetch("RELEASE_TAG", nil))
  end
end
