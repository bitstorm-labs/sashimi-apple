# frozen_string_literal: true

# Waits for the Release workflow's version-bump PR to merge and prints the merge
# commit as "sha=<commit>" (release.yml appends that to GITHUB_OUTPUT).
#
#   ruby scripts/wait-for-merge.rb <pull request url> <version>
#
# The merge queue may take 240 minutes ("main: merge queue" ruleset) after the
# PR's own CI, and GitHub stops any job at 360. Raise LIMIT if the queue's time
# goes up. It stops sooner when the PR was closed, or when for GRACE minutes
# nothing was going to merge it: its CI failed, or it was taken out of the
# queue. The grace leaves time to re-run a flaky job.
#
# CI that failed is given one fresh run on current main first, whether it failed
# now or in an earlier release run that left the PR open (refresh-bump.sh). Once
# only: failing again there is a real failure.
#
# Uses `gh` with GH_TOKEN and GH_REPO; CI_TOKEN (actions: read) reads the CI
# result, as RELEASE_TOKEN has no access to Actions. PUSH_TOKEN pushes the
# refreshed bump.
require "json"
require "open3"

class WaitForMerge
  LIMIT = 345 * 60
  GRACE = 15 * 60
  # Failed CI may only be missing a job that never got a machine, which
  # rerun-never-started.yml restarts within a few minutes.
  SETTLE = 5 * 60
  PAUSE = 30
  FAILED_CI = "failed its CI"
  RESUME = "Re-run this workflow once it merges (it releases the merged bump without bumping again)."
  REQUEUE = "Fix or re-run its CI, then re-run this workflow: it queues the same PR again, " \
            "or releases the bump if that has merged."

  # The block reads the PR: { state:, sha:, head:, auto:, queued:, ci: }, or nil
  # if GitHub didn't answer. queued is nil when that part is unknown.
  # `refresh` gets the PR's commit and says whether a fresh one replaced it.
  def initialize(url, refresh:, clock: -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }, pause: ->(s) { sleep s }, log: $stderr, &read)
    @url = url
    @refresh = refresh
    @clock = clock
    @pause = pause
    @log = log
    @read = read
  end

  # [:merged, commit] or [:failed, message]
  def run
    start = @clock.call
    loop do
      # One failed request must not end a release that waits for hours.
      pull = @read.call
      return [:merged, pull[:sha]] if pull && pull[:state] == "MERGED"
      return [:failed, "#{@url} was closed without merging."] if pull && pull[:state] == "CLOSED"

      now = @clock.call
      note(stuck(pull), now) if pull
      refresh(pull) if pull && @reason == FAILED_CI && now - @since >= SETTLE
      return [:failed, "#{@url} #{@reason}#{' again, on current main' if @refreshed && @reason == FAILED_CI}. #{REQUEUE}"] if @reason && now - @since >= GRACE
      return [:failed, "#{@url} did not merge in time; check its CI. #{RESUME}"] if now - start >= LIMIT

      @pause.call(PAUSE)
    end
  end

  private

  # Why nothing is going to merge this PR, or nil.
  def stuck(pull)
    @lined_up ||= pull[:auto] || pull[:queued]
    return nil if pull[:queued] != false
    return FAILED_CI if pull[:ci] == "failure"

    "was taken out of the merge queue" if @lined_up && !pull[:auto]
  end

  # Once, whether it works or not: this must never go round in circles.
  def refresh(pull)
    return if @tried

    @tried = true
    @refreshed = @refresh.call(pull[:head])
    @log.puts(@refreshed ? "Gave the PR a fresh CI run on current main." : "Couldn't give the PR a fresh CI run.")
    @reason = nil if @refreshed
  end

  def note(reason, now)
    return if reason == @reason

    @reason = reason
    @since = now
    @log.puts(reason ? "The PR #{reason}; stopping in #{GRACE / 60} minutes if that stays so." : "The PR is on its way again.")
  end
end

module GitHubPull
  QUEUE = "query($url: URI!) { resource(url: $url) { ... on PullRequest { mergeQueueEntry { state } } } }"

  module_function

  def read(url)
    pull = gh("pr", "view", url, "--json", "state,mergeCommit,headRefOid,autoMergeRequest") or return nil
    queue = gh("api", "graphql", "-f", "query=#{QUEUE}", "-f", "url=#{url}")&.dig("data", "resource")
    { state: pull["state"], sha: pull.dig("mergeCommit", "oid"), head: pull["headRefOid"], auto: !pull["autoMergeRequest"].nil?,
      queued: queue && !queue["mergeQueueEntry"].nil?, ci: ci(pull["headRefOid"]) }
  end

  # "failure" only when a job really failed: jobs that never got a runner make
  # the run "cancelled", and those are re-run (rerun-never-started.yml).
  def ci(commit)
    runs = gh("api", "repos/#{ENV.fetch('GH_REPO')}/actions/workflows/ci.yml/runs?head_sha=#{commit}&event=pull_request&per_page=1",
              token: ENV["CI_TOKEN"])
    runs&.dig("workflow_runs", 0, "conclusion")
  end

  # The bump on current main, lined up to merge again. Its output goes to the
  # log: ours is the step's output.
  def refresh(url, version, commit)
    system("scripts/refresh-bump.sh", version, "release/v#{version}", commit, out: :err) or return false
    system("gh", "pr", "merge", url, "--auto", "--squash", out: :err)
    true
  end

  def gh(*args, token: nil)
    out, err, status = Open3.capture3(token.to_s.empty? ? {} : { "GH_TOKEN" => token }, "gh", *args)
    return JSON.parse(out) if status.success?

    warn "gh #{args.first(2).join(' ')}: #{err.strip}"
    nil
  rescue JSON::ParserError => e
    warn "gh #{args.first(2).join(' ')}: #{e.message.lines.first}"
    nil
  end
end

if $PROGRAM_NAME == __FILE__
  url, version = ARGV.fetch(0), ARGV.fetch(1)
  refresh = ->(commit) { GitHubPull.refresh(url, version, commit) }
  result, detail = WaitForMerge.new(url, refresh: refresh) { GitHubPull.read(url) }.run
  if result == :merged
    warn "Merged as #{detail}"
    puts "sha=#{detail}"
  else
    warn "::error title=Version bump not merged::#{detail}"
    exit 1
  end
end
