# frozen_string_literal: true

# ruby scripts/test/plex_progress_journal_test.rb
#
# Never talks to a real server: JournalRestore runs against FakePlex (an
# in-memory Plex), and the CLI tests run the script against a stub server on
# 127.0.0.1.
require "minitest/autorun"
require "json"
require "tmpdir"
require "open3"
require "socket"
require "stringio"
require "uri"

SCRIPT = File.expand_path("../plex-progress-journal", __dir__)
load SCRIPT

MACHINE = "69138d3f7cc161a1a0472154cae8a6e3103da0bc"
ACCOUNT_UUID = "114c62421aeb44f1"
DEVICE_CLIENT = "journal-device-client-id"
SESSION_START = 1_800_000_000
TOKEN = "Tk9Zz8Yy7Xx6Ww5Vv4Uu"

# In-memory Plex server: the state the restore reads and writes. History
# filters in the query are ignored on purpose, so the script's own filtering
# is what keeps other rows.
class FakePlex
  attr_reader :calls, :items, :history
  attr_accessor :ignore_progress, :unscrobble_keeps_offset, :ignore_sort, :devices, :accounts, :root, :machine

  def initialize(page_size: 1000)
    @machine = MACHINE
    @calls = []
    @items = {}
    @history = []
    @next_history = 100
    @page_size = page_size
    @ignore_progress = false
    @accounts = [
      { "id" => 0, "name" => "" },
      { "id" => 1, "name" => "owner", "thumb" => "https://plex.tv/users/#{ACCOUNT_UUID}/avatar?c=1" },
      { "id" => 7_654_321, "name" => "friend", "thumb" => "https://plex.tv/users/ffffffffffffffff/avatar?c=2" }
    ]
    @devices = [
      { "id" => 5, "clientIdentifier" => DEVICE_CLIENT, "name" => "Apple TV" },
      { "id" => 6, "clientIdentifier" => "other-device", "name" => "Phone" }
    ]
    @root = { "myPlexUsername" => "owner" }
  end

  def add_item(rating_key, view_count:, view_offset: nil, last_viewed_at: nil, type: "movie", parts: {})
    @items[rating_key] = { "ratingKey" => rating_key, "title" => "Title #{rating_key}", "type" => type,
                           "viewCount" => view_count, "viewOffset" => view_offset,
                           "lastViewedAt" => last_viewed_at, "parts" => parts }
  end

  def add_history(rating_key, viewed_at:, device_id: 5, account_id: 1)
    id = (@next_history += 1)
    @history << { "historyKey" => "/status/sessions/history/#{id}", "ratingKey" => rating_key,
                  "viewedAt" => viewed_at, "deviceID" => device_id, "accountID" => account_id }
    id
  end

  def writes = @calls.reject { |c| c[0] == :get && !c[1].start_with?("/:/") }

  def get(path, query = [], headers: {})
    @calls << [:get, path, query]
    q = query.to_h
    case path
    when "/identity" then { "MediaContainer" => { "machineIdentifier" => @machine } }
    when "/" then { "MediaContainer" => @root }
    when "/accounts" then { "MediaContainer" => { "Account" => @accounts } }
    when "/devices"
      devs = @devices.dup
      devs << { "id" => 9, "clientIdentifier" => PlexJournal::CLIENT_IDENTIFIER } if @script_device
      { "MediaContainer" => { "Device" => devs } }
    when %r{\A/library/metadata/(\d+)\z} then metadata(Regexp.last_match(1))
    when "/:/scrobble" then scrobble(q["key"])
    when "/:/unscrobble" then unscrobble(q["key"])
    when "/:/progress" then progress(q["key"], q["time"].to_i)
    when "/status/sessions/history/all"
      @calls.last << headers
      history_page(headers)
    else raise PlexJournal::HTTPError.new("GET #{path}", 404)
    end
  end

  def put(path, query = [])
    @calls << [:put, path, query]
    rk_part = path[%r{\A/library/parts/(\d+)\z}, 1] or raise PlexJournal::HTTPError.new("PUT #{path}", 404)
    q = query.to_h
    @items.each_value do |item|
      part = item["parts"][rk_part] or next
      part["audio"] = q["audioStreamID"].to_i if q.key?("audioStreamID")
      part["subtitle"] = q["subtitleStreamID"].to_i if q.key?("subtitleStreamID")
    end
    nil
  end

  def delete(path)
    @calls << [:delete, path]
    before = @history.size
    @history.reject! { |row| row["historyKey"] == path }
    raise PlexJournal::HTTPError.new("DELETE #{path}", 404) if @history.size == before

    nil
  end

  private

  def metadata(rating_key)
    item = @items[rating_key] or raise PlexJournal::HTTPError.new("GET /library/metadata/#{rating_key}", 404)
    meta = item.reject { |k, v| k == "parts" || v.nil? }
    meta["Media"] = [{ "Part" => item["parts"].map do |id, p|
      streams = [{ "id" => 1, "streamType" => 1 }]
      streams << { "id" => 442_529, "streamType" => 2, "selected" => p["audio"] == 442_529 }
      streams << { "id" => 442_530, "streamType" => 2, "selected" => p["audio"] == 442_530 }
      streams << { "id" => 442_532, "streamType" => 3, "selected" => p["subtitle"] == 442_532 }
      streams.each { |s| s.delete("selected") unless s["selected"] }
      { "id" => id.to_i, "Stream" => streams }
    end }]
    { "MediaContainer" => { "Metadata" => [meta] } }
  end

  def scrobble(key)
    item = @items.fetch(key)
    item["viewCount"] += 1
    item["viewOffset"] = nil
    item["lastViewedAt"] = SESSION_START + 99_999
    @script_device = true
    add_history(key, viewed_at: SESSION_START + 99_999, device_id: 9)
    nil
  end

  def unscrobble(key)
    item = @items.fetch(key)
    item["viewCount"] = 0
    item["viewOffset"] = nil unless @unscrobble_keeps_offset
    item["lastViewedAt"] = nil
    nil
  end

  # Like a real server: a time under about 60 s is ignored (task 20).
  def progress(key, time)
    return if @ignore_progress || time < 60_000

    @items.fetch(key)["viewOffset"] = time
    nil
  end

  def history_page(headers)
    start = headers.fetch("X-Plex-Container-Start", "0").to_i
    size = [headers.fetch("X-Plex-Container-Size", "50").to_i, @page_size].min
    # sort=viewedAt:desc unless ignore_sort: :oldest_first, or :as_added (insertion order).
    ordered = case @ignore_sort
              when :oldest_first then @history.sort_by { |r| r["viewedAt"] }
              when :as_added then @history
              else @history.sort_by { |r| -r["viewedAt"] }
              end
    rows = ordered[start, size] || []
    { "MediaContainer" => { "size" => rows.size, "totalSize" => @history.size, "Metadata" => rows } }
  end
