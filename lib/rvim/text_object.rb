# frozen_string_literal: true

module Rvim
  module TextObject
    module_function

    # nil when there aren't count objects.
    def find(key, editor, inclusive:, count: 1)
      char = key.is_a?(Integer) ? key.chr : key.to_s
      case char
      when 'w' then word(editor, inclusive: inclusive, count: count, big: false)
      when 'W' then word(editor, inclusive: inclusive, count: count, big: true)
      when '"', "'", '`' then quote(editor, char, inclusive: inclusive, count: count)
      when '(', ')', 'b' then bracket(editor, '(', ')', inclusive: inclusive, count: count)
      when '[', ']' then bracket(editor, '[', ']', inclusive: inclusive, count: count)
      when '{', '}', 'B' then bracket(editor, '{', '}', inclusive: inclusive, count: count)
      when '<', '>' then bracket(editor, '<', '>', inclusive: inclusive, count: count)
      when 'p' then paragraph(editor, inclusive: inclusive, count: count)
      when 's' then sentence(editor, inclusive: inclusive, count: count)
      when 't' then tag(editor, inclusive: inclusive, count: count)
      end
    end

    TAG_RE = %r{<(/?)([A-Za-z][\w:.-]*)(?:\s[^<>]*?)?(/?)>}m.freeze
    VOID_TAGS = %w[area base br col embed hr img input link meta param source track wbr].freeze

    # it / at: the innermost <tag>...</tag> pair around the cursor (may
    # span lines). `it` is the content between the tags, `at` includes
    # them. Self-closing and HTML void elements are ignored.
    def tag(editor, inclusive:, count: 1)
      buffer = editor.buffer_of_lines
      text = buffer.join("\n")
      line_starts = [0]
      buffer.each { |l| line_starts << line_starts.last + l.bytesize + 1 }
      cursor = line_starts[editor.line_index] + editor.byte_pointer

      pairs = []
      stack = []
      text.to_enum(:scan, TAG_RE).each do
        m = Regexp.last_match
        name = m[2].downcase
        b = m.pre_match.bytesize
        e = b + m[0].bytesize
        next if !m[3].empty? || (m[1].empty? && VOID_TAGS.include?(name))

        if m[1].empty?
          stack << [name, b, e]
        elsif (idx = stack.rindex { |n, _, _| n == name })
          _, ob, oe = stack.delete_at(idx)
          stack.slice!(idx..) # unclosed tags inside are dropped
          pairs << [ob, oe, b, e]
        end
      end
      best = pairs.select { |ob, _, _, ce| ob <= cursor && cursor < ce }.sort_by { |ob, _, _, ce| ce - ob }[count - 1]
      return nil unless best

      ob, oe, cb, ce = best
      from, to = inclusive ? [ob, ce - 1] : [oe, cb - 1]
      return nil if to < from

      to_pos = ->(off) { li = line_starts.rindex { |st| st <= off }; [li, off - line_starts[li]] }
      Rvim::Selection.from(:char, to_pos.call(from), to_pos.call(to), buffer)
    end

    def sentence(editor, inclusive:, count: 1)
      buffer = editor.buffer_of_lines
      cur_line = editor.line_index
      cur_col = editor.byte_pointer
      return nil if buffer.empty?

      start_pos = sentence_start(buffer, cur_line, cur_col)
      end_punct = sentence_end_punct(buffer, cur_line, cur_col)
      return nil unless start_pos && end_punct

      # Blanks between sentences count too, but not for `as`.
      (count - 1).times do
        li, col = end_punct
        gap = buffer[li].byteslice((col + 1)..).to_s[/\A\s+/]
        if gap && !inclusive && !blank_at?(buffer[li], col)
          end_punct = [li, col + gap.bytesize]
          next
        end

        following = Rvim::TextMotion.advance_to_first_nonblank(buffer, li, col + 1)
        return nil if (following <=> end_punct) <= 0

        end_punct = sentence_end_punct(buffer, *following)
      end

      if inclusive
        # Include trailing whitespace up to the next sentence start.
        el, ec = end_punct
        line = buffer[el] || ''
        j = ec + 1
        while j < line.bytesize && line.byteslice(j, 1).b =~ /\s/
          j += 1
        end
        end_pos = j > ec + 1 ? [el, j - 1] : [el, ec]
      else
        end_pos = end_punct
      end

      Rvim::Selection.from(:char, start_pos, end_pos, buffer)
    end

    def blank_at?(line, byte)
      line.byteslice(byte, 1).b.match?(/\s/)
    end

    def sentence_start(buffer, line_index, byte_pointer)
      # Walk backwards to find sentence-end punctuation; the start is one
      # non-blank past it. If none found, the start is buffer's first non-blank.
      li = line_index
      bp = byte_pointer - 1
      while li >= 0
        line = buffer[li] || ''
        bp = line.bytesize - 1 if bp >= line.bytesize
        while bp >= 0
          c = line.byteslice(bp, 1).b
          if c =~ /[.!?]/
            return Rvim::TextMotion.advance_to_first_nonblank(buffer, li, bp + 1)
          end

          bp -= 1
        end
        li -= 1
        bp = li >= 0 ? (buffer[li] || '').bytesize - 1 : -1
      end

      Rvim::TextMotion.advance_to_first_nonblank(buffer, 0, 0)
    end

    def sentence_end_punct(buffer, line_index, byte_pointer)
      # Find the next sentence-ending punctuation at or after the cursor.
      li = line_index
      bp = byte_pointer
      while li < buffer.size
        line = buffer[li] || ''
        i = bp
        while i < line.bytesize
          return [li, i] if line.byteslice(i, 1).b =~ /[.!?]/

          i += 1
        end
        li += 1
        bp = 0
      end
      # No punctuation found — return last byte of buffer.
      last_line = buffer.size - 1
      [last_line, [(buffer[last_line] || '').bytesize - 1, 0].max]
    end

    # Blanks between words are objects of their own, but belong to the words
    # for `aw`. Lines without text count as blanks.
    def word(editor, inclusive:, big:, count: 1)
      buffer = editor.buffer_of_lines
      line_index = editor.line_index
      return nil if buffer[line_index].to_s.empty? && count == 1

      cursor = editor.byte_pointer
      runs = []
      (line_index...buffer.size).each do |li|
        add_word_runs(runs, li, buffer[li], big)
        break if runs.size > count * 3 + buffer[line_index].size
      end
      at = runs.rindex { |run| run[:from][0] == line_index && run[:from][1] <= cursor }
      first, last = select_runs(runs, at, count, inclusive: inclusive)
      Rvim::Selection.from(:char, first[:from], last[:to], buffer) if first
    end

    def add_word_runs(runs, line_index, line, big)
      if line.empty?
        runs << { blank: true, from: [line_index, 0], to: [line_index, 0], group: line_index }
        return
      end

      byte = 0
      line.each_char.chunk_while { |a, b| Rvim::WordClass.of(a, big) == Rvim::WordClass.of(b, big) }.each do |chars|
        size = chars.sum(&:bytesize)
        runs << { blank: Rvim::WordClass.of(chars.first, big) == :space, group: line_index,
                  from: [line_index, byte], to: [line_index, byte + size - chars.last.bytesize] }
        byte += size
      end
    end

    # The first and last of count runs, starting with runs[at]. With
    # inclusive, text goes with the blanks after it or, when there are none
    # after the last, with those before the first. Blanks go with the text
    # after them. Runs of another group, i.e. line, aren't next to each other.
    def select_runs(runs, at, count, inclusive:)
      unless inclusive
        last = at + count - 1
        return last < runs.size ? [runs[at], runs[last]] : nil
      end

      i = at
      starts_blank = runs[at][:blank]
      trailing = false
      count.times do |n|
        i += 1 if runs[i] && runs[i][:blank] && (starts_blank || n.positive?)
        return nil unless runs[i]

        next_run = runs[i + 1]
        trailing = !starts_blank && !next_run.nil? && next_run[:blank] && next_run[:group] == runs[i][:group]
        i += trailing ? 2 : 1
      end
      before = runs[at - 1] if at.positive?
      # The indent of a line isn't a part of its first word.
      indent = before && before[:from].is_a?(Array) && before[:from][1].zero?
      leading = !starts_blank && !trailing && before && before[:blank] && before[:group] == runs[at][:group] && !indent
      [leading ? before : runs[at], runs[i - 1]]
    end

    def quote(editor, char, inclusive:, count: 1)
      line_index = editor.line_index
      line = editor.buffer_of_lines[line_index] || ''
      pos = editor.byte_pointer

      # Find all unescaped occurrences of the quote on this line.
      positions = []
      i = 0
      while i < line.bytesize
        if line.byteslice(i, 1) == char && (i.zero? || line.byteslice(i - 1, 1) != '\\')
          positions << i
        end
        i += 1
      end
      return nil if positions.size < 2

      # Find the surrounding pair: largest open <= pos, smallest close > pos.
      open_pos = positions.select { |p| p <= pos }.last
      close_pos = positions.select { |p| p > (open_pos || -1) }.first
      # If cursor is on a quote and there's no enclosing pair, treat current as opening.
      if open_pos.nil? || close_pos.nil?
        # Try cursor-as-opening: pair up positions[0..1], [2..3], ...
        pair = positions.each_slice(2).find { |o, c| c && o <= pos && pos <= c }
        return nil unless pair

        open_pos, close_pos = pair
      end

      if count > 1 && !inclusive # with the quotes, but without blanks
        Rvim::Selection.from(:char, [line_index, open_pos], [line_index, close_pos], editor.buffer_of_lines)
      elsif inclusive
        # Extend by trailing whitespace, or leading if no trailing.
        end_pos = close_pos
        while end_pos < line.bytesize - 1 && line.byteslice(end_pos + 1, 1) == ' '
          end_pos += 1
        end
        start_pos = open_pos
        if end_pos == close_pos
          while start_pos > 0 && line.byteslice(start_pos - 1, 1) == ' '
            start_pos -= 1
          end
        end
        Rvim::Selection.from(:char, [line_index, start_pos], [line_index, end_pos], editor.buffer_of_lines)
      else
        return nil if close_pos - open_pos <= 1

        Rvim::Selection.from(:char, [line_index, open_pos + 1], [line_index, close_pos - 1], editor.buffer_of_lines)
      end
    end

    def bracket(editor, open_ch, close_ch, inclusive:, count: 1)
      buffer = editor.buffer_of_lines
      cur_line = editor.line_index
      cur_col = editor.byte_pointer

      open_pos = find_unmatched_open(buffer, cur_line, cur_col, open_ch, close_ch)
      (count - 1).times do
        before = open_pos && prev_byte(buffer, *open_pos)
        open_pos = before && find_unmatched_open(buffer, *before, open_ch, close_ch, from_close: true)
      end
      return nil unless open_pos

      close_pos = find_matching_close(buffer, open_pos[0], open_pos[1], open_ch, close_ch)
      return nil unless close_pos

      if inclusive
        Rvim::Selection.from(:char, open_pos, close_pos, buffer)
      else
        # Inner range: byte after open, byte before close.
        ol, oc = open_pos
        cl, cc = close_pos
        inner_start = next_byte(buffer, ol, oc)
        inner_end = prev_byte(buffer, cl, cc)
        return nil unless inner_start && inner_end

        # If open and close are adjacent (e.g. "()"), no inner range.
        if cl == ol && cc - oc <= 1
          return nil
        end

        Rvim::Selection.from(:char, inner_start, inner_end, buffer)
      end
    end

    # A close at the given position itself doesn't count, unless from_close.
    def find_unmatched_open(buffer, line, col, open_ch, close_ch, from_close: false)
      # Walk backward from cursor; treat a close as +1 nesting, an open as -1.
      # Stop when nesting reaches -1 (an unmatched open).
      depth = 0
      l = line
      c = col
      # If cursor is on the close, walk left from one past the close to find its open.
      while l >= 0
        line_str = buffer[l] || ''
        c = line_str.bytesize - 1 if c.nil? || c >= line_str.bytesize
        while c >= 0
          ch = line_str.byteslice(c, 1)
          if ch == close_ch && (from_close || !(l == line && c == col))
            depth += 1
          elsif ch == open_ch
            return [l, c] if depth.zero?

            depth -= 1
          end
          c -= 1
        end
        l -= 1
        c = nil
      end
      nil
    end

    def find_matching_close(buffer, line, col, open_ch, close_ch)
      depth = 0
      l = line
      c = col + 1
      while l < buffer.size
        line_str = buffer[l] || ''
        while c < line_str.bytesize
          ch = line_str.byteslice(c, 1)
          if ch == open_ch
            depth += 1
          elsif ch == close_ch
            return [l, c] if depth.zero?

            depth -= 1
          end
          c += 1
        end
        l += 1
        c = 0
      end
      nil
    end

    def next_byte(buffer, line, col)
      line_str = buffer[line] || ''
      if col + 1 < line_str.bytesize
        [line, col + 1]
      elsif line + 1 < buffer.size
        [line + 1, 0]
      end
    end

    def prev_byte(buffer, line, col)
      if col - 1 >= 0
        [line, col - 1]
      elsif line - 1 >= 0
        prev_line = buffer[line - 1] || ''
        [line - 1, [prev_line.bytesize - 1, 0].max]
      end
    end

    def paragraph(editor, inclusive:, count: 1)
      buffer = editor.buffer_of_lines
      runs = buffer.each_index.chunk_while { |a, b| buffer[a].empty? == buffer[b].empty? }.map do |lines|
        { blank: buffer[lines.first].empty?, from: lines.first, to: lines.last }
      end
      at = runs.index { |run| editor.line_index <= run[:to] }
      first, last = select_runs(runs, at, count, inclusive: inclusive)
      return nil unless first

      start_line = first[:from]
      end_line = last[:to]
      Rvim::Selection.from(:line, [start_line, 0], [end_line, 0], buffer)
    end
  end
end
