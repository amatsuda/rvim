# frozen_string_literal: true

module Rvim
  # Ex line ranges (:help cmdline-ranges). Scanning is static — it only
  # needs the command text — while resolution happens at execution time
  # because `.`, `$`, marks and /pattern/ depend on the editor state.
  #
  # Supported address forms:
  #   N  .  $  'x  /pat/  ?pat?  \/  \?
  # each followed by any number of +N / -N / + / - offsets (a leading
  # offset with no base is relative to the current line), joined by `,`
  # or `;` (`;` moves the cursor to the first address before the second
  # one is evaluated). `%` is shorthand for 1,$.
  class ExRange
    class Error < StandardError; end

    Address = Struct.new(:kind, :value, :offset)

    attr_reader :addresses, :separators

    def initialize(addresses, separators)
      @addresses = addresses
      @separators = separators
    end

    # Scan a range prefix off the front of +str+. Returns [range, rest],
    # where range is nil when +str+ doesn't start with an address.
    def self.scan(str)
      if str.start_with?('%')
        return [new([Address.new(:number, 1, 0), Address.new(:last, nil, 0)], [',']), str[1..]]
      end

      addrs = []
      seps = []
      pos = 0
      loop do
        addr, pos = scan_address(str, pos)
        # `,5` / `5,` — a missing address defaults to the current line.
        addr ||= Address.new(:current, nil, 0) if seps.any? || [',', ';'].include?(str[pos])
        break unless addr

        addrs << addr
        sep = str[pos]
        break unless sep == ',' || sep == ';'

        seps << sep
        pos += 1
      end
      return [nil, str] if addrs.empty?

      [new(addrs, seps), str[pos..]]
    end

    # Parse a single address (e.g. the destination of :move / :copy).
    # Returns nil when +str+ isn't exactly one address.
    def self.parse_address(str)
      addr, pos = scan_address(str.to_s.strip, 0)
      return nil unless addr && pos == str.to_s.strip.length

      addr
    end

    def self.scan_address(str, pos)
      kind = value = nil
      case str[pos]
      when /\d/
        digits = str[pos..][/\A\d+/]
        kind = :number
        value = digits.to_i
        pos += digits.length
      when '.'
        kind = :current
        pos += 1
      when '$'
        kind = :last
        pos += 1
      when "'"
        return [nil, pos] unless str[pos + 1]

        kind = :mark
        value = str[pos + 1]
        pos += 2
      when '/', '?'
        delim = str[pos]
        pat, pos = scan_pattern(str, pos + 1, delim)
        kind = delim == '/' ? :search_forward : :search_backward
        value = pat
      when '\\'
        case str[pos + 1]
        when '/' then kind = :search_forward
        when '?' then kind = :search_backward
        else return [nil, pos]
        end
        value = ''
        pos += 2
      end

      offset = 0
      saw_offset = false
      while (sign = str[pos]) && (sign == '+' || sign == '-')
        pos += 1
        digits = str[pos..][/\A\d+/]
        n = digits ? digits.to_i : 1
        pos += digits.length if digits
        offset += sign == '+' ? n : -n
        saw_offset = true
      end

      return [nil, pos] if kind.nil? && !saw_offset

      [Address.new(kind || :current, value, offset), pos]
    end

    # Collect a /pattern/ body up to the closing (unescaped) delimiter.
    # The closing delimiter is optional at end of input (`:/foo`).
    def self.scan_pattern(str, pos, delim)
      out = +''
      while pos < str.length
        c = str[pos]
        if c == '\\' && str[pos + 1] == delim
          out << delim
          pos += 2
        elsif c == '\\' && pos + 1 < str.length
          out << c << str[pos + 1]
          pos += 2
        elsif c == delim
          return [out, pos + 1]
        else
          out << c
          pos += 1
        end
      end
      [out, pos]
    end

    def single?
      @addresses.size == 1
    end

    # Resolve to [first, last] 0-based line indices. The second element
    # may come before the first in the source text; vim then asks to
    # swap, we just swap. Raises ExRange::Error for an unset mark or a
    # pattern that doesn't match.
    def resolve(editor, clamp: true)
      cur = editor.line_index
      vals = []
      @addresses.each_with_index do |addr, i|
        idx = self.class.resolve_address(editor, addr, cur)
        vals << idx
        cur = idx if @separators[i] == ';'
      end
      first, last = vals.size == 1 ? [vals[0], vals[0]] : vals.last(2)
      first, last = last, first if first > last
      return [first, last] unless clamp

      max = [editor.buffer_of_lines.size - 1, 0].max
      [first.clamp(0, max), last.clamp(0, max)]
    end

    # 0-based index for +addr+, relative to line index +cur+. May return
    # -1 for address 0 (meaningful to :move / :copy / :put).
    def self.resolve_address(editor, addr, cur = editor.line_index)
      lines = editor.buffer_of_lines
      base = case addr.kind
             when :number then addr.value - 1
             when :current then cur
             when :last then lines.size - 1
             when :mark then resolve_mark(editor, addr.value)
             when :search_forward then search(editor, addr.value, cur, :forward)
             when :search_backward then search(editor, addr.value, cur, :backward)
             end
      base + addr.offset
    end

    def self.resolve_mark(editor, name)
      marks = editor.instance_variable_get(:@marks)
      pos = marks&.get(name, editor)
      raise Error, 'E20: Mark not set' unless pos

      if pos.size == 3
        buffer_id, line, = pos
        raise Error, 'E20: Mark not set' unless editor.current_buffer.nil? || editor.current_buffer.id == buffer_id

        line
      else
        pos[0]
      end
    end

    def self.search(editor, pattern, cur, direction)
      pattern = editor.instance_variable_get(:@search_pattern).to_s if pattern.empty?
      raise Error, 'E35: No previous regular expression' if pattern.empty?

      ic = Rvim::Search.effective_ignorecase(
        pattern,
        ignorecase: editor.settings.get(:ignorecase),
        smartcase: editor.settings.get(:smartcase),
      )
      re = Rvim::Search.compile(pattern, ignorecase: ic)
      raise Error, "E486: Pattern not found: #{pattern}" unless re

      lines = editor.buffer_of_lines
      n = lines.size
      wrap = editor.settings.get(:wrapscan) != false
      (1..n).each do |step|
        raw = direction == :forward ? cur + step : cur - step
        break if !wrap && (raw.negative? || raw >= n)

        idx = raw % n
        return idx if re.match?(lines[idx].to_s)
      end
      raise Error, "E486: Pattern not found: #{pattern}"
    end
  end
end
