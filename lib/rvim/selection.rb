# frozen_string_literal: true

module Rvim
  class Selection
    attr_reader :mode, :start_line, :start_col, :end_line, :end_col

    # Blockwise only: the first and last screen column, both inclusive.
    # `end_vcol` is infinite when the block reaches to the end of each line.
    attr_reader :start_vcol, :end_vcol, :tabstop

    # A character and the screen columns it takes.
    Cell = Struct.new(:byte, :text, :vcol, :width) do
      def end_byte = byte + text.bytesize
      def end_vcol = vcol + width - 1
    end

    # The part of one line that a block covers. `first...last` are the bytes
    # of the characters it touches. A wide character or a tab may stick out
    # of the block, by `left_out` / `right_out` columns, and `inner` are the
    # bytes of the characters that don't. `columns` is the number of columns
    # covered, and `text` what they contain, with spaces for the partly
    # covered characters.
    BlockRow = Struct.new(:first, :last, :left_out, :right_out, :inner, :columns, :text, keyword_init: true)

    # A tab reaches to the next multiple of 'tabstop'.
    def self.cells(line, tabstop)
      byte = vcol = 0
      line.to_s.grapheme_clusters.map do |text|
        width = text == "\t" ? tabstop - vcol % tabstop : Reline::Unicode.calculate_width(text)
        cell = Cell.new(byte, text, vcol, width)
        byte += text.bytesize
        vcol += width
        cell
      end
    end

    def self.width(line, tabstop)
      cells(line, tabstop).sum(&:width)
    end

    # With line_break, a charwise selection that ends past the last character
    # of a line contains the line break. The last line has none to contain.
    def self.from(mode, anchor, cursor, buffer_of_lines, tabstop: 8, to_eol: false, line_break: false)
      al, ac = anchor
      cl, cc = cursor
      sel = allocate
      sel.send(:initialize_from, mode, al, ac, cl, cc, buffer_of_lines)
      sel.send(:initialize_block, anchor, cursor, buffer_of_lines, tabstop, to_eol) if mode == :block
      sel.send(:initialize_line_break, buffer_of_lines) if mode == :char && line_break
      sel
    end

    def line_break?
      !!@line_break
    end

    def linewise?
      @mode == :line
    end

    def charwise?
      @mode == :char
    end

    def blockwise?
      @mode == :block
    end

    def includes?(line, col)
      return false if line < @start_line || line > @end_line

      case @mode
      when :line
        true
      when :char
        if @start_line == @end_line
          col >= @start_col && col <= @end_col
        elsif line == @start_line
          col >= @start_col
        elsif line == @end_line
          col <= @end_col
        else
          true
        end
      when :block
        col >= @start_col && col <= @end_col
      end
    end

    def each_segment(buffer_of_lines)
      (@start_line..@end_line).each do |li|
        line = buffer_of_lines[li] || ''
        case @mode
        when :line
          yield li, 0, line.bytesize
        when :char
          first = li == @start_line ? @start_col : 0
          last = li == @end_line ? Rvim::Selection.end_of_char_at(line, @end_col) : line.bytesize
          last = [last, line.bytesize].min
          first = [first, line.bytesize].min
          yield li, first, last
        when :block
          inner = block_row(line).inner
          yield li, inner.begin, inner.end
        end
      end
    end

    def block_row(line)
      touched = Rvim::Selection.cells(line, @tabstop).select { |c| c.width.positive? && c.end_vcol >= @start_vcol && c.vcol <= @end_vcol }
      if touched.empty?
        eol = line.bytesize
        return BlockRow.new(first: eol, last: eol, left_out: 0, right_out: 0, inner: eol...eol, columns: 0, text: +'')
      end

      head = touched.first
      tail = touched.last
      left_out = [@start_vcol - head.vcol, 0].max
      right_out = [tail.end_vcol - @end_vcol, 0].max
      columns = tail.end_vcol - right_out - (head.vcol + left_out) + 1
      from = left_out.zero? ? head.byte : head.end_byte
      to = right_out.zero? ? tail.end_byte : tail.byte
      if from >= to # no character is completely inside
        to = from
        text = ' ' * columns
      else
        left = left_out.zero? ? '' : ' ' * (head.width - left_out)
        right = right_out.zero? ? '' : ' ' * (tail.width - right_out)
        text = left + line.byteslice(from, to - from) + right
      end
      BlockRow.new(first: head.byte, last: tail.end_byte, left_out: left_out, right_out: right_out,
                   inner: from...to, columns: columns, text: text)
    end

    # The first byte of the character that byte_pointer is in.
    def self.start_of_char_at(line, byte_pointer)
      byte_pointer -= 1 while byte_pointer.positive? && line.getbyte(byte_pointer).to_i & 0xC0 == 0x80
      byte_pointer
    end

    # Byte position one past the last byte of the character that starts at
    # `byte_pointer`. For ASCII this is byte_pointer + 1; for multibyte it
    # advances by the codepoint size, so subsequent byteslice calls always
    # land on a character boundary.
    def self.end_of_char_at(line, byte_pointer)
      return byte_pointer if line.nil? || byte_pointer >= line.bytesize

      size = Reline::Unicode.get_next_mbchar_size(line, byte_pointer)
      size = 1 if size <= 0
      byte_pointer + size
    end

    private

    def initialize_line_break(buffer_of_lines)
      @line_break = @end_line < buffer_of_lines.size - 1 && @end_col >= buffer_of_lines[@end_line].bytesize
    end

    def initialize_block(anchor, cursor, buffer_of_lines, tabstop, to_eol)
      @tabstop = tabstop
      corners = [anchor, cursor].map do |line, col|
        cells = Rvim::Selection.cells(buffer_of_lines[line], tabstop)
        cells.find { |c| col < c.end_byte } || past_end_cell(cells, col)
      end
      @start_vcol = corners.map(&:vcol).min
      @end_vcol = to_eol ? Float::INFINITY : corners.map(&:end_vcol).max
      # In bytes, the corners on the first and on the last line.
      @start_col = block_row(buffer_of_lines[@start_line] || '').first
      last_row = Rvim::Selection.cells(buffer_of_lines[@end_line], tabstop).reverse.find { |c| c.vcol <= @end_vcol }
      @end_col = last_row ? last_row.byte : 0
    end

    def past_end_cell(cells, col)
      Cell.new(col, '', cells.sum(&:width) + col - (cells.last&.end_byte || 0), 1)
    end

    def initialize_from(mode, al, ac, cl, cc, buffer_of_lines)
      @mode = mode
      case mode
      when :line
        @start_line, @end_line = [al, cl].minmax
        @start_col = 0
        last_line = buffer_of_lines[@end_line] || ''
        @end_col = [last_line.bytesize - 1, 0].max
      when :char
        if al < cl || (al == cl && ac <= cc)
          @start_line, @start_col = al, ac
          @end_line, @end_col = cl, cc
        else
          @start_line, @start_col = cl, cc
          @end_line, @end_col = al, ac
        end
      when :block
        @start_line, @end_line = [al, cl].minmax
        @start_col, @end_col = [ac, cc].minmax
      else
        raise ArgumentError, "unknown selection mode: #{mode}"
      end
    end
  end
end