end

class PlexProgressJournalTest < Minitest::Test
  TOKEN_USER = { "id" => 123_456, "uuid" => ACCOUNT_UUID, "username" => "owner" }.freeze

  def journal(entries: {}, parts: {}, **over)
    {
      "sessionStart" => SESSION_START, "serverMachineIdentifier" => MACHINE,
      "accountUUID" => ACCOUNT_UUID, "clientIdentifier" => DEVICE_CLIENT,
      "entries" => entries, "parts" => parts
    }.merge(over.transform_keys(&:to_s))
  end

  def entry(rating_key, view_count:, view_offset: nil, last_viewed_at: nil, type: "movie")
    e = { "ratingKey" => rating_key, "title" => "Title #{rating_key}", "type" => type, "viewCount" => view_count }
    e["viewOffsetMs"] = view_offset if view_offset
    e["lastViewedAt"] = last_viewed_at if last_viewed_at
    e
  end

  def run_restore(plex, raw, apply: true, user: TOKEN_USER, **opts)
    out = StringIO.new
    restore = PlexJournal::JournalRestore.new(PlexJournal::Journal.parse(raw), http: plex, token_user: user, out: out, **opts)
    ok = apply ? restore.restore(apply: true) : restore.restore(apply: false)
    [ok, out.string]
  end

  # --- Watched state, resume point, history ---------------------------------

  def test_watched_item_is_rescrobbled_and_history_deleted
    plex = FakePlex.new
    plex.add_item("47673", view_count: 0) # the session unscrobbled it
    mine1 = plex.add_history("47673", viewed_at: SESSION_START + 60)
    mine2 = plex.add_history("47673", viewed_at: SESSION_START + 120)
    plex.add_history("47673", viewed_at: SESSION_START - 86_400) # before the session

    ok, out = run_restore(plex, journal(entries: { "47673" => entry("47673", view_count: 1, last_viewed_at: 1_700_000_000) }))

    assert ok, out
    assert_equal [[:get, "/:/scrobble", [["key", "47673"], ["identifier", "com.plexapp.plugins.library"]]]],
                 plex.writes.select { |c| c[1] == "/:/scrobble" }
    deleted = plex.writes.select { |c| c[0] == :delete }.map { |c| c[1] }
    assert_includes deleted, "/status/sessions/history/#{mine1}"
    assert_includes deleted, "/status/sessions/history/#{mine2}"
    assert_equal 1, plex.items["47673"]["viewCount"]
    # The pre-session row stays; the scrobble's own row (this script's device) is gone.
    assert_equal [SESSION_START - 86_400], plex.history.map { |r| r["viewedAt"] }
  end

  def test_unwatched_item_with_offset_restores_progress
    plex = FakePlex.new
    plex.add_item("47673", view_count: 1, last_viewed_at: SESSION_START + 50) # watched during the session

    ok, out = run_restore(plex, journal(entries: { "47673" => entry("47673", view_count: 0, view_offset: 120_000) }))

    assert ok, out
    paths = plex.writes.map { |c| c[1] }
    assert_equal ["/:/unscrobble", "/:/progress"], paths
    progress = plex.writes.last[2].to_h
    assert_equal "120000", progress["time"]
    assert_equal "stopped", progress["state"]
    assert_equal 0, plex.items["47673"]["viewCount"]
    assert_equal 120_000, plex.items["47673"]["viewOffset"]
  end

  # Plex ignores /:/progress time=0, so clearing a watched item's resume
  # point unscrobbles and scrobbles back to the journal's count.
  def test_clearing_resume_point_of_watched_item
    plex = FakePlex.new
    plex.add_item("10", view_count: 2, view_offset: 209_000)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 2) }))

    assert ok, out
    assert_equal ["/:/unscrobble", "/:/scrobble", "/:/scrobble"],
                 plex.writes.reject { |c| c[0] == :delete }.map { |c| c[1] }
    assert_equal 2, plex.items["10"]["viewCount"]
    assert_nil plex.items["10"]["viewOffset"]
  end

  # An unwatched item: scrobble (clears the point), then unscrobble. Doesn't
  # count on an unscrobble clearing the point, which no server has confirmed.
  def test_clearing_resume_point_of_unwatched_item
    plex = FakePlex.new
    plex.unscrobble_keeps_offset = true
    plex.add_item("10", view_count: 0, view_offset: 209_000)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 0) }))

    assert ok, out
    assert_equal ["/:/scrobble", "/:/unscrobble"], plex.writes.reject { |c| c[0] == :delete }.map { |c| c[1] }
    assert_equal 0, plex.items["10"]["viewCount"]
    assert_nil plex.items["10"]["viewOffset"]
  end

  # The dry run lists exactly the writes --apply sends, whether or not the
  # server's unscrobble also clears the resume point (unconfirmed).
  def test_dry_run_plan_is_exactly_what_apply_sends
    [false, true].each do |keeps_offset|
      make = lambda do
        plex = FakePlex.new
        plex.unscrobble_keeps_offset = keeps_offset
        plex.add_item("10", view_count: 2, view_offset: 209_000)
        plex
      end
      raw = journal(entries: { "10" => entry("10", view_count: 0) })

      ok, out = run_restore(make.call, raw, apply: false)
      assert ok, out
      plan = out.lines.find { |l| l.start_with?("10 ") }.split("|").last.strip

      plex = make.call
      ok, out = run_restore(plex, raw)
      assert ok, out
      sent = plex.writes.reject { |c| c[0] == :delete }.map { |c| c[1].delete_prefix("/:/") }
      assert_equal "unscrobble, scrobble, unscrobble", plan, "keeps_offset=#{keeps_offset}"
      assert_equal %w[unscrobble scrobble unscrobble], sent, "keeps_offset=#{keeps_offset}"
    end
  end

  # Re-review 2026-12-14: an unscrobble whose server also clears the resume point
  # must not leave the journal's point lost when it already matched before.
  def test_unscrobble_that_clears_the_offset_still_restores_the_journal_point
    plex = FakePlex.new
    plex.unscrobble_keeps_offset = false
    plex.add_item("10", view_count: 2, view_offset: 209_000)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 0, view_offset: 209_000) }))

    assert ok, out
    assert_equal 0, plex.items["10"]["viewCount"]
    assert_equal 209_000, plex.items["10"]["viewOffset"]
  end

  def test_watched_count_above_journal_unscrobbles_then_scrobbles_back
    plex = FakePlex.new
    plex.add_item("10", view_count: 3)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 2) }))

    assert ok, out
    assert_equal ["/:/unscrobble", "/:/scrobble", "/:/scrobble"],
                 plex.writes.reject { |c| c[0] == :delete }.map { |c| c[1] }
    assert_equal 2, plex.items["10"]["viewCount"]
  end

  def test_unchanged_item_sends_no_state_writes
    plex = FakePlex.new
    plex.add_item("10", view_count: 1, view_offset: 5000)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1, view_offset: 5000) }))

    assert ok, out
    assert_empty plex.writes
  end

  def test_history_older_than_session_start_is_kept
    plex = FakePlex.new
    plex.add_item("10", view_count: 1)
    old = plex.add_history("10", viewed_at: SESSION_START - PlexJournal::CLOCK_SKEW - 1)
    skewed = plex.add_history("10", viewed_at: SESSION_START - PlexJournal::CLOCK_SKEW + 30) # ATV clock ahead

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    deleted = plex.writes.select { |c| c[0] == :delete }.map { |c| c[1] }
    assert_equal ["/status/sessions/history/#{skewed}"], deleted
    assert_equal ["/status/sessions/history/#{old}"], plex.history.map { |r| r["historyKey"] }
  end

  def test_history_from_other_devices_accounts_and_items_is_kept
    plex = FakePlex.new
    plex.add_item("10", view_count: 1)
    plex.add_item("11", view_count: 0)
    plex.add_history("10", viewed_at: SESSION_START + 10, device_id: 6)            # another device
    plex.add_history("10", viewed_at: SESSION_START + 10, account_id: 7_654_321)   # another account
    plex.add_history("11", viewed_at: SESSION_START + 10)                          # an item not journaled
    mine = plex.add_history("10", viewed_at: SESSION_START + 10)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    assert_equal [[:delete, "/status/sessions/history/#{mine}"]], plex.writes
    assert_equal 3, plex.history.size
    assert_match(/kept 1 newer history row/, out) # the other device's row on this item and account
  end

  def test_history_is_read_across_pages
    plex = FakePlex.new(page_size: 2)
    plex.add_item("10", view_count: 1)
    5.times { plex.add_history("99", viewed_at: SESSION_START + 1) }
    mine = plex.add_history("10", viewed_at: SESSION_START + 10)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    assert_equal [[:delete, "/status/sessions/history/#{mine}"]], plex.writes
  end

  def test_history_paging_reads_to_total_size_even_past_old_rows
    plex = FakePlex.new(page_size: 2)
    plex.add_item("10", view_count: 1)
    mine = plex.add_history("10", viewed_at: SESSION_START + 10)
    20.times { |i| plex.add_history("10", viewed_at: SESSION_START - 86_400 - i) }

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    assert_equal [[:delete, "/status/sessions/history/#{mine}"]], plex.writes
    starts = plex.calls.select { |c| c[1] == "/status/sessions/history/all" }.map { |c| c[3]["X-Plex-Container-Start"] }
    assert_includes starts, "20" # the last page, though page 1 already held pre-session rows
  end

  def test_history_paging_finds_session_row_after_coincidentally_ordered_first_rows
    plex = FakePlex.new(page_size: 2)
    plex.ignore_sort = :as_added
    plex.add_item("10", view_count: 1)
    plex.add_history("10", viewed_at: SESSION_START - 86_400)     # page 1: newest-first by chance
    plex.add_history("10", viewed_at: SESSION_START - 2 * 86_400)
    plex.add_history("10", viewed_at: SESSION_START - 3 * 86_400) # page 2
    plex.add_history("10", viewed_at: SESSION_START - 4 * 86_400)
    mine = plex.add_history("10", viewed_at: SESSION_START + 10)  # page 3

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    assert_equal [[:delete, "/status/sessions/history/#{mine}"]], plex.writes
    assert_equal 4, plex.history.size
  end

  def test_history_paging_continues_when_server_ignores_sort
    plex = FakePlex.new(page_size: 1)
    plex.ignore_sort = :oldest_first #: page 1 is the old row, page 2 the session row
    plex.add_item("10", view_count: 1)
    old = plex.add_history("10", viewed_at: SESSION_START - 86_400)
    mine = plex.add_history("10", viewed_at: SESSION_START + 10)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    assert_equal [[:delete, "/status/sessions/history/#{mine}"]], plex.writes
    assert_equal ["/status/sessions/history/#{old}"], plex.history.map { |r| r["historyKey"] }
  end

  def test_history_page_cap_warns_and_marks_row_not_ok
    plex = FakePlex.new(page_size: 2)
    plex.add_item("10", view_count: 1)
    6.times { |i| plex.add_history("10", viewed_at: SESSION_START + 100 + i, device_id: 6) }

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }), max_history_pages: 2)
    refute ok
    assert_match(/WARNING 10: history ran past 2 pages/, out)
    assert_match(/MISMATCH history ran past 2 pages/, out)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }), apply: false, max_history_pages: 2)
    refute ok
    assert_match(/ERROR history ran past 2 pages/, out)
  end

  def test_dry_run_reports_error_rows_as_failure
    plex = FakePlex.new
    plex.add_item("10", view_count: 1)
    parts = { "5" => { "partId" => "5", "ratingKey" => "10", "audioStreamID" => 0, "subtitleStreamID" => 0 } }

    ok, out = run_restore(plex, journal(entries: { "11" => entry("11", view_count: 1) }, parts: parts), apply: false)

    refute ok
    assert_empty plex.writes
    assert_match(/ERROR GET \/library\/metadata\/11 -> HTTP 404/, out)
    assert_match(/ERROR part 5 isn't on item 10/, out)
    assert_match(/exit 2/, out)
  end

  def test_dry_run_warns_before_unscrobbling_a_watched_item
    plex = FakePlex.new
    plex.add_item("10", view_count: 3)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 2) }), apply: false)

    assert ok, out
    assert_match(/WARNING 10: unscrobbles a watched item/, out)
  end

  def test_containers_are_skipped
    plex = FakePlex.new
    plex.add_item("20", view_count: 1, type: "episode")
    entries = {
      "30" => entry("30", view_count: 0, type: "season"),
      "40" => entry("40", view_count: 0, type: "show"),
      "20" => entry("20", view_count: 0, type: "episode")
    }

    ok, out = run_restore(plex, journal(entries: entries))

    assert ok, out
    assert_equal ["/:/unscrobble"], plex.writes.map { |c| c[1] }
    refute(plex.calls.any? { |c| c[1].include?("/30") || c[1].include?("/40") })
  end

  # --- Track picks -------------------------------------------------------------

  def test_parts_restore_recorded_audio_and_subtitle
    plex = FakePlex.new
    plex.add_item("47673", view_count: 1, parts: { "83566" => { "audio" => 442_530, "subtitle" => 442_532 } })
    parts = { "83566" => { "partId" => "83566", "ratingKey" => "47673", "audioStreamID" => 442_529, "subtitleStreamID" => 0 } }

    ok, out = run_restore(plex, journal(entries: { "47673" => entry("47673", view_count: 1) }, parts: parts))

    assert ok, out
    assert_equal [[:put, "/library/parts/83566", [["audioStreamID", "442529"], ["subtitleStreamID", "0"]]]], plex.writes
    assert_equal({ "audio" => 442_529, "subtitle" => 0 }, plex.items["47673"]["parts"]["83566"])
  end

  def test_part_with_no_recorded_audio_puts_subtitle_only
    plex = FakePlex.new
    plex.add_item("47673", view_count: 1, parts: { "83566" => { "audio" => 442_530, "subtitle" => 442_532 } })
    parts = { "83566" => { "partId" => "83566", "ratingKey" => "47673", "audioStreamID" => 0, "subtitleStreamID" => 0 } }

    ok, out = run_restore(plex, journal(parts: parts))

    assert ok, out
    assert_equal [[:put, "/library/parts/83566", [["subtitleStreamID", "0"]]]], plex.writes
  end

  def test_part_already_matching_is_not_put
    plex = FakePlex.new
    plex.add_item("47673", view_count: 1, parts: { "83566" => { "audio" => 442_529, "subtitle" => 0 } })
    parts = { "83566" => { "partId" => "83566", "ratingKey" => "47673", "audioStreamID" => 442_529, "subtitleStreamID" => 0 } }

    ok, out = run_restore(plex, journal(parts: parts))

    assert ok, out
    assert_empty plex.writes
  end

  # --- Check table and exit status -------------------------------------------

  def test_table_flags_mismatch_and_exits_nonzero
    plex = FakePlex.new
    plex.ignore_progress = true # the server doesn't take the resume point
    plex.add_item("10", view_count: 0)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 0, view_offset: 120_000) }))

    refute ok
    assert_match(/ratingKey\s*\| title\s*\| viewCount before→now\s*\| viewOffset before→now\s*\| lastViewedAt before→now\s*\| history rows deleted\s*\| OK\?/, out)
    assert_match(/120000→-/, out)
    assert_match(/MISMATCH/, out)
  end

  def test_last_viewed_at_mismatch_is_reported_but_not_a_failure
    plex = FakePlex.new
    plex.add_item("10", view_count: 0)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1, last_viewed_at: 1_700_000_000) }))

    assert ok, out
    assert_match(/Plex can't set lastViewedAt back/, out)
  end

  # --- Dry run and guards ------------------------------------------------------

  def test_dry_run_sends_no_writes
    plex = FakePlex.new
    plex.add_item("47673", view_count: 0, parts: { "83566" => { "audio" => 442_530, "subtitle" => 442_532 } })
    plex.add_history("47673", viewed_at: SESSION_START + 60)
    parts = { "83566" => { "partId" => "83566", "ratingKey" => "47673", "audioStreamID" => 442_529, "subtitleStreamID" => 0 } }

    ok, out = run_restore(plex, journal(entries: { "47673" => entry("47673", view_count: 1) }, parts: parts), apply: false)

    assert ok, out
    assert_empty plex.writes
    assert_match(/DRY RUN/, out)
    assert_match(/scrobble/, out)
    assert_match(/PUT audio 442529, subtitle 0/, out)
    assert_match(/--apply/, out)
  end

  def test_refuses_another_server
    plex = FakePlex.new
    plex.machine = "f" * 40
    plex.add_item("10", view_count: 0)

    error = assert_raises(PlexJournal::Refused) do
      run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))
    end
    assert_match(/another server/, error.message)
    assert_empty plex.writes
  end

  def test_refuses_another_account_token
    plex = FakePlex.new
    plex.add_item("10", view_count: 0)
    other = { "id" => 7_654_321, "uuid" => "ffffffffffffffff", "username" => "friend" }

    error = assert_raises(PlexJournal::Refused) do
      run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }), user: other)
    end
    assert_match(/another account/, error.message)
    assert_empty plex.writes
  end

  def test_owner_account_found_by_server_owner_name_when_thumb_lacks_uuid
    plex = FakePlex.new
    plex.accounts = [{ "id" => 0, "name" => "" }, { "id" => 1, "name" => "owner" }]
    plex.add_item("10", view_count: 1)
    mine = plex.add_history("10", viewed_at: SESSION_START + 1)

    ok, out = run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) }))

    assert ok, out
    assert_equal [[:delete, "/status/sessions/history/#{mine}"]], plex.writes
  end

  def test_refuses_when_account_is_not_on_the_server
    plex = FakePlex.new
    plex.accounts = [{ "id" => 0, "name" => "" }]
    plex.root = { "myPlexUsername" => "someone-else" }

    assert_raises(PlexJournal::Refused) { run_restore(plex, journal(entries: { "10" => entry("10", view_count: 1) })) }
    assert_empty plex.writes
  end

  def test_refuses_journal_with_unsafe_keys
    [
      journal(entries: { "1/../2" => entry("1/../2", view_count: 1) }),
      journal(entries: { "10" => entry("11", view_count: 1) }),
      journal(parts: { "5" => { "partId" => "5", "ratingKey" => "10", "audioStreamID" => -1, "subtitleStreamID" => 0 } }),
      journal(accountUUID: nil)
    ].each do |raw|
      assert_raises(PlexJournal::Refused) { PlexJournal::Journal.parse(raw) }
    end
  end

  # --- CLI against a local stub server -----------------------------------------

  def test_token_never_printed
    with_stub_server do |url|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "j.json")
        File.write(path, JSON.generate(journal(entries: { "47673" => entry("47673", view_count: 1, view_offset: 9000) })))
        env = { "PLEX_URL" => url, "PLEX_TOKEN" => TOKEN, "PLEX_TV_URL" => url }
        host = URI(url).host
        port = URI(url).port.to_s
        [%w[show], %w[restore], %w[restore --apply]].each do |args|
          out, err, status = Open3.capture3(env, "ruby", SCRIPT, args[0], path, *args[1..])
          [out, err].each do |text|
            refute_includes text, TOKEN, args.join(" ")
            refute_includes text, host, args.join(" ")
            refute_includes text, ":#{port}", args.join(" ")
          end
          assert status.success?, "#{args.join(' ')}: #{err}"
        end
      end
    end
    assert(@stub_requests.all? { |r| !r[:target].include?(TOKEN) && r[:token] == TOKEN })
  end

  def test_cli_exits_nonzero_when_a_row_is_not_ok
    with_stub_server(view_offset_sticks: false) do |url|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "j.json")
        File.write(path, JSON.generate(journal(entries: { "47673" => entry("47673", view_count: 1, view_offset: 9000) })))
        env = { "PLEX_URL" => url, "PLEX_TOKEN" => TOKEN, "PLEX_TV_URL" => url }
        out, _err, status = Open3.capture3(env, "ruby", SCRIPT, "restore", path, "--apply")
        assert_equal 1, status.exitstatus, out
      end
    end
  end

  def test_cli_dry_run_exits_2_on_error_rows
    with_stub_server do |url|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "j.json")
        File.write(path, JSON.generate(journal(entries: { "999" => entry("999", view_count: 1) })))
        env = { "PLEX_URL" => url, "PLEX_TOKEN" => TOKEN, "PLEX_TV_URL" => url }
        out, _err, status = Open3.capture3(env, "ruby", SCRIPT, "restore", path)
        assert_equal 2, status.exitstatus, out
      end
    end
  end

  def test_cli_errors_name_the_path_only
    Dir.mktmpdir do |dir|
      path = File.join(dir, "j.json")
      File.write(path, JSON.generate(journal))
      port = TCPServer.open("127.0.0.1", 0).then { |s| s.addr[1].tap { s.close } }
      env = { "PLEX_URL" => "http://127.0.0.1:#{port}", "PLEX_TOKEN" => TOKEN, "PLEX_TV_URL" => "http://127.0.0.1:#{port}" }
      out, err, status = Open3.capture3(env, "ruby", SCRIPT, "restore", path)
      refute status.success?
      refute_includes out + err, "127.0.0.1"
      refute_includes out + err, ":#{port}"
      refute_includes out + err, TOKEN
      assert_match(%r{/api/v2/user}, err)
    end
  end

  def test_cli_requires_env_and_documents_copy_off
    out, _err, status = Open3.capture3("ruby", SCRIPT, "--help")
    assert status.success?
    assert_match(/devicectl device copy from/, out)
    assert_match(/plex-progress-journal-<machineIdentifier>\.json/, out)
    assert_match(/safe to re-run/, out)
    assert_match(/"Sashimi progress\s+journal"/, out)
    assert_match(%r{/:/progress ignores a time under about 60 s}, out)
    assert_match(%r{/:/unscrobble removes pre-session history}, out)
    _out, err, status = Open3.capture3({ "PLEX_URL" => nil, "PLEX_TOKEN" => nil }, "ruby", SCRIPT, "restore", "x.json")
    refute status.success?
    assert_match(/PLEX_URL/, err)
  end

  private

  # A one-item Plex on 127.0.0.1 that also answers plex.tv's /api/v2/user.
  def with_stub_server(view_offset_sticks: true)
    @stub_requests = []
    state = { "viewCount" => 1, "viewOffset" => nil }
    server = TCPServer.open("127.0.0.1", 0)
    thread = Thread.new do
      loop do
        client = server.accept
        request_line = client.gets or (client.close; next)
        method, target = request_line.split
        headers = {}
        while (line = client.gets) && line != "\r\n"
          k, v = line.split(":", 2)
          headers[k.downcase] = v.strip
        end
        @stub_requests << { target: target, token: headers["x-plex-token"] }
        uri = URI(target)
        q = URI.decode_www_form(uri.query.to_s).to_h
        body = case [method, uri.path]
               in ["GET", "/api/v2/user"] then { "id" => 123_456, "uuid" => ACCOUNT_UUID, "username" => "owner" }
               in ["GET", "/identity"] then { "MediaContainer" => { "machineIdentifier" => MACHINE } }
               in ["GET", "/accounts"]
                 { "MediaContainer" => { "Account" => [{ "id" => 1, "thumb" => "https://plex.tv/users/#{ACCOUNT_UUID}/avatar" }] } }
               in ["GET", "/devices"] then { "MediaContainer" => { "Device" => [] } }
               in ["GET", "/status/sessions/history/all"] then { "MediaContainer" => { "size" => 0, "Metadata" => [] } }
               in ["GET", "/library/metadata/47673"]
                 { "MediaContainer" => { "Metadata" => [state.compact.merge("ratingKey" => "47673", "title" => "Title")] } }
               in ["GET", "/:/progress"]
                 state["viewOffset"] = q["time"].to_i if view_offset_sticks
                 {}
               else {}
               end
        payload = JSON.generate(body)
        client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{payload.bytesize}\r\n" \
                     "Connection: close\r\n\r\n#{payload}")
        client.close
      end
    rescue IOError
      nil
    end
    yield "http://127.0.0.1:#{server.addr[1]}"
  ensure
    server&.close
    thread&.kill
  end
end
