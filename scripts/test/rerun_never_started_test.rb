# frozen_string_literal: true

# ruby scripts/test/rerun_never_started_test.rb
require "minitest/autorun"
require "yaml"
require_relative "../rerun-never-started"

class RerunNeverStartedTest < Minitest::Test
  NOT_ACQUIRED = "The job was not acquired by Runner of type hosted even after multiple attempts"

  def job(id, conclusion, never: false, message: nil)
    { "id" => id, "name" => "job#{id}", "conclusion" => conclusion, "message" => message || (never ? NOT_ACQUIRED : "other"),
      "runner_id" => never ? 0 : 7, "steps" => never ? [] : [{ "name" => "Checkout" }] }
  end

  def plan(jobs, event: "pull_request", attempt: 1, newer: false)
    RerunNeverStarted.plan(run: { "event" => event, "run_attempt" => attempt }, jobs: jobs, newer_run: newer) { |j| [j["message"]] }
  end

  def test_one_never_started_job_is_rerun_on_its_own
    assert_equal [:job, 2], plan([job(1, "success"), job(2, "cancelled", never: true), job(3, "skipped")])
  end

  def test_one_never_started_job_does_not_drag_a_real_failure_along
    assert_equal [:job, 2], plan([job(1, "failure"), job(2, "cancelled", never: true)])
  end

  def test_several_never_started_jobs_are_rerun_together
    assert_equal [:failed, "job1, job2"], plan([job(1, "cancelled", never: true), job(2, "cancelled", never: true), job(3, "success")])
  end

  def test_several_never_started_jobs_beside_a_real_failure_are_left_alone
    assert_equal :manual, plan([job(1, "cancelled", never: true), job(2, "cancelled", never: true), job(3, "failure")]).first
  end

  def test_real_failures_and_cancelled_running_jobs_are_not_rerun
    assert_equal :none, plan([job(1, "failure"), job(2, "cancelled")]).first
  end

  def test_a_job_cancelled_before_it_started_by_a_newer_push_is_not_rerun
    superseded = job(1, "cancelled", never: true, message: "Canceling since a higher priority waiting request exists")
    assert_equal :none, plan([superseded]).first
  end

  def test_a_job_that_started_is_not_rerun_even_with_the_message
    assert_equal :none, plan([job(1, "failure", message: NOT_ACQUIRED), job(2, "cancelled", message: NOT_ACQUIRED)]).first
  end

  def test_stops_after_the_last_attempt
    never = [job(1, "cancelled", never: true)]
    assert_equal :job, plan(never, attempt: 2).first
    assert_equal :manual, plan(never, attempt: 3).first
  end

  def test_a_newer_run_is_never_disturbed
    assert_equal :manual, plan([job(1, "cancelled", never: true)], newer: true).first
  end

  def test_merge_queue_runs_are_left_to_the_queue
    assert_equal :none, plan([job(1, "cancelled", never: true)], event: "merge_group").first
  end

  def test_a_run_that_is_still_ending_is_waited_for
    states = %w[in_progress in_progress completed]
    pauses = []
    run = RerunNeverStarted.ended(pause: ->(s) { pauses << s }) { { "status" => states.shift } }
    assert_equal ["completed", 2], [run["status"], pauses.size]
  end

  def test_a_run_that_never_ends_is_an_error
    assert_raises(RuntimeError) { RerunNeverStarted.ended(pause: ->(_) {}) { { "status" => "in_progress" } } }
  end

  # GitHub sends no workflow_run event for a release that Auto release started,
  # so Release has to ask, after every job that could be left without a runner.
  def test_automatic_releases_ask_for_the_restart_themselves
    folder = File.expand_path("../../.github/workflows", __dir__)
    jobs = YAML.safe_load(File.read("#{folder}/release.yml"), aliases: true)["jobs"]
    restart = jobs["restart"]
    refute_nil restart, "nothing restarts a deploy of an automatic release"
    assert_equal jobs.keys - %w[restart cleanup], restart["needs"]
    asked = YAML.safe_load(File.read("#{folder}/rerun-never-started.yml"), aliases: true)
    triggers = asked["on"] || asked[true] # YAML reads a bare "on" as true.
    assert triggers["workflow_dispatch"]["inputs"].key?("run_id")
  end
end
