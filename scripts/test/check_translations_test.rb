# frozen_string_literal: true

# Run: ruby scripts/test/check_translations_test.rb

require 'minitest/autorun'
require 'tmpdir'
require_relative '../check-translations'

class CheckTranslationsTest < Minitest::Test
  def catalog(strings)
    { 'strings' => strings }
  end

  def translated(languages = CheckTranslations::LANGUAGES)
    { 'localizations' => languages.to_h { |language| [language, {}] } }
  end

  def test_a_translated_text_is_fine
    assert_empty CheckTranslations.problems({ 'Play %@' => 'a' }, catalog('Play %@' => translated))
  end

  def test_a_text_that_is_not_in_the_catalog_is_named_with_its_place
    problems = CheckTranslations.problems({ 'Info List' => 'Shared/A.swift:3' }, catalog({}))
    assert_equal ['Shared/A.swift:3: "Info List" is not in the catalog'], problems
  end

  def test_every_language_is_needed
    problems = CheckTranslations.problems({ 'List' => 'a' }, catalog('List' => translated(%w[de es fr])))
    assert_equal ['a: "List" has no ja, pt-BR'], problems
  end

  def test_what_has_nothing_to_translate_is_left_alone
    texts = { '%@ (%lld)' => 'a', '•' => 'a', '%1$@: %2$lld%%' => 'a', '' => 'a', 'Sashimi' => 'a' }
    assert_empty CheckTranslations.problems(texts, catalog('Sashimi' => { 'shouldTranslate' => false }))
  end

  def test_only_the_apps_own_files_count
    Dir.mktmpdir do |folder|
      { 'App' => '/x/repo/Shared/Views/A.swift', 'Tests' => '/x/repo/SashimiTests/A.swift',
        'Package' => '/x/SourcePackages/checkouts/Nuke/Sources/B.swift' }.each do |name, source|
        File.write(File.join(folder, "#{name}.stringsdata"), JSON.generate(
          source: source, tables: { Localizable: [{ key: "L’#{name}", location: { startingLine: 7 } }] }
        ))
      end
      assert_equal({ 'L’App' => 'Shared/Views/A.swift:7' }, CheckTranslations.used(folder))
    end
  end
end
