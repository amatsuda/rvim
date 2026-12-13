# frozen_string_literal: true

module Rvim
  # :[range]s[ubstitute]/{pattern}/{string}/[flags] [count]
  #
  # Patterns are Ruby regexps (as everywhere else in rvim); the
  # replacement string follows vim's sub-replace-special rules:
  #   &  \0     whole match            \1..\9   capture group
  #   \&        literal &              ~        previous replacement
  #   \r        line break             \n       NUL (as in vim)
  #   \t        tab                    \\       backslash
  #   \u \l     next char upper/lower  \U \L    upper/lower until \E / \e
  # Flags: & c e g i I n (others are accepted and ignored).
  # `:s`, `:&` and `:&&` repeat the last substitution.
  module Substitute
    NAMES = %w[s su sub subs subst substi substit substitu substitut substitute].freeze
    FLAG_CHARS = '&cegiInp#lr'
    HEAD_RE = /\A(?<name>#{NAMES.join('|')})(?<rest>[^\w\s"|\\].*)\z/.freeze
    # Bare :s / :&& — the name must be followed by a blank or the end so
    # :sp, :sil, :sl etc. aren't mistaken for :s plus flags.
    REPEAT_RE = /\A(?:(?:#{NAMES.join('|')})(?=\s|\z)|(?<amp>&&?))\s*(?<flags>[#{Regexp.escape(FLAG_CHARS)}]*)\s*(?<count>\d*)\z/.freeze
    FLAGS_RE = /\A(?<flags>[#{Regexp.escape(FLAG_CHARS)}]*)\s*(?<count>\d*)\s*\z/.freeze

    LastSub = Struct.new(:pattern, :replacement, :flags, keyword_init: true)

    module_function

    # Parse the command text (range already removed). Returns the sub
    # hash stored on Parsed#sub, or nil when +str+ isn't a substitute.
    def parse(str)
      if (m = REPEAT_RE.match(str))
        flags = m[:flags].to_s
        keep = m[:amp] == '&&' || flags.start_with?('&')
        return { repeat: true, flags: flags.delete('&'), keep_flags: keep, count: count_of(m[:count]) }
      end

      m = HEAD_RE.match(str) or return nil
      rest = m[:rest]
      delim = rest[0]
      pattern, pos = Rvim::ExRange.scan_pattern(rest, 1, delim)
      replacement, pos = Rvim::ExRange.scan_pattern(rest, pos, delim)
      fm = FLAGS_RE.match(rest[pos..].to_s) or return nil

      flags = fm[:flags].to_s
      {
        pattern: pattern,
        replacement: replacement,
        flags: flags,
        global: flags.include?('g'),
        ignorecase: flags.include?('i'),
        count: count_of(fm[:count]),
      }
    end

    def count_of(digits)
      digits.nil? || digits.empty? ? nil : digits.to_i
    end

    def execute(editor, parsed)
      sub = parsed.sub
      last = editor.instance_variable_get(:@rvim_last_substitute)
      if sub[:repeat]
        unless last
          editor.status_message = 'E35: No previous regular expression'
          return
        end
        pattern = last.pattern
        replacement = last.replacement
        flags = sub[:keep_flags] ? last.flags + sub[:flags] : sub[:flags]
      else
        pattern = sub[:pattern].to_s
        replacement = expand_tilde(sub[:replacement].to_s, editor.instance_variable_get(:@rvim_last_replacement))
        flags = sub[:flags] || ((sub[:global] ? 'g' : '') + (sub[:ignorecase] ? 'i' : ''))
      end

      pattern = editor.instance_variable_get(:@search_pattern).to_s if pattern.empty?
      if pattern.empty?
        editor.status_message = 'E35: No previous regular expression'
        return
      end

      ignorecase = if flags.include?('I') then false
                   elsif flags.include?('i') then true
                   else Rvim::Command.effective_sub_ignorecase(editor, pattern)
                   end
      re = Rvim::Command.compile_sub_pattern(pattern, ignorecase: ignorecase)
      unless re
        editor.status_message = "E383: Invalid search string: #{pattern}"
        return
      end

      editor.instance_variable_set(:@rvim_last_substitute, LastSub.new(pattern: pattern, replacement: replacement, flags: flags))
      editor.instance_variable_set(:@rvim_last_replacement, replacement)
      editor.instance_variable_set(:@search_pattern, pattern)

      global = flags.count('g').odd?
      global = !global if editor.settings.get(:gdefault)

      first, last_line = Rvim::Command.resolve_sub_range(editor, parsed.range)
      if (n = sub[:count])
        first = last_line
        last_line = [first + n - 1, editor.buffer_of_lines.size - 1].min
      end

      if flags.include?('n')
        report_count_only(editor, re, first, last_line, global, pattern, flags)
      elsif flags.include?('c')
        Confirm.new(editor, re, replacement, first, last_line, global).start
      else
        replace_all(editor, re, replacement, first, last_line, global, pattern, flags)
      end
    end

    def replace_all(editor, re, replacement, first, last_line, global, pattern, flags)
      lines = editor.buffer_of_lines
      subs = 0
      changed_lines = 0
      last_changed = nil
      i = first
      while i <= last_line && i < lines.size
        line = lines[i]
        n = 0
        new_line = if global
                     line.gsub(re) { n += 1; expand(replacement, Regexp.last_match) }
                   else
                     line.sub(re) { n += 1; expand(replacement, Regexp.last_match) }
                   end
        if n.zero?
          i += 1
          next
        end

        subs += n
        changed_lines += 1
        parts = new_line.split("\n", -1)
        lines[i, 1] = parts
        last_line += parts.size - 1
        last_changed = i + parts.size - 1
        i += parts.size
      end

      if subs.zero?
        editor.status_message = "E486: Pattern not found: #{pattern}" unless flags.include?('e')
        return
      end

      editor.modified = true
      editor.instance_variable_set(:@line_index, last_changed)
      editor.instance_variable_set(:@byte_pointer, lines[last_changed].to_s[/\A\s*/].bytesize)
      editor.status_message = "#{subs} substitution#{subs == 1 ? '' : 's'} on #{changed_lines} line#{changed_lines == 1 ? '' : 's'}"
    end

    def report_count_only(editor, re, first, last_line, global, pattern, flags)
      matches = 0
      lines_hit = 0
      (first..last_line).each do |i|
        line = editor.buffer_of_lines[i].to_s
        n = global ? line.scan(re).size : (re.match?(line) ? 1 : 0)
        next if n.zero?

        matches += n
        lines_hit += 1
      end
      if matches.zero?
        editor.status_message = "E486: Pattern not found: #{pattern}" unless flags.include?('e')
      else
        editor.status_message = "#{matches} match#{matches == 1 ? '' : 'es'} on #{lines_hit} line#{lines_hit == 1 ? '' : 's'}"
      end
    end

    # An unescaped `~` stands for the previous replacement string.
    def expand_tilde(rep, previous)
      return rep unless rep.include?('~')

      out = +''
      i = 0
      while i < rep.length
        c = rep[i]
        if c == '\\' && i + 1 < rep.length
          out << c << rep[i + 1]
          i += 2
        elsif c == '~'
          out << previous.to_s
          i += 1
        else
          out << c
          i += 1
        end
      end
      out
    end

    # Build the replacement text for one match.
    def expand(rep, match)
      out = +''
      one_shot = nil   # :upper / :lower for the next character only
      sticky = nil     # :upper / :lower until \E
      emit = lambda do |str|
        str.each_char do |ch|
          mode = one_shot || sticky
          one_shot = nil
          out << case mode
                 when :upper then ch.upcase
                 when :lower then ch.downcase
                 else ch
                 end
        end
      end

      i = 0
      while i < rep.length
        c = rep[i]
        if c == '&'
          emit.call(match[0].to_s)
          i += 1
        elsif c == '\\' && i + 1 < rep.length
          n = rep[i + 1]
          case n
          when '0' then emit.call(match[0].to_s)
          when '1'..'9' then emit.call(match[n.to_i].to_s)
          when 'r' then out << "\n"
          when 'n' then out << "\0"
          when 't' then emit.call("\t")
          when 'u' then one_shot = :upper
          when 'l' then one_shot = :lower
          when 'U' then sticky = :upper
          when 'L' then sticky = :lower
          when 'E', 'e' then sticky = nil
          else emit.call(n) # \\ \& \/ and anything else: literal
          end
          i += 2
        else
          emit.call(c)
          i += 1
        end
      end
      out
    end

    # :s///c — walk the matches one at a time through the editor's
    # confirm prompt: y (yes), n (no), a (all remaining), l (this one,
    # then stop), q / <Esc> (stop).
    class Confirm
      def initialize(editor, re, replacement, first, last_line, global)
        @editor = editor
        @re = re
        @replacement = replacement
        @line = first
        @last_line = last_line
        @global = global
        @col = 0
        @subs = 0
      end

      def start
        advance
      end

      private

      def lines
        @editor.buffer_of_lines
      end

      # Find the next match at or after (@line, @col) and ask about it.
      def advance
        while @line <= @last_line && @line < lines.size
          text = lines[@line].to_s
          m = @col <= text.length ? @re.match(text, @col) : nil
          if m
            ask(m)
            return
          end
          @line += 1
          @col = 0
        end
        finish
      end

      def ask(match)
        @editor.instance_variable_set(:@line_index, @line)
        @editor.instance_variable_set(:@byte_pointer, match.pre_match.bytesize)
        @editor.confirm_prompt("replace with #{@replacement} (y/n/a/q/l)?", %w[y n a q l]) do |answer|
          case answer
          when 'y' then replace(match) && step_after_replace
          when 'l' then replace(match) && finish
          when 'n' then skip(match)
          when 'a' then replace(match) && replace_rest
          when 'q' then finish
          end
        end
      end

      def replace(match)
        text = lines[@line]
        rep = Substitute.expand(@replacement, match)
        b = match.begin(0)
        e = match.end(0)
        new_text = text[0, b] + rep + text[e..]
        parts = new_text.split("\n", -1)
        lines[@line, 1] = parts
        @last_line += parts.size - 1
        @editor.modified = true
        @subs += 1
        # Resume after the inserted text (on the last physical line).
        @line += parts.size - 1
        @col = parts.size > 1 ? parts.last.length - text[e..].length : b + rep.length
        @col += 1 if e == b # empty match: don't loop forever
        true
      end

      def step_after_replace
        next_line unless @global
        advance
      end

      def skip(match)
        @col = match.end(0) == match.begin(0) ? match.end(0) + 1 : match.end(0)
        next_line unless @global
        advance
      end

      def next_line
        @line += 1
        @col = 0
      end

      def replace_rest
        next_line unless @global
        while @line <= @last_line && @line < lines.size
          text = lines[@line].to_s
          m = @col <= text.length ? @re.match(text, @col) : nil
          if m
            replace(m)
            next_line unless @global
          else
            next_line
          end
        end
        finish
      end

      def finish
        @editor.status_message = "#{@subs} substitution#{@subs == 1 ? '' : 's'}"
      end
    end
  end
end
