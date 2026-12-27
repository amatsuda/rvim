# frozen_string_literal: true

module Rvim
  module Search
    # Where to put the cursor, relative to the match: count characters from
    # its :start or :end, or count lines below it, in :line.
    Offset = Struct.new(:base, :count) do
      def line? = base == :line
      def end? = base == :end
    end

    # What was typed after / or ?, up to a `;` with another search.
    Query = Struct.new(:pattern, :offset, :next_direction, :next_text, keyword_init: true)

    OFFSET = /\A(?:(?<base>[esb])(?<chars>[+-]?\d*)|(?<lines>[+-]?\d*))(?:;(?<next>[\/?])(?<text>.*))?\z/

    module_function

    # Split `pattern/offset`. When what follows the delimiter isn't an offset,
    # as in `/usr/bin`, all of it is the pattern.
    def parse(text, direction)
      delimiter = direction == :forward ? '/' : '?'
      pattern = text[/\A(?:\\.|\[(?:\\.|[^\]\\])+\]|[^#{delimiter}\\])*/]
      m = OFFSET.match(text[(pattern.length + 1)..]) if pattern.length < text.length
      return Query.new(pattern: text) unless m

      offset = if m[:base]
                 Offset.new(m[:base] == 'e' ? :end : :start, signed_count(m[:chars]))
               elsif !m[:lines].empty?
                 Offset.new(:line, signed_count(m[:lines]))
               end
      Query.new(pattern: pattern, offset: offset, next_text: m[:text],
                next_direction: m[:next] && (m[:next] == '/' ? :forward : :backward))
    end

    # A sign alone means one.
    def signed_count(str)
      %w[+ -].include?(str) ? "#{str}1".to_i : str.to_i
    end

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
