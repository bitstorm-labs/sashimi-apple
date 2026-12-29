#!/usr/bin/env ruby
# frozen_string_literal: true

# Every text the apps show has to be in the String Catalog with all of the
# app's languages, or it stays English there.
#
# Goes by what the compiler lists for each file (SWIFT_EMIT_LOC_STRINGS), so
# interpolations and escapes are its business, not ours. Give it a Release
# build: Debug ones hold the demo screens too.
#
# Usage: check-translations.rb <folder with .stringsdata files>...

require 'json'

module CheckTranslations
  CATALOG = File.expand_path('../Shared/Localizable.xcstrings', __dir__)
  LANGUAGES = %w[de es fr ja pt-BR].freeze
  APP_SOURCES = %r{/(?:Shared|Sashimi|SashimiMobile)/[^:]*\.swift\z}

  module_function

  # The app's texts, each with the first place it is used at.
  def used(*folders)
    files = folders.flat_map { |folder| Dir.glob(File.join(folder, '**', '*.stringsdata')).sort }
    files.each_with_object({}) do |file, texts|
      data = JSON.parse(File.read(file, encoding: 'UTF-8'))
      source = data['source'].to_s
      next unless source.match?(APP_SOURCES)

      (data.dig('tables', 'Localizable') || []).each do |text|
        texts[text['key']] ||= "#{source[%r{(?:Shared|Sashimi|SashimiMobile)/[^:]*\z}]}:#{text.dig('location', 'startingLine')}"
      end
    end
  end

  # What is wrong with each text that isn't ready to be shown.
  def problems(texts, catalog)
    strings = catalog.fetch('strings')
    texts.sort.filter_map do |key, place|
      next unless key.gsub(/%(?:\d+\$)?(?:l*[dufx]|@|\.\d+f|%)/, '').match?(/\p{L}/)

      entry = strings[key]
      next if entry && entry['shouldTranslate'] == false

      missing = entry ? LANGUAGES - (entry['localizations'] || {}).keys : nil
      if missing.nil? then "#{place}: #{key.inspect} is not in the catalog"
      elsif missing.any? then "#{place}: #{key.inspect} has no #{missing.join(', ')}"
      end
    end
  end

  def run(*folders)
    texts = used(*folders)
    # A build without the lists would pass for being empty.
    abort "No texts found in #{folders.join(', ')}: is SWIFT_EMIT_LOC_STRINGS on?" if texts.empty?

    found = problems(texts, JSON.parse(File.read(CATALOG, encoding: 'UTF-8')))
    puts found
    abort "#{found.size} of #{texts.size} texts are not translated. Add them to #{CATALOG}." if found.any?
    puts "All #{texts.size} texts are translated."
  end
end

if $PROGRAM_NAME == __FILE__
  abort 'Usage: check-translations.rb <folder>...' if ARGV.empty?
  CheckTranslations.run(*ARGV)
end
