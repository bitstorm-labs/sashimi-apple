# frozen_string_literal: true

# ruby scripts/test/plex_fixture_scrub_test.rb
require "minitest/autorun"
require "json"
require "tmpdir"
require "open3"
require "fileutils"

SCRIPT = File.expand_path("../plex-record-fixtures", __dir__)
load SCRIPT

class PlexFixtureScrubTest < Minitest::Test
  # Values shaped like real ones. None of them is real.
  RAW = {
    "MediaContainer" => {
      "machineIdentifier" => "a" * 40,
      "friendlyName" => "Someones Server",
      "Metadata" => [{
        "ratingKey" => "12",
        "title" => "A Movie",
        "thumb" => "/library/metadata/12/thumb/1699",
        "guid" => "plex://movie/5d776b59ad5437001f79c6f8",
        "Guid" => [{ "id" => "imdb://tt0111161" }, { "id" => "tmdb://278" }, { "id" => "tvdb://190" }],
        "Role" => [{ "tag" => "Actor", "thumb" => "https://metadata-static.plex.tv/a/people/abc.jpg" }],
        "Media" => [{ "Part" => [{ "file" => "/mnt/user/media/Movies/A Movie (2020)/A Movie.mkv",
                                  "key" => "/library/parts/9/1/file.mkv" }] }]
      }]
    },
    "user" => {
      "id" => 1_234_567, "uuid" => "0123abcd4567ef89", "username" => "realname",
      "title" => "realname", "email" => "someone@mail.test",
      "thumb" => "https://plex.tv/users/0123abcd4567ef89/avatar?c=123",
      "authToken" => "Ab1Cd2Ef3Gh4Ij5Kl6Mn"
    },
    "resources" => [
      { "name" => "Personal Box", "provides" => "server", "owned" => true,
        "clientIdentifier" => "b" * 40, "accessToken" => "Zz9Yy8Xx7Ww6Vv5Uu4Tt",
        "sourceTitle" => nil, "publicAddress" => "203.0.113.77", "ownerId" => nil,
        "connections" => [
          { "protocol" => "http", "address" => "192.168.1.5", "port" => 32_400,
            "uri" => "http://192.168.1.5:32400", "local" => true, "relay" => false },
          { "protocol" => "https", "address" => "203.0.113.77", "port" => 32_400,
            "uri" => "https://203-0-113-77.0123456789abcdef0123456789abcdef.plex.direct:32400",
            "local" => false, "relay" => false },
          { "protocol" => "https", "address" => "home.someone.test", "port" => 443,
            "uri" => "https://home.someone.test:443", "local" => false, "relay" => false }
        ] },
      { "name" => "Friends Box", "provides" => "server", "owned" => false,
        "clientIdentifier" => "c" * 40, "accessToken" => "Qq1Ww2Ee3Rr4Tt5Yy6Uu",
        "sourceTitle" => "afriend", "ownerId" => 7_654_321, "connections" => [] }
    ],
    "stream" => "/library/streams/5?X-Plex-Token=Ab1Cd2Ef3Gh4Ij5Kl6Mn"
  }.freeze

  def scrubbed
    @scrubbed ||= Scrub.call(RAW)
  end

  def dump(obj) = JSON.generate(obj)

  def test_tokens_become_redacted
    assert_equal "REDACTED", scrubbed["user"]["authToken"]
    assert_equal "REDACTED", scrubbed["resources"][0]["accessToken"]
    assert_includes scrubbed["stream"], "X-Plex-Token=REDACTED"
    refute_includes dump(scrubbed), "Ab1Cd2Ef3Gh4Ij5Kl6Mn"
  end

  def test_private_and_public_ips_become_test_net
    conns = scrubbed["resources"][0]["connections"]
    assert_match(/\A192\.0\.2\.\d+\z/, conns[0]["address"])
    assert_equal "http://#{conns[0]['address']}:32400", conns[0]["uri"]
    assert_match(/\A192\.0\.2\.\d+\z/, scrubbed["resources"][0]["publicAddress"])
    refute_includes dump(scrubbed), "192.168.1.5"
    refute_includes dump(scrubbed), "203.0.113.77"
  end

  def test_plex_direct_and_other_hosts_become_plex_example
    conns = scrubbed["resources"][0]["connections"]
    assert_match(%r{\Ahttps://192-0-2-\d+\.[0-9a-f]{32}\.plex\.example:32400\z}, conns[1]["uri"])
    assert_equal "https://plex.example:32400", conns[2]["uri"]
    assert_equal "plex.example", conns[2]["address"]
    refute_includes dump(scrubbed), "plex.direct"
    refute_includes dump(scrubbed), "someone.test"
    refute_includes dump(scrubbed), "0123456789abcdef0123456789abcdef"
  end

  def test_account_fields_become_owner_and_email_is_gone
    user = scrubbed["user"]
    assert_equal "owner", user["username"]
    assert_equal "owner", user["title"]
    assert_equal "owner", user["email"]
    refute_includes dump(scrubbed), "someone@mail.test"
    refute_includes dump(scrubbed), "realname"
    refute_includes dump(scrubbed), "0123abcd4567ef89"
  end

  def test_resource_names_and_source_title_are_hidden
    owned, shared = scrubbed["resources"]
    assert_equal "Home", owned["name"]
    assert_equal "Movies", shared["name"]
    assert_equal "friend", shared["sourceTitle"]
    assert_nil owned["sourceTitle"]
    refute_includes dump(scrubbed), "afriend"
    refute_includes dump(scrubbed), "Box"
    refute_includes dump(scrubbed), "7654321"
  end

  def test_identifiers_are_stable_fakes
    ids = [scrubbed["MediaContainer"]["machineIdentifier"], scrubbed["resources"][0]["clientIdentifier"],
           scrubbed["resources"][1]["clientIdentifier"]]
    ids.each { |id| assert_match(/\A[0-9a-f]{40}\z/, id) }
    assert_equal 3, ids.uniq.size
    refute_includes ids, "a" * 40
    assert_equal ids, [Scrub.call(RAW)["MediaContainer"]["machineIdentifier"],
                       Scrub.call(RAW)["resources"][0]["clientIdentifier"],
                       Scrub.call(RAW)["resources"][1]["clientIdentifier"]]
  end

  def test_file_paths_lose_the_title_and_plex_tv_thumbs_keep_their_host
    meta = scrubbed["MediaContainer"]["Metadata"][0]
    assert_equal "/media/file-1.mkv", meta["Media"][0]["Part"][0]["file"]
    assert_equal "/library/parts/9/1700000000/file.mkv", meta["Media"][0]["Part"][0]["key"]
    assert_match(%r{\Ahttps://metadata-static\.plex\.tv/fixture/[0-9a-f]{32}\.jpg\z}, meta["Role"][0]["thumb"])
    assert_equal "Home", scrubbed["MediaContainer"]["friendlyName"]
  end

  def test_ports_become_32400
    conns = scrubbed["resources"][0]["connections"]
    assert(conns.all? { |c| c["port"] == 32_400 })
    assert(conns.all? { |c| c["uri"].end_with?(":32400") })
  end

  def test_string_input_returns_string
    assert_kind_of String, Scrub.call(JSON.generate(RAW))
    refute_includes Scrub.call(JSON.generate(RAW)), "192.168.1.5"
  end

  def test_check_passes_on_scrubbed_and_fails_on_raw
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "clean.json"), JSON.pretty_generate(scrubbed))
      _out, status = Open3.capture2e(SCRIPT, "--check", dir)
      assert status.success?, "check should pass on scrubbed output"

      File.write(File.join(dir, "raw.json"), JSON.pretty_generate(RAW))
      out, status = Open3.capture2e(SCRIPT, "--check", dir)
      refute status.success?, "check should fail on raw input"
      assert_includes out, "raw.json"
      # The check names the problem, never the secret.
      refute_includes out, "Ab1Cd2Ef3Gh4Ij5Kl6Mn"
      refute_includes out, "192.168.1.5"
      refute_includes out, "someone@mail.test"
    end
  end

  def test_check_flags_each_leak_kind_on_its_own
    leaks = {
      "token" => { "accessToken" => "Ab1Cd2Ef3Gh4Ij5Kl6Mn" },
      "query" => { "key" => "/a?X-Plex-Token=abc" },
      "ip" => { "uri" => "http://10.0.0.4:32400" },
      "host" => { "thumb" => "https://cdn.someone.test/a.jpg" },
      "plexdirect" => { "x" => "1-2-3-4.0123456789abcdef0123456789abcdef.plex.direct" },
      "email" => { "note" => "mail someone@mail.test" },
      "barehost" => { "connections" => [{ "address" => "home.someone.test" }] },
      "barehost2" => { "host" => "nas.someone.test" },
      "barehost3" => { "publicAddress" => "home.someone.test" },
      "otherscheme" => { "x" => "ws://media.someone.test/x" },
      "otherscheme2" => { "x" => "iva://api.someone.test/1" }
    }
    leaks.each do |name, json|
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, "#{name}.json"), JSON.generate(json))
        _out, status = Open3.capture2e(SCRIPT, "--check", dir)
        refute status.success?, "check should flag #{name}"
      end
    end
  end

  def test_check_allows_test_net_plex_example_and_plex_tv_images
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "ok.json"), JSON.generate(
        "accessToken" => "REDACTED", "uri" => "http://192.0.2.3:32400",
        "uri2" => "https://192-0-2-3.#{'f' * 32}.plex.example:32400",
        "thumb" => "https://metadata-static.plex.tv/a.jpg", "art" => "https://plex.tv/users/0/avatar",
        "address" => "192.0.2.4", "publicAddress" => "home.plex.example",
        "guid" => "plex://movie/abc", "Guid" => [{ "id" => "imdb://tt1" }, { "id" => "tmdb://2" }, { "id" => "tvdb://3" }],
        "ratingImage" => "rottentomatoes://image.rating.ripe", "audienceRatingImage" => "themoviedb://image.rating",
        "productVersion" => "1.42.1.10060-4e8b05daf", "Part" => [{ "key" => "/library/parts/1/2/file.mkv" }]
      ))
      out, status = Open3.capture2e(SCRIPT, "--check", dir)
      assert status.success?, out
    end
  end

  def test_check_fails_on_a_missing_or_empty_directory
    Dir.mktmpdir do |dir|
      _out, status = Open3.capture2e(SCRIPT, "--check", dir)
      refute status.success?, "empty directory must fail"
      _out, status = Open3.capture2e(SCRIPT, "--check", File.join(dir, "missing"))
      refute status.success?, "missing directory must fail"
    end
  end

  # The owner's library and viewing activity: titles, text, external ids,
  # people and watch timestamps never reach the repo.
  LIBRARY = {
    "MediaContainer" => {
      "title1" => "TV Shows", "title2" => "Secret Show", "summary" => "A real show summary.",
      "Directory" => [{ "key" => "2", "title" => "TV Shows", "type" => "show", "agent" => "tv.plex.agents.series",
                        "Location" => [{ "id" => 1, "path" => "/data/tv" }] }],
      "Hub" => [{ "title" => "Shows", "hubIdentifier" => "show", "type" => "show",
                  "Metadata" => [{ "ratingKey" => "7", "title" => "Secret Show", "type" => "show",
                                   "Location" => [{ "path" => "/data/tv/Secret Show (2020)" }] }] }],
      "Metadata" => [{
        "ratingKey" => "8", "type" => "episode", "title" => "The Real Episode", "titleSort" => "Real Episode",
        "grandparentTitle" => "Secret Show", "parentTitle" => "Season 1", "slug" => "the-real-episode",
        "summary" => "Things happen.", "tagline" => "A real tagline.", "studio" => "Real Studio",
        "guid" => "plex://episode/5d776b59ad5437001f79c6f8", "grandparentGuid" => "plex://show/5d776b59ad5437001f79c6f9",
        "Guid" => [{ "id" => "imdb://tt0111161" }, { "id" => "tmdb://278" }, { "id" => "tvdb://190" }],
        "viewCount" => 3, "viewOffset" => 1_234_567, "lastViewedAt" => 1_765_000_000, "addedAt" => 1_765_000_001,
        "updatedAt" => 1_765_000_002, "leafCount" => 10, "viewedLeafCount" => 9, "year" => 2020, "duration" => 3_000_000,
        "CommonSenseMedia" => { "oneLiner" => "Real one-liner." },
        "Image" => [{ "alt" => "The Real Episode", "type" => "coverPoster", "url" => "/library/metadata/8/thumb/1" }],
        "Genre" => [{ "tag" => "Drama" }],
        "Role" => [{ "tag" => "Real Actor", "role" => "Real Character", "tagKey" => "5d7768386f4521001ea9cca1",
                     "thumb" => "https://metadata-static.plex.tv/1/people/14942c0c19746f41d2a6d7b3df0eb28b.jpg" }],
        "Media" => [{ "Part" => [{
          "key" => "/services/iva/assets/501799/video.mp4?fmt=4", "file" => "/data/tv/Secret Show - S01E01.mkv",
          "Stream" => [{ "streamType" => 1, "codec" => "hevc", "displayTitle" => "4K HDR10",
                         "title" => "Secret.Show.S01E01.2160p", "extendedDisplayTitle" => "Secret.Show.S01E01 (4K HDR10)" },
                       { "streamType" => 3, "codec" => "srt", "displayTitle" => "English (SRT)", "title" => "Forced",
                         "extendedDisplayTitle" => "Forced (English SRT)" }]
        }] }],
        "primaryExtraKey" => "/library/metadata/9", "extraGuid" => "iva://api.internetvideoarchive.com/VideoAssets(501799)",
        "trailer" => "file:///data/movies/Secret Show/Secret Show-trailer.mkv"
      }]
    }
  }.freeze

  def library = @library ||= Scrub.call(LIBRARY)

  def test_library_titles_and_text_become_placeholders
    container = library["MediaContainer"]
    episode = container["Metadata"][0]
    show = container["Hub"][0]["Metadata"][0]
    text = JSON.generate(library)
    ["Secret", "Real", "real", "Things happen", "one-liner"].each { |word| refute_includes text, word }
    assert_match(/\ATitle \d+\z/, episode["title"])
    assert_equal show["title"], episode["grandparentTitle"], "same title maps to the same placeholder"
    assert_equal container["title2"], show["title"]
    assert_equal "Season 1", episode["parentTitle"]
    assert_equal "TV Shows", container["title1"]
    assert_equal "TV Shows", container["Directory"][0]["title"]
    assert_equal "/media/tv", container["Directory"][0]["Location"][0]["path"]
    assert_match(%r{\A/media/folder-\d+\z}, show["Location"][0]["path"])
    assert_equal "Shows", container["Hub"][0]["title"]
    assert_equal "Drama", episode["Genre"][0]["tag"]
    assert_equal "A summary.", episode["summary"]
    refute episode.key?("CommonSenseMedia")
    assert_match(/\APerson \d+\z/, episode["Role"][0]["tag"])
    assert_match(/\ACharacter \d+\z/, episode["Role"][0]["role"])
    assert_equal episode["title"], episode["Image"][0]["alt"]
  end

  def test_external_ids_are_faked_but_keep_their_shape
    episode = library["MediaContainer"]["Metadata"][0]
    assert_match(%r{\Aplex://episode/[0-9a-f]{24}\z}, episode["guid"])
    refute_equal "plex://episode/5d776b59ad5437001f79c6f8", episode["guid"]
    ids = episode["Guid"].map { |g| g["id"] }
    assert_match(/\Aimdb:\/\/tt\d+\z/, ids[0])
    assert_match(/\Atmdb:\/\/\d+\z/, ids[1])
    assert_match(/\Atvdb:\/\/\d+\z/, ids[2])
    refute_includes ids, "imdb://tt0111161"
    refute_includes JSON.generate(library), "501799"
    refute_includes JSON.generate(library), "5d7768386f4521001ea9cca1"
  end

  def test_watch_activity_becomes_synthetic
    episode = library["MediaContainer"]["Metadata"][0]
    assert_equal 1, episode["viewCount"]
    assert_equal 600_000, episode["viewOffset"]
    %w[lastViewedAt addedAt updatedAt].each { |k| assert_equal 1_700_000_000, episode[k], k }
    assert_equal 10, episode["leafCount"]
    assert_equal 4, episode["viewedLeafCount"]
    assert_equal 2020, episode["year"]
    assert_equal "8", episode["ratingKey"]
  end

  def test_files_and_stream_titles_lose_the_release_name
    part = library["MediaContainer"]["Metadata"][0]["Media"][0]["Part"][0]
    assert_match(%r{\A/media/file-\d+\.mkv\z}, part["file"])
    video, subtitle = part["Stream"]
    assert_equal "Track", video["title"]
    assert_equal "4K HDR10", video["extendedDisplayTitle"]
    assert_equal "Forced", subtitle["title"]
    assert_equal "English (SRT)", subtitle["extendedDisplayTitle"]
    assert_match(%r{\Afile:///media/file-\d+\.mkv\z}, library["MediaContainer"]["Metadata"][0]["trailer"])
  end

  def test_library_scrub_passes_the_check
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "library.json"), JSON.generate(library))
      out, status = Open3.capture2e(SCRIPT, "--check", dir)
      assert status.success?, out
    end
  end

  def test_network_errors_name_the_path_not_the_host
    Dir.mktmpdir do |dir|
      env = { "PLEX_URL" => "http://127.0.0.1:1", "PLEX_TV_URL" => "http://127.0.0.1:1",
              "PLEX_TOKEN" => "t", "PLEX_ACCOUNT_TOKEN" => "t" }
      out, status = Open3.capture2e(env, SCRIPT, "--out", dir)
      refute status.success?
      assert_includes out, "/api/v2/resources"
      refute_includes out, "127.0.0.1"
      refute_includes out, "clients.plex.tv"
    end
  end

  # Exact air dates, durations, sizes and the timestamps Plex bakes into
  # image and part URLs would let a metadata lookup name the title.
  FINGERPRINTS = {
    "MediaContainer" => {
      "Metadata" => [{
        "ratingKey" => "8", "type" => "episode", "year" => 2016, "originallyAvailableAt" => "2016-03-10",
        "parentIndex" => 3, "index" => 8, "duration" => 2_491_008,
        "audienceRating" => 7.7, "rating" => 8.3, "userRating" => 9.0, "score" => "0.73079",
        "Rating" => [{ "image" => "imdb://image.rating", "value" => 7.7, "type" => "audience" },
                     { "image" => "rottentomatoes://image.rating.ripe", "value" => "8.3", "type" => "critic" }],
        "thumb" => "/library/metadata/8/thumb/1795953260", "art" => "/library/metadata/8/art/1795953261",
        "grandparentTheme" => "/library/metadata/6/theme/1795953262",
        "Image" => [{ "type" => "clearLogo", "url" => "/library/metadata/6/clearLogo/1795953263" }],
        "Marker" => [{ "type" => "credits", "startTimeOffset" => 2_401_234, "endTimeOffset" => 2_491_008 }],
        "UltraBlurColors" => { "topLeft" => "1a2b3c" },
        "Media" => [{ "duration" => 2_491_008, "bitrate" => 24_521, "Part" => [{
          "key" => "/library/parts/83566/1688219384/file.mkv", "duration" => 2_491_008, "size" => 35_077_048_839,
          "Stream" => [{ "streamType" => 1, "bitrate" => 23_877 },
                       { "streamType" => 2, "gainOffset" => -3.21, "lra" => 7.43, "peak" => 0.97, "loudness" => -24.6, "threshold" => "-36.62" }]
        }] }]
      }]
    },
    "Directory" => [{ "key" => "1", "title" => "Movies", "agent" => "a", "createdAt" => 1_759_180_689,
                      "scannedAt" => 1_797_191_961, "contentChangedAt" => 3_778_126 }],
    "resources" => [{ "provides" => "server", "clientIdentifier" => "d" * 40, "owned" => true, "name" => "x",
                      "createdAt" => "2025-09-29T21:16:10Z", "lastSeenAt" => "2026-12-13T02:12:10Z" }]
  }.freeze

  def test_dates_durations_sizes_and_url_timestamps_are_coarsened
    out = Scrub.call(FINGERPRINTS)
    episode = out["MediaContainer"]["Metadata"][0]
    assert_equal "2016-01-01", episode["originallyAvailableAt"]
    assert_equal 2016, episode["year"]
    assert_equal 2_520_000, episode["duration"], "whole minutes"
    assert_equal "/library/metadata/8/thumb/1700000000", episode["thumb"]
    assert_equal "/library/metadata/8/art/1700000000", episode["art"]
    assert_equal "/library/metadata/6/theme/1700000000", episode["grandparentTheme"]
    assert_equal "/library/metadata/6/clearLogo/1700000000", episode["Image"][0]["url"]
    marker = episode["Marker"][0]
    assert_equal [2_400_000, 2_520_000], [marker["startTimeOffset"], marker["endTimeOffset"]]
    assert_equal "000000", episode["UltraBlurColors"]["topLeft"]
    media = episode["Media"][0]
    part = media["Part"][0]
    assert_equal 2_520_000, media["duration"]
    assert_equal 2_520_000, part["duration"]
    assert_equal 25_000, media["bitrate"]
    assert_equal 24_000, part["Stream"][0]["bitrate"]
    assert_equal "/library/parts/83566/1700000000/file.mkv", part["key"]
    assert_equal 35_000_000_000, part["size"]
    resource = out["resources"][0]
    assert_equal "2025-01-01T00:00:00Z", resource["createdAt"]
    assert_equal "2025-01-01T00:00:00Z", resource["lastSeenAt"]
    assert_equal [7.0, 7.0, 7.0], episode.values_at("audienceRating", "rating", "userRating")
    assert_equal [7.0, "7.0"], episode["Rating"].map { |r| r["value"] }
    assert_equal "0.5", episode["score"]
    audio = part["Stream"][1]
    assert_equal [0.0, 0.0, 0.0, 0.0, "0.0"], audio.values_at("gainOffset", "lra", "peak", "loudness", "threshold")
    assert_equal FINGERPRINTS["resources"][0].keys, out["resources"][0].keys, "no keys added"
    assert_equal FINGERPRINTS["MediaContainer"]["Metadata"][0]["UltraBlurColors"].keys, episode["UltraBlurColors"].keys
    section = out["Directory"][0]
    assert_equal [1_700_000_000, 1_700_000_000, 3_778_126], section.values_at("createdAt", "scannedAt", "contentChangedAt")
    text = JSON.generate(out)
    %w[1795953260 1688219384 2491008 03-10 2401234 35077048839 1a2b3c 7.7 8.3 73079 7.43].each { |v| refute_includes text, v }
  end

  # Server/OS versions and the subscription plan narrow down whose account
  # and server this is; they become constants.
  def test_versions_and_subscription_plan_become_constants
    raw = {
      "resources" => [{ "name" => "Box", "provides" => "server", "clientIdentifier" => "d" * 40,
                        "productVersion" => "1.43.6.11212-fa660d0cd", "platformVersion" => "6.18.64-Unraid" }],
      "user" => { "username" => "realname", "subscription" => { "active" => true, "status" => "Active", "plan" => "lifetime" } },
      "MediaContainer" => { "claimed" => true, "machineIdentifier" => "e" * 40, "version" => "1.43.6.11212-fa660d0cd",
                            "apiVersion" => "1.2.5" }
    }
    out = Scrub.call(raw)
    assert_equal Scrub::FIXTURE_VERSION, out["resources"][0]["productVersion"]
    assert_equal Scrub::FIXTURE_VERSION, out["resources"][0]["platformVersion"]
    assert_equal Scrub::FIXTURE_VERSION, out["MediaContainer"]["version"]
    assert_equal "1.2.5", out["MediaContainer"]["apiVersion"], "the API version is Plex's, not the owner's"
    assert_equal Scrub::FIXTURE_PLAN, out["user"]["subscription"]["plan"]
    assert_equal [true, "Active"], out["user"]["subscription"].values_at("active", "status")
    text = JSON.generate(out)
    %w[11212 Unraid lifetime].each { |v| refute_includes text, v }
  end

  # The committed fixtures were scrubbed by this script; re-scrubbing them
  # changes nothing but the constants above.
  def test_committed_fixtures_hold_no_versions_or_plan
    dir = File.expand_path("../../SashimiTests/Fixtures/Plex", __dir__)
    leaks = Dir.glob(File.join(dir, "*.json")).flat_map do |file|
      text = File.read(file)
      %w[Unraid truenas 11212 monthly].select { |v| text.include?(v) }.map { |v| "#{File.basename(file)}: #{v}" }
    end
    assert_empty leaks
  end

  # --rescrub over already-scrubbed fixtures changes nothing.
  def test_rescrub_leaves_scrubbed_fixtures_unchanged
    src = File.expand_path("../../SashimiTests/Fixtures/Plex", __dir__)
    Dir.mktmpdir do |dir|
      Dir.glob(File.join(src, "*.json")).each { |f| FileUtils.cp(f, dir) }
      before = Dir.glob(File.join(dir, "*.json")).sort.to_h { |f| [File.basename(f), File.read(f)] }
      _, err, status = Open3.capture3("ruby", SCRIPT, "--rescrub", dir)
      assert status.success?, err
      after = Dir.glob(File.join(dir, "*.json")).sort.to_h { |f| [File.basename(f), File.read(f)] }
      changed = after.keys.reject { |name| after[name] == before[name] }
      assert_empty changed
    end
  end
end
