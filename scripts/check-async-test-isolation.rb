#!/usr/bin/env ruby
# frozen_string_literal: true

# XCTest drops some of the failures an async test raises off the main thread
# (#1222), so every async test runs on the main actor: its class (or a base
# class), the extension it is in or the method itself is @MainActor.
#
# A test that has to run off the main thread says why, above the method, its
# class or its extension:
#
#     // off-main: blocks its thread on a semaphore
#
# Such a test collects its wrong answers and throws or asserts them once, at
# the end.
#
# Usage: check-async-test-isolation.rb [<folder or file>...]

require 'strscan'

module CheckAsyncTestIsolation
  ROOT = File.expand_path('..', __dir__)
  DEFAULT_PATHS = %w[SashimiTests SashimiMobileTests].freeze

  ALLOW = /\A\s*off-main:\s*\S/
  MODIFIERS = %w[final private public internal fileprivate open override nonisolated static class dynamic indirect].freeze
  TYPE_WORDS = %w[class extension struct enum actor protocol].freeze

  Token = Struct.new(:text, :line)
  Type = Struct.new(:name, :superclass, :main, :allowed, :extension, :path)
  Test = Struct.new(:type, :name, :main, :nonisolated, :allowed, :path, :line)

  module_function

  # The code as tokens, without comments and string contents, and the text of
  # each line that holds only a comment (or nothing).
  def lex(source)
    scanner = StringScanner.new(source)
    tokens = []
    comments = Hash.new { |hash, line| hash[line] = +'' }
    line = 1
    until scanner.eos?
      if scanner.scan(/\n/)
        line += 1
      elsif scanner.scan(%r{//})
        comments[line] << scanner.scan(/[^\n]*/)
      elsif scanner.scan(%r{/\*})
        line += skip_block_comment(scanner)
      elsif scanner.check(/#*"/)
        line += skip_string(scanner)
      elsif (word = scanner.scan(/@?`?[A-Za-z_]\w*`?/))
        tokens << Token.new(word.delete('`'), line)
      elsif (other = scanner.scan(/[{}()\[\]<>:,.=]|\S/))
        tokens << Token.new(other, line)
      else
        scanner.scan(/[ \t\r]+/) || scanner.getch
      end
    end
    [tokens, comments]
  end

  # Returns the number of lines passed. Swift's block comments nest.
  def skip_block_comment(scanner)
    depth = 1
    lines = 0
    while depth.positive? && !scanner.eos?
      if scanner.scan(%r{/\*})
        depth += 1
      elsif scanner.scan(%r{\*/})
        depth -= 1
      elsif scanner.getch == "\n"
        lines += 1
      end
    end
    lines
  end

  # Passes a string literal, plain, multiline or raw, with its interpolations.
  # Returns the number of lines passed.
  def skip_string(scanner)
    hashes = scanner.scan(/#*/)
    quote = scanner.scan(/"""/) || scanner.scan(/"/)
    closing = quote + hashes
    lines = 0
    until scanner.eos? || scanner.skip(Regexp.new(Regexp.escape(closing)))
      if scanner.skip(Regexp.new(Regexp.escape("\\#{hashes}(")))
        lines += skip_interpolation(scanner)
      elsif hashes.empty? && scanner.skip(/\\[^\n]/)
        next
      elsif scanner.getch == "\n"
        lines += 1
      end
    end
    lines
  end

  def skip_interpolation(scanner)
    depth = 1
    lines = 0
    while depth.positive? && !scanner.eos?
      if scanner.check(/#*"/)
        lines += skip_string(scanner)
      else
        case scanner.getch
        when '(' then depth += 1
        when ')' then depth -= 1
        when "\n" then lines += 1
        end
      end
    end
    lines
  end

  # The attributes and modifiers in front of the keyword at `index`, and the
  # line the declaration starts on.
  def prefix(tokens, index)
    words = []
    start = tokens[index].line
    at = index - 1
    while at >= 0
      if tokens[at].text == ')' && (open = opening_parenthesis(tokens, at))
        # "@available(...)" or "private(set)": go on with the word before "(".
        at = open - 1
        next
      end
      word = tokens[at].text
      break unless word.start_with?('@') || MODIFIERS.include?(word)

      words << word
      start = tokens[at].line
      at -= 1
    end
    [words, start]
  end

  # The index of the "(" that the ")" at `closing` closes.
  def opening_parenthesis(tokens, closing)
    depth = 0
    closing.downto(0) do |at|
      depth += 1 if tokens[at].text == ')'
      depth -= 1 if tokens[at].text == '('
      return at if depth.zero?
    end
    nil
  end

  def allow_comment?(comment)
    comment.sub(%r{\A/+}, '').match?(ALLOW)
  end

  # Whether the comment lines right above (or on) `line` allow it.
  def allowed?(comments, code_lines, line)
    return true if comments.key?(line) && allow_comment?(comments[line])

    at = line - 1
    while at.positive? && comments.key?(at) && !code_lines.key?(at)
      return true if allow_comment?(comments[at])

      at -= 1
    end
    false
  end

  # The types and the async tests of one file.
  def parse(source, path)
    tokens, comments = lex(source)
    code_lines = tokens.to_h { |token| [token.line, true] }
    types = []
    tests = []
    scopes = []
    pending = nil
    parens = 0
    tokens.each_with_index do |token, index|
      following = tokens[index + 1]&.text
      case token.text
      when '(', '[' then parens += 1
      when ')', ']' then parens -= 1
      when '{'
        scopes << (parens.zero? ? pending : nil)
        pending = nil if parens.zero?
      when '}'
        raise "#{path}:#{token.line}: unbalanced braces" if scopes.empty?

        scopes.pop
      when *TYPE_WORDS
        next unless following&.match?(/\A[A-Za-z_]/) && !%w[func var let subscript].include?(following)
        next if index.positive? && [':', '.', ','].include?(tokens[index - 1].text)

        words, start = prefix(tokens, index)
        pending = type_at(tokens, index, words, allowed?(comments, code_lines, start), path)
        types << pending
      when 'func'
        type = scopes.last
        next unless type.is_a?(Type) && following&.start_with?('test') && async_without_parameters?(tokens, index + 2)

        words, start = prefix(tokens, index)
        tests << Test.new(type, following, words.include?('@MainActor'), words.include?('nonisolated'),
                          allowed?(comments, code_lines, start), path, token.line)
      end
    end
    raise "#{path}: unbalanced braces" unless scopes.empty?

    [types, tests]
  end

  def type_at(tokens, index, words, allowed, path)
    at = index + 1
    name = tokens[at].text
    while tokens[at + 1]&.text == '.'
      at += 2
      name = tokens[at].text
    end
    at = skip_generics(tokens, at + 1)
    superclass = nil
    if tokens[at]&.text == ':'
      at += 1
      at += 1 while tokens[at]&.text&.start_with?('@')
      at += 2 while tokens[at + 1]&.text == '.'
      superclass = tokens[at]&.text
    end
    Type.new(name, superclass, words.include?('@MainActor'), allowed, tokens[index].text == 'extension', path)
  end

  def skip_generics(tokens, at)
    return at unless tokens[at]&.text == '<'

    depth = 0
    loop do
      depth += 1 if tokens[at].text == '<'
      depth -= 1 if tokens[at].text == '>'
      at += 1
      return at if depth.zero? || tokens[at].nil?
    end
  end

  def async_without_parameters?(tokens, at)
    tokens[at]&.text == '(' && tokens[at + 1]&.text == ')' && tokens[at + 2]&.text == 'async'
  end

  # The class of this name, the one in the same file first (private helpers may
  # share a name across files).
  def find_class(classes, name, path)
    found = classes.fetch(name, [])
    found.find { |type| type.path == path } || found.first
  end

  def chain(classes, name, path)
    links = []
    while (type = find_class(classes, name, path)) && !links.include?(type)
      links << type
      name = type.superclass
      path = type.path
    end
    [links, name]
  end

  # `sources` maps a path to its text. Returns one line per problem.
  def problems(sources)
    parsed = sources.map { |path, source| parse(source, path) }
    types = parsed.flat_map(&:first)
    classes = types.reject(&:extension).group_by(&:name)
    parsed.flat_map(&:last).map do |test|
      links, root = chain(classes, test.type.name, test.path)
      # A base class from elsewhere counts by its name.
      next unless root.to_s.end_with?('TestCase')
      next if test.allowed || test.type.allowed || links.first&.allowed
      next if test.main
      next if !test.nonisolated && (test.type.main || links.any?(&:main))

      "#{test.path}:#{test.line}: #{test.type.name}.#{test.name} is async and not @MainActor"
    end.compact
  end

  def sources(paths)
    files = paths.flat_map { |path| File.directory?(path) ? Dir.glob(File.join(path, '**', '*.swift')).sort : [path] }
    files.to_h { |file| [file.delete_prefix("#{ROOT}/"), File.read(file, encoding: 'UTF-8')] }
  end
end

if $PROGRAM_NAME == __FILE__
  paths = ARGV.empty? ? CheckAsyncTestIsolation::DEFAULT_PATHS.map { |path| File.join(CheckAsyncTestIsolation::ROOT, path) } : ARGV
  problems = CheckAsyncTestIsolation.problems(CheckAsyncTestIsolation.sources(paths))
  unless problems.empty?
    puts problems
    puts "\n#{problems.size} async tests off the main actor. XCTest drops failures raised there (#1222): " \
         'mark the class @MainActor, or say why not with "// off-main: <reason>".'
    exit 1
  end
end
