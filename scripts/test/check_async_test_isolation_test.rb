# frozen_string_literal: true

# Run: ruby scripts/test/check_async_test_isolation_test.rb

require 'minitest/autorun'
require_relative '../check-async-test-isolation'

class CheckAsyncTestIsolationTest < Minitest::Test
  # The names of the async tests reported as off the main actor.
  def reported(*sources)
    files = sources.each_with_index.to_h { |source, index| ["#{index}.swift", source] }
    CheckAsyncTestIsolation.problems(files).map { |problem| problem[/(\w+\.\w+) is async/, 1] }
  end

  def test_an_async_test_outside_the_main_actor_is_named_with_its_place
    problems = CheckAsyncTestIsolation.problems('A.swift' => <<~SWIFT)
      import XCTest

      final class ATests: XCTestCase {
          func testSlow() async throws {}
      }
    SWIFT
    assert_equal ['A.swift:4: ATests.testSlow is async and not @MainActor'], problems
  end

  def test_a_main_actor_class_is_fine_with_other_attributes_around
    assert_empty reported(<<~SWIFT)
      @MainActor
      @available(iOS 27.0, *)
      final class ATests: XCTestCase {
          func testOne() async {}
      }

      @available(iOS 27.0, *)
      @MainActor private final class BTests: XCTestCase {
          func testTwo()
              async throws {}
      }
    SWIFT
  end

  def test_a_main_actor_method_is_fine_and_its_neighbour_is_not
    assert_equal ['ATests.testOff'], reported(<<~SWIFT)
      final class ATests: XCTestCase {
          @MainActor
          func testOn() async {}

          @available(iOS 27.0, *) @MainActor func testAlsoOn() async {}

          func testOff() async {}
      }
    SWIFT
  end

  def test_sync_tests_helpers_and_other_types_are_left_alone
    assert_empty reported(<<~SWIFT)
      final class ATests: XCTestCase {
          func testSync() throws {}
          func helper() async {}
          func testWith(value: Int) async {}

          private struct Stub {
              func testConnection() async {}
          }
      }

      final class Client {
          func testConnection() async {}
          class func testAll() async {}
      }
    SWIFT
  end

  def test_nonisolated_leaves_the_main_actor
    assert_equal ['ATests.testOff'], reported(<<~SWIFT)
      @MainActor final class ATests: XCTestCase {
          nonisolated func testOff() async {}
      }
    SWIFT
  end

  def test_an_extension_in_another_file_goes_by_its_class
    isolated = "@MainActor\nfinal class ATests: XCTestCase {}"
    plain = 'final class BTests: XCTestCase {}'
    extensions = <<~SWIFT
      extension ATests {
          func testInherited() async {}
      }

      extension BTests {
          func testOff() async {}
      }

      @MainActor
      extension BTests {
          func testOnTheExtension() async {}
      }
    SWIFT
    assert_equal ['BTests.testOff'], reported(isolated, plain, extensions)
  end

  def test_a_base_class_counts
    bases = <<~SWIFT
      @MainActor
      class MainTestCase: XCTestCase {}
      class PlainTestCase: XCTestCase {}
      class MiddleTestCase: MainTestCase {}
    SWIFT
    tests = <<~SWIFT
      final class ATests: MainTestCase {
          func testOne() async {}
      }
      final class BTests: MiddleTestCase {
          func testTwo() async {}
      }
      final class CTests: PlainTestCase, Sendable {
          func testOff() async {}
      }
      final class DTests: ImportedTestCase {
          func testUnknownBase() async {}
      }
    SWIFT
    assert_equal ['CTests.testOff', 'DTests.testUnknownBase'], reported(bases, tests)
  end

  def test_a_reason_allows_a_method_a_class_or_an_extension
    assert_empty reported(<<~SWIFT)
      final class ATests: XCTestCase {
          // off-main: blocks its thread on a semaphore
          // and would deadlock the main actor.
          @available(iOS 27.0, *)
          func testBlocking() async {}
      }

      /// Locks.
      // off-main: proves the lock across threads
      final class BTests: XCTestCase {
          func testLock() async {}
      }

      final class CTests: XCTestCase {}

      // off-main: waits from a background thread
      extension CTests {
          func testWait() async {}
      }
    SWIFT
  end

  def test_an_allow_comment_needs_a_reason_and_to_be_right_above
    assert_equal ['ATests.testNoReason', 'ATests.testApart', 'ATests.testNext'], reported(<<~SWIFT)
      final class ATests: XCTestCase {
          // off-main:
          func testNoReason() async {}

          // off-main: about something else

          func testApart() async {}

          let value = 1 // off-main: trails other code
          func testNext() async {}
      }
    SWIFT
  end

  def test_braces_and_words_in_comments_and_strings_do_not_count
    assert_equal ['ATests.testOff'], reported(<<~'SWIFT')
      final class ATests: XCTestCase {
          // } @MainActor
          /* } /* nested } */ { */
          let text = "} \(name("{")) \" {"
          let raw = #"{ " \ }"#
          let long = """
          } class Other {
          \(values.map { "\($0)}" })
          """

          func testOff() async {}
      }
    SWIFT
  end

  def test_an_attribute_on_an_earlier_declaration_does_not_carry_over
    assert_equal ['ATests.testOff'], reported(<<~SWIFT)
      final class ATests: XCTestCase {
          @MainActor private(set) var count = make()
          @MainActor func helper() {}
          func testOff() async {}
      }
    SWIFT
  end

  def test_a_file_that_cannot_be_read_as_code_fails
    assert_raises(RuntimeError) { reported('final class ATests: XCTestCase {') }
  end
end
