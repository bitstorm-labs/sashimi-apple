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

  def plan(jobs, name: "CI", event: "pull_request", attempt: 1, newer: false)
    RerunNeverStarted.plan(run: { "name" => name, "event" => event, "run_attempt" => attempt }, jobs: jobs, newer_run: -> { newer }) { |j| [j["message"]] }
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

  # 1.6.132 needed more than two restarts. CI keeps its limit: its queue would fill up.
  def test_a_release_is_restarted_more_often_and_then_says_so
    never = [job(1, "cancelled", never: true), job(2, "cancelled", never: true)]
    assert_equal :failed, plan(never, name: "Release", attempt: 5).first
    assert_equal [:manual, "job1, job2: gave up after 6 attempts"], plan(never, name: "Release", attempt: 6)
    ["CI", "Deploy", "Deploy iOS", "Deploy Mac"].each { |name| assert_equal :manual, plan(never, name: name, attempt: 3).first, name }
  end

  # The name the script looks for; were it changed, releases would fall back to 3.
  def test_the_release_workflow_is_named_release
    assert_equal RerunNeverStarted::RELEASE, workflow("release")["name"]
  end

  def test_the_job_has_time_for_both_waits
    waits = (RerunNeverStarted::MAX_PAUSES + RerunNeverStarted::NEWER_PAUSES) * RerunNeverStarted::PAUSE / 60
    assert_operator workflow("rerun-never-started")["jobs"]["rerun"]["timeout-minutes"], :>=, waits + 5
  end

  def test_a_newer_run_is_never_disturbed
    assert_equal :manual, plan([job(1, "cancelled", never: true)], newer: true).first
  end

  def test_a_run_without_dropped_jobs_never_waits_for_a_newer_one
    asked = false
    RerunNeverStarted.plan(run: { "event" => "push", "run_attempt" => 1 }, jobs: [job(1, "success")], newer_run: -> { asked = true }) { [] }
    refute asked
  end

  # 1.6.132: the next automatic release was waiting, and ended with nothing to do.
  def test_a_newer_release_that_released_nothing_is_not_in_the_way
    assert_equal false, in_the_way?([over("skipped"), over("failure"), over(nil)])
  end

  def test_a_newer_release_that_released_something_is
    assert_equal true, in_the_way?([over("skipped"), over("success")])
  end

  def test_a_newer_release_that_still_might_is
    %w[queued pending in_progress waiting].each { |status| assert_equal true, in_the_way?([{ "status" => status, "id" => 9 }], looks: 3) }
  end

  def test_a_waiting_release_is_given_time_to_find_nothing_to_do
    looks = [[{ "status" => "pending", "id" => 9 }], [{ "status" => "in_progress", "id" => 9 }], [over("skipped")]]
    pauses = 0
    result = RerunNeverStarted.release_in_the_way?(pause: ->(_) { pauses += 1 }, tagged: TAGGED) { looks.shift }
    assert_equal [false, 2], [result, pauses]
  end

  # No use waiting for a second one once the version is out of date.
  def test_a_release_that_is_out_is_not_waited_behind
    pauses = 0
    newer = [{ "status" => "in_progress", "id" => 9 }, over("success")]
    assert RerunNeverStarted.release_in_the_way?(pause: ->(_) { pauses += 1 }, tagged: TAGGED) { newer }
    assert_equal 0, pauses
  end

  TAGGED = ->(run) { RerunNeverStarted.tagged?(run["jobs"]) }

  def over(tag) = { "status" => "completed", "id" => 8, "jobs" => tag ? [{ "name" => "Tag", "conclusion" => tag }] : [] }

  def in_the_way?(newer, looks: 1)
    seen = 0
    result = RerunNeverStarted.release_in_the_way?(pause: ->(_) {}, tagged: TAGGED) { (seen += 1) && newer }
    assert_operator seen, :>=, looks
    result
  end

  # The name the script looks for, and the names it must not mistake for it.
  def test_the_release_has_one_job_named_tag
    assert_equal 1, workflow("release")["jobs"].values.count { |j| j["name"] == RerunNeverStarted::TAG_JOB }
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

  # A person can be quicker: the run is then queued or running again, or over,
  # and there is nothing left to do (not an error, which sends a mail).
  def test_a_run_that_was_rerun_already_is_not_waited_for
    %w[queued in_progress completed].each do |status|
      pauses = 0
      run = RerunNeverStarted.ended(attempt: "1", pause: ->(_) { pauses += 1 }) { { "status" => status, "run_attempt" => 2 } }
      assert_equal [2, 0], [run["run_attempt"], pauses], status
    end
  end

  def test_the_attempt_that_ended_is_still_waited_for
    ["1", "", nil].each do |attempt|
      states = %w[in_progress completed]
      run = RerunNeverStarted.ended(attempt: attempt, pause: ->(_) {}) { { "status" => states.shift, "run_attempt" => 1 } }
      assert_equal "completed", run["status"], attempt.inspect
    end
  end

  def test_nothing_is_rerun_after_someone_else_did
    assert_equal "CI run 5 (attempt 2): none it was re-run already\n", main_output(attempt: "1")
  end

  def test_without_an_attempt_the_run_is_judged_as_before
    ["", nil, "2"].each { |attempt| assert_match(/: job 3$/, main_output(attempt: attempt), attempt.inspect) }
  end

  def test_the_workflow_says_which_attempt_ended
    env = workflow("rerun-never-started")["jobs"]["rerun"]["steps"].last["env"]
    assert_equal "${{ github.event.workflow_run.run_attempt }}", env["RUN_ATTEMPT"]
  end

  # What `main` prints for a finished second attempt with one job left without a runner.
  def main_output(attempt:)
    dropped = job(3, "cancelled", never: true)
    api = lambda do |*args|
      case args.join(" ")
      when %r{/runs/5$}
        { "name" => "CI", "status" => "completed", "event" => "push", "run_attempt" => 2,
          "run_number" => 1, "workflow_id" => 1, "head_branch" => "main" }
      when /jobs\?/ then { "jobs" => [dropped] }
      when /annotations/ then [{ "message" => NOT_ACQUIRED }]
      when /workflows/ then { "workflow_runs" => [] }
      end
    end
    repo = ENV["GH_REPO"]
    ENV["GH_REPO"] = "owner/repo"
    real = RerunNeverStarted.method(:gh)
    RerunNeverStarted.define_singleton_method(:gh, &api)
    capture_io { RerunNeverStarted.main("5", attempt) }.first
  ensure
    RerunNeverStarted.define_singleton_method(:gh, real) if real
    ENV["GH_REPO"] = repo
  end

  # GitHub sends no workflow_run event for a release that Auto release started,
  # so Release has to ask, after every job that could be left without a runner.
  def test_automatic_releases_ask_for_the_restart_themselves
    jobs = workflow("release")["jobs"]
    restart = jobs["restart"]
    refute_nil restart, "nothing restarts a deploy of an automatic release"
    assert_equal jobs.keys - %w[restart cleanup], restart["needs"]
    triggers = workflow("rerun-never-started")
    triggers = triggers["on"] || triggers[true] # YAML reads a bare "on" as true.
    assert triggers["workflow_dispatch"]["inputs"].key?("run_id")
  end

  # 1.6.132: to the jobs after it, a job no runner picked up is "abandoned",
  # which GitHub's documentation doesn't list. The script judges, not the condition.
  def test_the_restart_is_asked_for_whatever_the_results
    condition = workflow("release")["jobs"]["restart"]["if"]
    assert_match(/always\(\)/, condition)
    refute_match(/\.result/, condition)
  end

  # So a condition may only name the results it goes on with. "Not a failure"
  # let a deploy go ahead when the check against a second upload never ran.
  def test_conditions_only_name_the_results_they_go_on_with
    read = 0
    Dir["#{WORKFLOWS}/*.yml"].each do |file|
      workflow(File.basename(file, ".yml"))["jobs"].each do |name, job|
        condition = job["if"].to_s
        results = condition.scan(/needs\.[\w*-]+\.result/).size
        read += results
        good = condition.scan(/needs\.[\w-]+\.result == '(?:success|skipped)'/).size
        assert_equal results, good, "#{File.basename(file)}, #{name}: #{condition}"
      end
    end
    assert_operator read, :>, 0
  end

  WORKFLOWS = File.expand_path("../../.github/workflows", __dir__)

  def workflow(name) = YAML.safe_load(File.read("#{WORKFLOWS}/#{name}.yml"), aliases: true)
end
