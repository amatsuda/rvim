# frozen_string_literal: true

module Rvim
  module TextMotion
    SENTENCE_END = /[.!?][)\]"']*(?=\s|\z)/

    # Returns [line, byte] of the next sentence start or, when there is none,
    # of the last character. Returns nil only for an empty buffer.
    def self.next_sentence(buffer, line_index, byte_pointer)
      return nil if buffer.empty?

      each_sentence_start(buffer, paragraph_start(buffer, line_index)) do |start|
        return start if (start <=> [line_index, byte_pointer]).positive?
      end
      last_character(buffer)
    end

    # Yields [line, byte] of the sentence starts from a line on, which has to
    # be the first one or the start of a paragraph. An empty line, too, is a
    # sentence, and several in a row are a single one.
    def self.each_sentence_start(buffer, from)
      yield [0, 0] if from.zero?
      pending = from.positive? || buffer[0].empty? # a sentence starts with the next text
      (from...buffer.size).each do |li|
        line = buffer[li]
        if line.empty?
          yield [li, 0] if li.positive? && (li == from || !buffer[li - 1].empty?)
          pending = true
          next
        end

        line = line.b unless line.valid_encoding?
        at = 0
        loop do
          if pending
            at = line.index(/\S/, at)
            break unless at

            yield [li, line[0...at].bytesize]
          end
          pending = line.match?(SENTENCE_END, at)
          break unless pending

          at = line.match(SENTENCE_END, at).end(0)
        end
      end
    end

    def self.paragraph_start(buffer, line_index)
      line_index -= 1 while line_index.positive? && !(buffer[line_index - 1].empty? && !buffer[line_index].empty?)
      line_index
    end

    def self.last_character(buffer)
      line = buffer[-1] || ''
      [buffer.size - 1, line.bytesize - (line.empty? ? 0 : Reline::Unicode.get_prev_mbchar_size(line, line.bytesize))]
    end

    def self.sentence_start?(buffer, line_index, byte_pointer)
      prev_sentence(buffer, line_index, byte_pointer + 1) == [line_index, byte_pointer]
    end

    # The start of the buffer when there is no sentence before.
    def self.prev_sentence(buffer, line_index, byte_pointer)
      return nil if buffer.empty?

      from = line_index
      loop do
        from = paragraph_start(buffer, from)
        found = nil
        each_sentence_start(buffer, from) do |start|
          break unless (start <=> [line_index, byte_pointer]).negative?

          found = start
        end
        return found if found
        return [0, 0] if from.zero?

        from -= 1
      end
    end

    def self.advance_to_first_nonblank(buffer, line_index, byte_pointer)
      li = line_index
      bp = byte_pointer
      while li < buffer.size
        line = buffer[li] || ''
        while bp < line.bytesize && line.byteslice(bp, 1).b =~ /\s/
          bp += 1
        end
        return [li, bp] if bp < line.bytesize

        li += 1
        bp = 0
      end
      [buffer.size - 1, 0]
    end

    # Next blank line at or below line_index+1, or the last line if none.
    def self.next_paragraph(buffer, line_index)
      return 0 if buffer.empty?

      li = line_index + 1
      # Starting on (or just above) a run of blank lines: skip it first,
      # so `}` from a separator moves past the next paragraph.
      li += 1 while li < buffer.size && blank?(buffer[li]) && blank?(buffer[line_index])
      while li < buffer.size
        return li if blank?(buffer[li])

        li += 1
      end
      buffer.size - 1
    end

    # Previous blank line above, or line 0 if none.
    def self.prev_paragraph(buffer, line_index)
      return 0 if buffer.empty?

      li = line_index - 1
      li -= 1 while li >= 0 && blank?(buffer[li]) && blank?(buffer[line_index])
      while li >= 0
        return li if blank?(buffer[li])

        li -= 1
      end
      0
    end

    def self.blank?(line)
      line.nil? || line.to_s.strip.empty?
    end
  end
end
