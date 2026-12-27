# frozen_string_literal: true

module Rvim
  # What words are made of. Runs of characters of the same class make up a
  # word. Like in vim, Japanese text is divided where the script changes, and
  # accented, Greek or Cyrillic letters are letters like any other.
  module WordClass
    SCRIPTS = {
      hiragana: '\u3040-\u309F',
      katakana: '\u30A0-\u30FF',
      cjk_ideograph: '\u3400-\u4DBF\u4E00-\u9FFF',
      hangul: '\uAC00-\uD7A3',
      emoji: '\u{1F000}-\u{1FAFF}',
      superscript: '\u2070-\u207F',
      subscript: '\u2080-\u2094',
      braille: '\u2800-\u28FF',
    }.freeze
    SCRIPT_PATTERNS = SCRIPTS.transform_values { |chars| /\A[#{chars}]/ }.freeze

    SPACE = /\A[\s\u1680\u2000-\u200B\u3000]/
    # Vim's default 'iskeyword' has all of U+00C0 to U+00FF, even U+00D7.
    LATIN_WORD = /\A[[:alnum:]_\u00C0-\u00FF]/
    PUNCT = /\A(?:[[:punct:]]|[\u200C-\u2E7F\u3001-\u3020\uFF01-\uFF0F\uFF1A-\uFF20\uFF3B-\uFF40\uFF5B-\uFF65])/

    # The characters of :word, for use between brackets.
    LETTERS = "[:word:]\\u00C0-\\u00FF&&[^\\u3001-\\u3020#{SCRIPTS.values.join}]"
    WORD = /(?:[#{LETTERS}]+|#{SCRIPTS.values.map { |chars| "[#{chars}]+" }.join('|')})/

    module_function

    # With big: true (W, B, E) only blanks separate words.
    def of(char, big = false)
      return :space if char.nil? || char.empty?
      return big ? :word : :punct unless char.valid_encoding?
      return :space if char.match?(SPACE)
      return :word if big
      return char.match?(LATIN_WORD) ? :word : :punct if char.ord < 0x100

      script, = SCRIPT_PATTERNS.find { |_, pattern| char.match?(pattern) }
      script || (char.match?(PUNCT) ? :punct : :word)
    end

    # Matches the word, but not as a part of a longer one.
    def pattern_for(word)
      chars = SCRIPTS[of(word[0])]
      set = "[#{chars || LETTERS}]"
      "(?<!#{set})#{Regexp.escape(word)}(?!#{set})"
    end
  end
end
