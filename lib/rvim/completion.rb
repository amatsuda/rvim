# frozen_string_literal: true

module Rvim
  module Completion
    # Collect the unique words of all buffer lines, drop the bare base,
    # filter to those starting with base. base = '' returns every distinct
    # word. They are sorted alphabetically or, with the [line, byte] of the
    # cursor, by where they are: the next one after the cursor comes first,
    # and the last one, with backward: true, is the closest before it.
    def self.candidates(buffer_lines, base, infercase: false, cursor: nil, backward: false)
      words = cursor ? words_around(buffer_lines, cursor) : buffer_lines.flat_map { |line| line.to_s.scan(Rvim::WordClass::WORD) }
      words = backward ? words.reverse.uniq.reverse : words.uniq
      base = base.to_s
      words.delete(base)

      unless base.empty?
        if infercase
          base_lower = base.downcase
          words = words.select { |w| w.downcase.start_with?(base_lower) }
          words = words.map { |w| match_case_to_base(w, base) }
        else
          words = words.select { |w| w.start_with?(base) }
        end
      end

      cursor ? words : words.sort
    end

    # All words from the cursor to the end and on from the start, except for
    # the one that the cursor is in or right behind.
    def self.words_around(buffer_lines, cursor)
      before = []
      after = []
      buffer_lines.each_with_index do |line, li|
        line.to_s.scan(Rvim::WordClass::WORD) do |word|
          start = $~.byteoffset(0).first
          if ([li, start] <=> cursor) >= 0
            after << word
          elsif li != cursor[0] || start + word.bytesize < cursor[1]
            before << word
          end
        end
      end
      after + before
    end

    def self.match_case_to_base(candidate, base)
      return candidate if base.empty?

      n = [base.length, candidate.length].min
      adjusted = candidate.dup
      n.times do |i|
        bc = base[i]
        cc = candidate[i]
        next if bc.nil? || cc.nil?

        adjusted[i] = if bc =~ /[A-Z]/
                       cc.upcase
                     elsif bc =~ /[a-z]/
                       cc.downcase
                     else
                       cc
                     end
      end
      adjusted
    end

    # The word, or the part of it, before byte_pointer.
    def self.base_at(line, byte_pointer)
      line.to_s.byteslice(0, byte_pointer).to_s[/#{Rvim::WordClass::WORD}\z/].to_s
    end

    def self.base_start(line, byte_pointer)
      byte_pointer - base_at(line, byte_pointer).bytesize
    end

    # Filename completion: base is the run of non-whitespace characters to the
    # left of the cursor (so paths like 'lib/foo' work).
    def self.path_base_at(line, byte_pointer)
      return '' if line.nil? || line.empty?

      i = byte_pointer
      while i > 0 && line.byteslice(i - 1, 1).b !~ /\s/
        i -= 1
      end
      line.byteslice(i, byte_pointer - i) || ''
    end

    def self.path_base_start(line, byte_pointer)
      return byte_pointer if line.nil? || line.empty?

      i = byte_pointer
      i -= 1 while i > 0 && line.byteslice(i - 1, 1).b !~ /\s/
      i
    end

    def self.candidates_files(base)
      glob = base.to_s.empty? ? '*' : "#{base}*"
      paths = Dir.glob(glob)
      paths.map { |p| File.directory?(p) ? "#{p}/" : p }.sort
    end

    def self.candidates_dictionary(base)
      return [] unless defined?(Rvim::Spell)

      dict = Rvim::Spell.dict
      return [] if dict.empty? || base.to_s.empty?

      dict.select { |w| w.start_with?(base.to_s.downcase) }.sort.first(50)
    end

    def self.candidates_lines(buffer_lines, base_line)
      base = base_line.to_s
      filtered = buffer_lines.uniq.reject { |l| l.to_s.empty? }
      filtered = filtered.select { |l| l.to_s.start_with?(base) } unless base.empty?
      filtered.reject { |l| l.to_s == base }.sort
    end
  end
end
