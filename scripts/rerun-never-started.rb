# frozen_string_literal: true

# Re-runs the jobs of a finished workflow run that GitHub never gave a runner.
#
# GitHub cancels a job after 15+ minutes when no hosted macOS runner picks it up
# ("The job was not acquired by Runner of type hosted even after multiple
# attempts"). Nothing in it ran, so running it again is safe, deploys included.
# A job that started is never re-run because of its own result.
#
#   ruby scripts/rerun-never-started.rb <run id>     (rerun-never-started.yml)
#
# Uses `gh` with GH_TOKEN (actions: write, checks: read) and GH_REPO.
require "json"
require "open3"

module RerunNeverStarted
  MESSAGE = "was not acquired by Runner"
  RELEASE = "Release"
  # On a busy day 1.6.132 needed more than two restarts; CI would fill the queue.
  MAX_ATTEMPTS = Hash.new(3).merge(RELEASE => 6).freeze
  # Release asks for this from its own last job, so it is still ending.
  PAUSE = 10
  MAX_PAUSES = 60
  # The next automatic release waits behind every release, and takes under a
  # minute to find it has nothing to do.
  NEWER_PAUSES = 24
  TAG_JOB = "Tag"

  module_function

  # What to do about a finished run, as [action, detail]:
  #   [:none, reason]   nothing to re-run
  #   [:job, job id]    re-run that one job (and the jobs that need it)
  #   [:failed, names]  re-run every unsuccessful job; all of them never started
  #   [:manual, reason] a never-started job was left alone; someone should look
  # The block returns a job's annotation messages. `newer_run` is only called
  # when there is something to re-run: it may wait.
  def plan(run:, jobs:, newer_run:)
    unsuccessful = jobs.reject { |j| %w[success skipped neutral].include?(j["conclusion"]) }
    never = unsuccessful.select { |j| never_started?(j) && yield(j).any? { |m| m.include?(MESSAGE) } }
    return [:none, "no job was left without a runner"] if never.empty?

    names = never.map { |j| j["name"] }.join(", ")
    # The queue has already moved on: its branch is gone or being rebuilt.
    return [:none, "merge queue run"] if run["event"] == "merge_group"
    return [:manual, "#{names}: gave up after #{run['run_attempt']} attempts"] if run["run_attempt"] >= MAX_ATTEMPTS[run["name"]]
    # CI cancels the older run of a branch and Release holds one waiting run, so
    # re-running an old run could knock out the newer one, or upload an old
    # version after a new one.
    return [:manual, "#{names}: a newer run exists for this branch"] if newer_run.call
    return [:job, never.first["id"]] if never.size == 1
    return [:failed, names] if never.size == unsuccessful.size

    # GitHub re-runs one job or all unsuccessful ones; "all" would include a job
    # that really failed.
    [:manual, "#{names}: another job in the run failed for real"]
  end

  # Whether someone re-ran the run since `attempt` ended. An empty attempt says
  # nothing: Release asks while its own run is still ending.
  def rerun_already?(run, attempt) = !attempt.to_s.empty? && run["run_attempt"] > attempt.to_i

  # The run once it has ended, or has been re-run. The block reads it.
  def ended(attempt: nil, pause: ->(seconds) { sleep seconds })
    MAX_PAUSES.times do
      run = yield
      return run if run["status"] == "completed" || rerun_already?(run, attempt)

      pause.call(PAUSE)
    end
    raise "the run has not ended"
  end

  # Whether a newer release run rules out restarting an older one: it released
  # something, or still might. One that ended without tagging a version doesn't.
  # The block reads the newer runs; `tagged` tells whether a finished one tagged.
  def release_in_the_way?(tagged:, pause: ->(seconds) { sleep seconds })
    NEWER_PAUSES.times do
      over, going = yield.partition { |r| r["status"] == "completed" }
      return true if over.any?(&tagged)
      return false if going.empty?

      pause.call(PAUSE)
    end
    true
  end

  def tagged?(jobs) = jobs.any? { |j| j["name"] == TAG_JOB && j["conclusion"] == "success" }

  def newer_run?(base, run)
    list = "#{base}/actions/workflows/#{run['workflow_id']}/runs"
    newer = lambda do |*filter|
      gh("--method", "GET", list, *filter, "-f", "per_page=30")["workflow_runs"].select { |r| r["run_number"] > run["run_number"] }
    end
    return newer.call("-f", "branch=#{run['head_branch']}", "-f", "event=#{run['event']}").any? unless run["name"] == RELEASE

    # All releases share one line, whichever branch a dry run is started from.
    tagged = ->(r) { tagged?(gh("#{base}/actions/runs/#{r['id']}/jobs?per_page=100")["jobs"]) }
    release_in_the_way?(tagged: tagged) { newer.call }
  end

  def never_started?(job)
    job["conclusion"] == "cancelled" && job["runner_id"].to_i.zero? && (job["steps"] || []).empty?
  end

  def gh(*args)
    out, err, status = Open3.capture3("gh", "api", *args)
    raise "gh api #{args.join(' ')}: #{err.strip}" unless status.success?

    out.strip.empty? ? nil : JSON.parse(out)
  end

  def main(run_id, attempt = ENV["RUN_ATTEMPT"])
    raise "run id must be a number" unless run_id.to_s.match?(/\A\d+\z/)

    base = "repos/#{ENV.fetch('GH_REPO')}"
    run = ended(attempt: attempt) { gh("#{base}/actions/runs/#{run_id}") }
    return puts "#{run['name']} run #{run_id} (attempt #{run['run_attempt']}): none it was re-run already" if rerun_already?(run, attempt)

    jobs = gh("#{base}/actions/runs/#{run_id}/jobs?per_page=100")["jobs"]

    action, detail = plan(run: run, jobs: jobs, newer_run: -> { newer_run?(base, run) }) do |job|
      gh("#{base}/check-runs/#{job['id']}/annotations").map { |a| a["message"].to_s }
    end

    case action
    when :job then gh("--method", "POST", "#{base}/actions/jobs/#{detail}/rerun")
    when :failed then gh("--method", "POST", "#{base}/actions/runs/#{run_id}/rerun-failed-jobs")
    when :manual then puts "::warning title=Never-started job not re-run::#{detail}"
    end
    puts "#{run['name']} run #{run_id} (attempt #{run['run_attempt']}): #{action} #{detail}"
  end
end

RerunNeverStarted.main(ARGV[0]) if $PROGRAM_NAME == __FILE__
