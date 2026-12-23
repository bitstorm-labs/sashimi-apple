# frozen_string_literal: true

# ruby scripts/test/wait_for_merge_test.rb
require "minitest/autorun"
require "stringio"
require "yaml"
require_relative "../wait-for-merge"

class WaitForMergeTest < Minitest::Test
  MERGED = { state: "MERGED", sha: "abc" }.freeze
  WAITING = { state: "OPEN", head: "head", auto: true, queued: false, ci: nil }.freeze
  QUEUED = { state: "OPEN", head: "head", auto: false, queued: true, ci: "success" }.freeze
  FAILED = WAITING.merge(ci: "failure").freeze
  DROPPED = QUEUED.merge(queued: false).freeze

  # Each step is [minutes, what the PR looks like for that long]; the last one
  # stays. Returns the result and the minutes it took.
  # `refresh` is whether a fresh commit could be pushed; @refreshed_at lists the
  # minutes it was asked for.
  def wait(*steps, refresh: false)
    now = 0
    @refreshed_at = []
    asked = lambda do |commit|
      assert_equal "head", commit
      @refreshed_at << now / 60
      refresh
    end
    result = WaitForMerge.new("PR", refresh: asked, clock: -> { now }, pause: ->(s) { now += s }, log: StringIO.new) do
      left = now
      step = steps.find { |minutes, _| (left -= minutes * 60).negative? } || steps.last
      step[1]
    end.run
    [*result, now / 60]
  end

  def test_merges_after_ci_and_a_slow_queue
    assert_equal [:merged, "abc", 330], wait([90, WAITING], [240, QUEUED], [1, MERGED])
  end

  def test_a_closed_pr_stops_at_once
    result, message, minutes = wait([5, WAITING], [1, { state: "CLOSED" }])
    assert_equal [:failed, 5], [result, minutes]
    assert_match(/closed without merging/, message)
  end

  def test_failed_ci_stops_after_the_grace
    result, message, minutes = wait([20, WAITING], [1, FAILED])
    assert_equal [:failed, 35], [result, minutes]
    assert_match(/failed its CI.*re-run this workflow/, message)
  end

  def test_a_rerun_job_within_the_grace_goes_on
    assert_equal [:merged, "abc", 60], wait([20, WAITING], [10, FAILED], [30, WAITING], [1, MERGED])
  end

  # 1.6.132: the next release run found the PR like this and gave up as well.
  def test_a_pr_that_already_failed_gets_a_fresh_run_and_merges
    result = wait([6, FAILED], [40, WAITING], [30, QUEUED], [1, MERGED], refresh: true)
    assert_equal [:merged, "abc", 76], result
    assert_equal [5], @refreshed_at
  end

  def test_failing_again_on_current_main_stops_with_the_message
    result, message, minutes = wait([6, FAILED], [40, WAITING], [1, FAILED], refresh: true)
    assert_equal [:failed, 61], [result, minutes]
    assert_match(/failed its CI again, on current main\. Fix or re-run its CI/, message)
    assert_equal [5], @refreshed_at, "only once per release run"
  end

  def test_a_refresh_that_fails_is_not_tried_again
    result, message, minutes = wait([1, FAILED])
    assert_equal [:failed, 15], [result, minutes]
    assert_match(/failed its CI\. Fix/, message)
    assert_equal [5], @refreshed_at
  end

  # rerun-never-started.yml takes a few minutes to restart them.
  def test_jobs_restarted_soon_after_need_no_fresh_run
    wait([20, WAITING], [3, FAILED], [30, WAITING], [1, MERGED], refresh: true)
    assert_empty @refreshed_at
  end

  def test_only_failed_ci_gets_a_fresh_run
    wait([30, WAITING], [60, QUEUED], [1, DROPPED], refresh: true)
    assert_empty @refreshed_at
    wait([90, QUEUED.merge(ci: "failure")], [1, MERGED], refresh: true)
    assert_empty @refreshed_at
  end

  def test_jobs_that_never_got_a_runner_are_waited_for
    assert_equal [:merged, "abc", 120], wait([120, WAITING.merge(ci: "cancelled")], [1, MERGED])
  end

  def test_a_failed_optional_job_does_not_stop_a_queued_pr
    assert_equal [:merged, "abc", 90], wait([90, QUEUED.merge(ci: "failure")], [1, MERGED])
  end

  def test_a_pr_dropped_from_the_queue_stops_after_the_grace
    result, message, minutes = wait([30, WAITING], [60, QUEUED], [1, DROPPED])
    assert_equal [:failed, 105], [result, minutes]
    assert_match(/taken out of the merge queue/, message)
  end

  def test_the_moment_between_ci_and_the_queue_is_not_a_drop
    assert_equal [:merged, "abc", 62], wait([30, WAITING], [2, DROPPED], [30, QUEUED], [1, MERGED])
  end

  def test_no_answer_from_github_does_not_stop_the_wait
    assert_equal [:merged, "abc", 90], wait([30, WAITING], [30, nil], [30, QUEUED], [1, MERGED])
  end

  def test_an_unknown_queue_state_only_ends_at_the_limit
    result, _, minutes = wait([1, FAILED.merge(queued: nil)])
    assert_equal [:failed, WaitForMerge::LIMIT / 60], [result, minutes]
  end

  def test_the_limit_says_how_to_resume
    result, message, minutes = wait([1, QUEUED])
    assert_equal [:failed, WaitForMerge::LIMIT / 60], [result, minutes]
    assert_match(/did not merge in time.*Re-run this workflow once it merges/, message)
  end

  def test_the_job_outlasts_the_wait_within_githubs_limit
    path = File.expand_path("../../.github/workflows/release.yml", __dir__)
    job = YAML.safe_load(File.read(path), aliases: true)["jobs"]["prepare"]["timeout-minutes"]
    assert_operator job, :>=, WaitForMerge::LIMIT / 60 + 10, "the job stops before the wait can say why"
    assert_operator job, :<, 360, "GitHub stops a job at 6 hours"
  end
end
