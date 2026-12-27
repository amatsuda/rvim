# frozen_string_literal: true

module Rvim
  module Search
    module_function

    def scan(buffer_of_lines, pattern_str, ignorecase: false)
      pattern = compile(pattern_str, ignorecase: ignorecase)
      return [] unless pattern

      out = []
      buffer_of_lines.each_with_index do |line, line_idx|
        char_offset = 0
        while (m = pattern.match(line, char_offset))
          b = m.pre_match.bytesize
          e = b + m[0].bytesize
          if e == b
            # Zero-width match: step forward by one character to avoid infinite loop.
            char_offset = m.begin(0) + 1
            break if char_offset > line.length
          else
            out << [line_idx, b, e - 1]
            # Advance char_offset past this match.
            char_offset = m.end(0)
          end
        end
      end
      out
    end

    def next_match(matches, line, col, direction, wrapscan: true)
      return nil if matches.empty?

      case direction
      when :forward
        forward = matches.find { |l, s, _| l > line || (l == line && s > col) }
        forward || (wrapscan ? matches.first : nil)
      when :backward
        back = matches.reverse_each.find { |l, s, _| l < line || (l == line && s < col) }
        back || (wrapscan ? matches.last : nil)
      end
    end

    def compile(pattern_str, ignorecase: false)
      return nil if pattern_str.nil? || pattern_str.empty?

      Regexp.new(pattern_str, ignorecase ? Regexp::IGNORECASE : 0)
    rescue RegexpError
      nil
    end

    def effective_ignorecase(pattern_str, ignorecase:, smartcase:)
      return false unless ignorecase
      return true unless smartcase

      !pattern_str.to_s.match?(/[A-Z]/)
    end
  end
end
