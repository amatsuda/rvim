# frozen_string_literal: true

module Rvim
  # A cheap "did the buffer change?" probe, taken before a keystroke is
  # processed and checked after it.
  #
  # Deep-copying every line (lines.map(&:dup)) made each keystroke
  # O(total bytes) in allocations — ~10ms plus GC churn per key on a
  # 100k-line file, twice per key. Instead keep a shallow copy (pointer
  # copy, catches lines that were replaced, inserted or deleted) plus a
  # content digest (catches a line String mutated in place, which a
  # shallow copy can't see because it shares that object).
  class BufferSnapshot
    attr_reader :size

    def initialize(lines)
      @lines = lines.dup
      @digest = lines.hash
      @size = lines.size
    end

    def changed?(lines)
      # Array#== short-circuits per element on identity, so the common
      # unchanged case is a pointer walk; replaced-but-equal lines fall
      # back to a content compare.
      return true unless lines.size == @size && lines == @lines

      lines.hash != @digest
    end
  end
end
