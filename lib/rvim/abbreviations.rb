# frozen_string_literal: true

module Rvim
  class Abbreviations
    Entry = Struct.new(:rhs, :recursive, keyword_init: true)

    MODES = %i[insert cmdline].freeze

    def initialize
      @table = {} # mode => { lhs => Entry }
      MODES.each { |m| @table[m] = {} }
    end

    def add(modes, lhs, rhs, recursive: true)
      Array(modes).each { |m| @table[m][lhs] = Entry.new(rhs: rhs, recursive: recursive) }
    end

    def remove(modes, lhs)
      Array(modes).each { |m| @table[m].delete(lhs) }
    end

    def clear(modes)
      Array(modes).each { |m| @table[m] = {} }
    end

    def lookup(mode, lhs)
      @table[mode][lhs]
    end

    def each(mode)
      @table[mode].each { |lhs, entry| yield(lhs, entry) }
    end

    def empty?(mode)
      @table[mode].empty?
    end

    # Given a buffer line and a byte position right after a word-terminator
    # was typed, find the abbreviation lhs to expand (if any). Returns
    # [start_byte, end_byte, entry] for the lhs run, or nil.
    def detect(line, byte_pointer, mode)
      return nil if byte_pointer <= 0

      # The terminator was just inserted before the byte pointer; the word ends
      # in front of it.
      word_end = byte_pointer - line.byteslice(0, byte_pointer)[-1].bytesize
      find(line, word_end, mode)
    end

    # The abbreviation right before word_end, in the same form. :help
    # abbreviations tells which kinds of names there are: `foo`, `#i` and
    # `x#`. The last, which a space doesn't end, are only found with symbols.
    def find(line, word_end, mode, symbols: false)
      before = line.byteslice(0, word_end)
      lhs, entry = @table[mode].select { |name, _| before.end_with?(name) && complete?(name, before, symbols) }.max_by { |name, _| name.size }
      [word_end - lhs.bytesize, word_end, entry] if entry
    end

    private def complete?(name, before, symbols)
      preceding = before[-name.size - 1] if before.size > name.size
      preceding_kind = preceding ? kind(preceding) : :space
      *head, last = name.chars.map { |ch| kind(ch) }
      if last != :word
        symbols && preceding_kind == :space
      elsif head.all?(:word)
        preceding_kind != :word
      else
        head.none?(:word) && preceding_kind != :punct
      end
    end

    private def kind(char)
      word = Rvim::WordClass.of(char, false)
      %i[space punct].include?(word) ? word : :word
    end
  end
end
