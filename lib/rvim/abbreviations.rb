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

    # The abbreviation right before word_end, in the same form.
    def find(line, word_end, mode)
      lhs = Completion.base_at(line, word_end)
      return nil if lhs.empty?

      word_start = word_end - lhs.bytesize
      entry = lookup(mode, lhs)
      return nil unless entry

      [word_start, word_end, entry]
    end
  end
end
