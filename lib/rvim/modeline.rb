# frozen_string_literal: true

module Rvim
  module Modeline
    # vim: set option=value option=value :   (set form)
    # vim: option=value option=value         (no-set form)
    # vim only recognizes the marker at line start or after a blank, so
    # prose like "see config.vim: ..." is not a modeline.
    SET_FORM = /(?:\A|\s)(?:vim|ex):\s*se?t?\s+(?<opts>.+?):/.freeze
    PLAIN_FORM = /(?:\A|\s)(?:vim|ex):\s*(?<opts>.+?)(?::|$)/.freeze

    # A modeline is written by whoever authored the file, so it must not
    # reach options that name programs to run, files/dirs to write or
    # load, or expressions/functions to evaluate (vim: P_SECURE and
    # P_MLE). Otherwise opening a crafted file and pressing K, =, gq,
    # :make or :! runs attacker-chosen commands.
    FORBIDDEN = %i[
      shell shellcmdflag shellpipe shellredir keywordprg equalprg formatprg
      makeprg grepprg cscopeprg
      backupdir backupext directory undodir viewdir spellfile dictionary
      thesaurus runtimepath helpfile viminfo viminfofile tags path cdpath
      foldexpr foldtext formatexpr indentexpr includeexpr statusline tabline
      titlestring statuscolumn printexpr printheader
      omnifunc operatorfunc tagfunc quickfixtextfunc
      modeline modelines exrc secure write writeany lsp_enabled
    ].freeze

    def self.parse(line)
      m = SET_FORM.match(line) || PLAIN_FORM.match(line)
      return nil unless m

      m[:opts].split(/[\s:]+/).reject(&:empty?)
    end

    def self.apply(editor, buffer)
      return unless editor.settings.get(:modeline)

      n = editor.settings.get(:modelines).to_i
      return if n <= 0

      lines = buffer.lines
      head = (0...[n, lines.size].min)
      tail_start = [lines.size - n, head.last.to_i + 1].max
      tail = (tail_start...lines.size)

      (head.to_a + tail.to_a).uniq.each do |i|
        line = lines[i]
        next unless line

        tokens = parse(line)
        next unless tokens

        apply_tokens(editor, buffer, tokens)
      end
    end

    def self.apply_tokens(editor, buffer, tokens)
      tokens.each do |tok|
        m = tok.match(Rvim::Command::SET_TOKEN_RE)
        next unless m

        name = m[2]
        value = if m[1] == 'no'
                  false
                elsif m[3]
                  m[3].match?(/\A\d+\z/) ? m[3].to_i : m[3]
                else
                  true
                end
        next unless editor.settings.known?(name)
        next if FORBIDDEN.include?(editor.settings.normalize(name))

        editor.settings.set(name, value, buffer: buffer)
      end
    end
  end
end
