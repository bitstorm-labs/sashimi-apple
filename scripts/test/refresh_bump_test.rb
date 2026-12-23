# frozen_string_literal: true

# ruby scripts/test/refresh_bump_test.rb
# scripts/refresh-bump.sh against throwaway repositories.
require "minitest/autorun"
require "fileutils"
require "open3"
require "tmpdir"

class RefreshBumpTest < Minitest::Test
  SCRIPTS = File.expand_path("..", __dir__)
  BRANCH = "release/v1.6.2"
  BOT = "github-actions[bot]"

  def setup
    @dir = Dir.mktmpdir
    @origin = "#{@dir}/origin.git"
    @repo = "#{@dir}/repo"
    sh "git", "init", "-q", "--bare", "-b", "main", @origin, at: @dir
    sh "git", "clone", "-q", @origin, @repo, at: @dir
    git "checkout", "-q", "-B", "main"
    git "config", "user.name", BOT
    git "config", "user.email", "bot@example.com"
    FileUtils.mkdir_p("#{@repo}/scripts")
    %w[bump-version.sh check-version.sh refresh-bump.sh].each { |f| FileUtils.cp("#{SCRIPTS}/#{f}", "#{@repo}/scripts/") }
    project "1.6.1"
    commit "app", "main"
    @old_main = git("rev-parse", "HEAD")
    project "1.6.2"
    commit "chore: 1.6.2", BRANCH
    @bump = git("rev-parse", "HEAD")
    git "checkout", "-q", "--detach", @old_main
  end

  def teardown = FileUtils.rm_rf(@dir)

  def test_the_bump_moves_onto_current_main
    File.write("#{@repo}/fix.txt", "the flaky test, fixed")
    commit "fix", "main"
    main = git("rev-parse", "HEAD")

    ok, out = refresh
    assert ok, out
    assert_equal [main], git("log", "--format=%P", "-1", remote(BRANCH)).split
    assert_equal "project.yml", git("diff", "--name-only", main, remote(BRANCH))
    assert_equal 3, git("show", "#{remote(BRANCH)}:project.yml").scan("MARKETING_VERSION: 1.6.2").size
    assert_equal main, remote("main")
    assert_equal 1, git("worktree", "list").lines.size, "left its work folder behind"
  end

  # The workflow reads the new commit from here on a dry run.
  def test_the_new_commit_is_known_locally
    refresh
    assert_equal remote(BRANCH), git("rev-parse", "refs/remotes/origin/#{BRANCH}")
  end

  def test_a_bump_already_on_current_main_still_gets_a_new_commit
    sleep 1.1 # git's clock has whole seconds; in real life hours pass
    ok, out = refresh
    assert ok, out
    refute_equal @bump, remote(BRANCH)
    assert_equal [@old_main], git("log", "--format=%P", "-1", remote(BRANCH)).split
  end

  def test_a_branch_that_moved_meanwhile_is_left_alone
    assert_left_alone(/moved on/, expected: @old_main)
  end

  def test_somebody_elses_fix_is_not_thrown_away
    git "checkout", "-q", "--detach", @bump
    git "config", "user.name", "A person"
    File.write("#{@repo}/fix.txt", "by hand")
    commit "fix", BRANCH
    assert_left_alone(/somebody else/, expected: git("rev-parse", "HEAD"))
  end

  def test_nothing_is_pushed_once_main_has_the_version_or_a_later_one
    %w[1.6.2 1.6.10].each do |version|
      project version
      commit "main at #{version}", "main" # not the bump's message: made in the same second it would be the same commit
      assert_left_alone(/already at #{version}/)
    end
  end

  def test_the_token_is_masked_and_not_kept
    _, out = refresh(token: "s3cret")
    refute_match(/s3cret/, out)
    assert_match(/^::add-mask::/, out)
    refute_match(/basic|s3cret/i, File.read("#{@repo}/.git/config"))
  end

  private

  def assert_left_alone(message, expected: @bump)
    before = remote(BRANCH)
    ok, out = refresh(expected: expected)
    refute ok
    assert_match message, out
    assert_equal before, remote(BRANCH)
  end

  # PATH has no xcodegen, like the runner.
  def refresh(expected: @bump, token: nil)
    env = { "PATH" => "/usr/bin:/bin", "PUSH_TOKEN" => token }
    out, status = Open3.capture2e(env, "scripts/refresh-bump.sh", "1.6.2", BRANCH, expected, chdir: @repo)
    [status.success?, out]
  end

  def project(version)
    File.write("#{@repo}/project.yml", "        MARKETING_VERSION: #{version}\n" * 3)
  end

  def commit(message, branch)
    git "add", "-A"
    git "commit", "-q", "-m", message
    git "push", "-q", "origin", "HEAD:refs/heads/#{branch}"
  end

  def remote(branch) = git("ls-remote", "origin", "refs/heads/#{branch}").split.first

  def git(*args) = sh("git", *args, at: @repo)

  def sh(*command, at:)
    out, status = Open3.capture2e(*command, chdir: at)
    raise "#{command.join(' ')}: #{out}" unless status.success?

    out.strip
  end
end
