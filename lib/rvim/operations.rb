# frozen_string_literal: true

module Rvim
  module Operations
    module_function

    # These fail, returning nil, when the register is read-only.
    def yank(editor, sel, op: :yank)
      return unless editor.register_writable?

      buffer = editor.buffer_of_lines

      case sel.mode
      when :line
        text = buffer[sel.start_line..sel.end_line].join("\n")
        editor.set_clipboard(text, :line, op: op)
      when :char
        editor.set_clipboard(extract_char(buffer, sel), :char, op: op)
      when :block
        rows = buffer[sel.start_line..sel.end_line].map { |line| sel.block_row(line).text }
        editor.set_clipboard(rows, :block, op: op)
      end

      editor.move_cursor_to(sel.start_line, sel.start_col)
      true
    end

    def delete(editor, sel)
      return unless yank(editor, sel, op: :delete)

      buffer = editor.buffer_of_lines

      case sel.mode
      when :line
        delete_lines(editor, sel)
      when :char
        delete_char(editor, sel)
        keep_cursor_on_line(editor, sel.start_line, sel.start_col)
      when :block
        col = delete_block(editor, sel)
        keep_cursor_on_line(editor, sel.start_line, col)
      end

      ensure_buffer_nonempty(editor)
    end

    # In normal mode the cursor can't stay past the end of the line.
    def keep_cursor_on_line(editor, line_index, col)
      line = editor.buffer_of_lines[line_index]
      last = line.bytesize - (line.empty? ? 0 : Reline::Unicode.get_prev_mbchar_size(line, line.bytesize))
      editor.move_cursor_to(line_index, [col, last].min)
    end

    def change(editor, sel)
      mode = sel.mode
      unless yank(editor, sel, op: :change)
        editor.move_cursor_to(sel.start_line, sel.start_col)
        editor.config.editing_mode = :vi_insert
        return
      end

      case mode
      when :line
        editor.reopen_lines(sel.start_line, sel.end_line - sel.start_line + 1)
      when :char
        delete_char(editor, sel)
      when :block
        delete_block(editor, sel)
      end
      ensure_buffer_nonempty(editor)
      editor.config.editing_mode = :vi_insert
    end

    # Toggle line-comments across the selection, NeoVim 0.10-style.
    #
    # Reads &commentstring (default "# %s"), splits on %s for prefix
    # and suffix. Direction is decided over the whole range: if every
    # non-blank line is already commented, uncomment all; otherwise
    # comment all. Indent is preserved.
    def toggle_comment(editor, sel)
      buffer = editor.buffer_of_lines
      cms = editor.settings.get(:commentstring).to_s
      cms = '# %s' if cms.empty? || !cms.include?('%s')
      prefix, suffix = cms.split('%s', 2)
      prefix = prefix.to_s
      suffix = suffix.to_s

      start_line, end_line = comment_line_range(sel, buffer)
      return if start_line.nil?

      lines = buffer[start_line..end_line] || []
      indices = (start_line..end_line).to_a

      # Find common indent of non-blank lines — used both as the
      # insertion point for the prefix and the lookup point when
      # detecting "already commented".
      common_indent = common_leading_indent(lines)

      # Direction: uncomment when *every* non-blank line matches.
      non_blank = lines.each_with_index.reject { |l, _| l.to_s.strip.empty? }
      all_commented = !non_blank.empty? && non_blank.all? { |l, _| commented?(l, common_indent, prefix, suffix) }

      indices.each_with_index do |buf_idx, i|
        line = lines[i].to_s
        next if line.strip.empty? && !all_commented

        buffer[buf_idx] = if all_commented
                            uncomment_line(line, common_indent, prefix, suffix, editor.encoding)
                          else
                            comment_line(line, common_indent, prefix, suffix, editor.encoding)
                          end
      end

      editor.move_cursor_to(start_line, 0)
    end

    def comment_line_range(sel, buffer)
      case sel.mode
      when :line, :char, :block
        [sel.start_line.clamp(0, [buffer.size - 1, 0].max),
         sel.end_line.clamp(0, [buffer.size - 1, 0].max)]
      end
    end

    def common_leading_indent(lines)
      indents = lines.reject { |l| l.to_s.strip.empty? }.map { |l| l.to_s[/\A[ \t]*/].length }
      indents.min || 0
    end

    def commented?(line, indent, prefix, suffix)
      body = line.to_s[indent..] || ''
      return false unless body.start_with?(prefix.rstrip) || body.start_with?(prefix)

      # Match the prefix loosely (with or without its trailing space),
      # so `#foo` and `# foo` both count as commented under `# %s`.
      stripped_prefix = prefix.rstrip
      head = body.start_with?(prefix) ? prefix : stripped_prefix
      remainder = body[head.length..]
      return true if suffix.empty?

      remainder.to_s.rstrip.end_with?(suffix.rstrip)
    end

    def comment_line(line, indent, prefix, suffix, encoding)
      str = line.to_s
      head = str[0, indent].to_s
      tail = str[indent..].to_s
      out = head + prefix + tail
      out = out + suffix unless suffix.empty?
      String.new(out, encoding: encoding)
    end

    def uncomment_line(line, indent, prefix, suffix, encoding)
      str = line.to_s
      head = str[0, indent].to_s
      body = str[indent..].to_s
      stripped_prefix = prefix.rstrip
      body = if body.start_with?(prefix)
               body[prefix.length..]
             elsif body.start_with?(stripped_prefix)
               body[stripped_prefix.length..]
             else
               body
             end
      unless suffix.empty?
        stripped_suffix = suffix.rstrip
        tail_re = /(?<lead>\s*)(?:#{Regexp.escape(suffix)}|#{Regexp.escape(stripped_suffix)})\z/
        body = body.sub(tail_re, '')
      end
      String.new(head + body, encoding: encoding)
    end

    def delete_lines(editor, sel)
      buffer = editor.buffer_of_lines
      buffer.slice!(sel.start_line, sel.end_line - sel.start_line + 1)
      editor.move_cursor_to_line(sel.start_line) unless buffer.empty?
    end

    def delete_char(editor, sel)
      buffer = editor.buffer_of_lines

      if sel.start_line == sel.end_line
        line = buffer[sel.start_line]
        cut_end = Rvim::Selection.end_of_char_at(line, sel.end_col)
        head = line.byteslice(0, sel.start_col) || +''
        tail = line.byteslice(cut_end, line.bytesize - cut_end) || +''
        buffer[sel.start_line] = String.new(head + tail, encoding: line.encoding)
      else
        last_line = buffer[sel.end_line]
        cut_end = Rvim::Selection.end_of_char_at(last_line, sel.end_col)
        first_head = buffer[sel.start_line].byteslice(0, sel.start_col) || +''
        last_tail = last_line.byteslice(cut_end, last_line.bytesize - cut_end) || +''
        merged = String.new(first_head + last_tail, encoding: buffer[sel.start_line].encoding)
        buffer[sel.start_line..sel.end_line] = [merged]
      end
      if sel.line_break?
        line = buffer[sel.start_line]
        buffer[sel.start_line, 2] = [String.new(line + buffer[sel.start_line + 1], encoding: line.encoding)]
      end
      editor.move_cursor_to(sel.start_line, sel.start_col)
    end

    # What sticks out of the block of a partly covered character becomes
    # spaces, so that the rest of the line keeps its columns.
    def delete_block(editor, sel)
      buffer = editor.buffer_of_lines
      col = nil
      (sel.start_line..sel.end_line).each do |li|
        line = buffer[li]
        row = sel.block_row(line)
        col ||= row.first + row.left_out
        rest = line.byteslice(row.last, line.bytesize - row.last)
        buffer[li] = String.new(line.byteslice(0, row.first) + ' ' * (row.left_out + row.right_out) + rest, encoding: line.encoding)
      end
      editor.move_cursor_to(sel.start_line, col)
      col
    end

    def toggle_case(editor, sel)
      # Unicode-aware: é <-> É, not just ASCII letters.
      transform_case(editor, sel) do |c|
        up = c.upcase
        up == c ? c.downcase : up
      end
    end

    def rot13(editor, sel)
      transform_case(editor, sel) { |c| c.tr('A-Za-z', 'N-ZA-Mn-za-m') }
    end

    def lowercase(editor, sel)
      transform_case(editor, sel, &:downcase)
    end

    def uppercase(editor, sel)
      transform_case(editor, sel, &:upcase)
    end

    def transform_case(editor, sel)
      buffer = editor.buffer_of_lines
      sel.each_segment(buffer) do |li, s, e|
        line = buffer[li]
        head = line.byteslice(0, s) || +''
        mid = line.byteslice(s, e - s) || +''
        tail = line.byteslice(e, line.bytesize - e) || +''
        transformed = mid.chars.map { |c| yield c }.join
        buffer[li] = String.new(head + transformed + tail, encoding: line.encoding)
      end
      editor.move_cursor_to(sel.start_line, sel.start_col)
    end

    # Replace each selected character. Enter breaks the lines of a block,
    # and is otherwise put in literally, like vim.
    def replace(editor, sel, char)
      return replace_block(editor, sel, char) if sel.blockwise?

      buffer = editor.buffer_of_lines
      sel.each_segment(buffer) do |li, s, e|
        line = buffer[li]
        text = char * line.byteslice(s, e - s).length
        buffer[li] = String.new(line.byteslice(0, s) + text + line.byteslice(e, line.bytesize - e), encoding: line.encoding)
      end
      editor.move_cursor_to(sel.start_line, sel.start_col)
    end

    # A block keeps its width, whatever the width of the characters.
    def replace_block(editor, sel, char)
      buffer = editor.buffer_of_lines
      break_lines = ["\r", "\n"].include?(char)
      char_width = break_lines ? 1 : [Reline::Unicode.calculate_width(char), 1].max

      # From the bottom, so that breaking a line doesn't move the others.
      sel.end_line.downto(sel.start_line) do |li|
        line = buffer[li]
        row = sel.block_row(line)
        next if row.columns.zero?

        head = line.byteslice(0, row.first) + ' ' * row.left_out
        rest = line.byteslice(row.last, line.bytesize - row.last)
        if break_lines
          buffer[li, 1] = [head, rest]
        else
          count, padding = row.columns.divmod(char_width)
          buffer[li] = String.new(head + char * count + ' ' * (padding + row.right_out) + rest, encoding: line.encoding)
        end
      end
      editor.move_cursor_to(sel.start_line, break_lines ? 0 : sel.start_col)
    end

    def shift_right(editor, sel, count: 1)
      return shift_block(editor, sel, count) if sel.blockwise?

      shift_range(editor, sel.start_line, sel.end_line, count)
    end

    def shift_left(editor, sel, count: 1)
      return shift_block(editor, sel, -count) if sel.blockwise?

      shift_range(editor, sel.start_line, sel.end_line, -count)
    end

    # Move the text from the left edge of a block on, by adding or removing
    # blanks there. Lines that end before the block stay as they are.
    def shift_block(editor, sel, levels)
      (sel.start_line..sel.end_line).each do |li|
        line = editor.buffer_of_lines[li]
        cells = Rvim::Selection.cells(line, sel.tabstop)
        next if cells.sum(&:width) < sel.start_vcol

        at = cells.index { |c| c.end_vcol >= sel.start_vcol } || cells.size
        shifted = if levels.positive?
                    widen_blanks(editor, line, cells, at, levels * shift_width(editor))
                  else
                    narrow_blanks(line, cells, at, sel.start_vcol, -levels * shift_width(editor))
                  end
        editor.buffer_of_lines[li] = String.new(shifted, encoding: editor.encoding)
      end

      cells = Rvim::Selection.cells(editor.buffer_of_lines[sel.start_line], sel.tabstop)
      cell = cells.find { |c| c.end_vcol >= sel.start_vcol } || cells.last
      editor.move_cursor_to(sel.start_line, cell&.byte.to_i)
    end

    # Add columns to the blanks around cells[at], which may be none.
    def widen_blanks(editor, line, cells, at, columns)
      first = at
      first -= 1 while first.positive? && blank_cell?(cells[first - 1])
      last = at
      last += 1 while blank_cell?(cells[last])
      total = cells.sum(&:width)
      from = cells[first]&.vcol || total
      to = cells[last]&.vcol || total
      line.byteslice(0, cells[first]&.byte || line.bytesize) +
        editor.blanks_between(from, to + columns) +
        line.byteslice((cells[last]&.byte || line.bytesize)..)
    end

    # Remove up to columns of the blanks that follow the screen column vcol.
    def narrow_blanks(line, cells, at, vcol, columns)
      last = at
      last += 1 while blank_cell?(cells[last])
      return line if last == at

      text_vcol = cells[last]&.vcol || cells.sum(&:width)
      target = [text_vcol - columns, vcol].max
      kept = cells.take_while { |c| c.end_vcol < target }
      line.byteslice(0, kept.last&.end_byte.to_i) + ' ' * (target - kept.sum(&:width)) +
        line.byteslice((cells[last]&.byte || line.bytesize)..)
    end

    def blank_cell?(cell)
      !cell.nil? && [' ', "\t"].include?(cell.text)
    end

    def shift_width(editor)
      sw = editor.settings.get(:shiftwidth).to_i
      sw.positive? ? sw : editor.tab_columns
    end

    # Shift lines first..last by +levels+ shiftwidths (negative = left).
    # Indent is measured in display columns (tabs count to the next
    # tabstop) and re-rendered with tabs unless 'expandtab', so `<<`
    # can unindent tab-indented code and `>>` respects noexpandtab.
    # Blank lines aren't indented, like vim.
    def shift_range(editor, first, last, levels)
      ts = editor.tab_columns
      sw = shift_width(editor)
      expand = editor.settings.get(:expandtab)
      (first..last).each do |i|
        line = editor.buffer_of_lines[i]
        next unless line
        next if levels.positive? && line.empty?

        lead = line[/\A[ \t]*/]
        width = 0
        lead.each_char { |c| width = c == "\t" ? (width / ts + 1) * ts : width + 1 }
        new_width = [width + levels * sw, 0].max
        indent = expand ? ' ' * new_width : ("\t" * (new_width / ts)) + (' ' * (new_width % ts))
        editor.buffer_of_lines[i] = String.new(indent + line[lead.length..], encoding: editor.encoding)
      end
      editor.move_cursor_to_line(first)
    end

    def ensure_buffer_nonempty(editor)
      return unless editor.buffer_of_lines.empty?

      editor.buffer_of_lines << String.new('', encoding: editor.encoding)
      editor.move_cursor_to(0, 0)
    end

    def extract_char(buffer, sel)
      text = extract_char_in_lines(buffer, sel)
      sel.line_break? ? "#{text}\n" : text
    end

    def extract_char_in_lines(buffer, sel)
      if sel.start_line == sel.end_line
        line = buffer[sel.start_line]
        cut_end = Rvim::Selection.end_of_char_at(line, sel.end_col)
        line.byteslice(sel.start_col, cut_end - sel.start_col).to_s
      else
        last_line = buffer[sel.end_line]
        cut_end = Rvim::Selection.end_of_char_at(last_line, sel.end_col)
        parts = []
        parts << buffer[sel.start_line].byteslice(sel.start_col, buffer[sel.start_line].bytesize - sel.start_col).to_s
        ((sel.start_line + 1)...sel.end_line).each { |i| parts << buffer[i].to_s }
        parts << last_line.byteslice(0, cut_end).to_s
        parts.join("\n")
      end
    end
  end
end
