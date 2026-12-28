# frozen_string_literal: true

module Rvim
  class Command
    Parsed = Struct.new(:verb, :arg, :bang, :line_number, :sub, :range, :set_options, keyword_init: true)

    # Value side allows anything that isn't an unescaped space — the
    # tokenizer (split_set_args) already stops on those. So `\ ` and
    # any other non-whitespace bytes (including '#', '%', '/') are
    # valid value characters.
    SET_TOKEN_RE = /\A(no)?(\w+)(?:=(.+))?\??\z/

    FILTER_RE = /\A(?<range>%|\d+(?:,\d+)?|'<,'>)?!(?<cmd>.*)\z/.freeze

    SORT_RE = /\A
      (?<range>%|\d+(?:,\d+)?|'<,'>)?
      \s*sort
      (?<bang>!)?
      (?:\s+(?<flags>[uni]+))?
      \z
    /x.freeze

    # :g[lobal][!] / :v[global] followed by a pattern delimiter (any
    # non-word, non-blank char other than " and |, like vim).
    GLOBAL_RE = /\A(?<verb>g(?:l(?:o(?:b(?:al?)?)?)?)?|v(?:g(?:l(?:o(?:b(?:al?)?)?)?)?)?)(?<bang>!)?(?=(?<delim>[^\w\s"|]))/.freeze

    def self.parse(input)
      str = input.to_s.dup
      str = str[1..] if str.start_with?(':')
      str.strip!
      return nil if str.empty?

      # Peel a leading range (`.,$`, `'a,'b`, `/pat/;+2`, `%`, ...) off
      # once, up front. Plain numeric / % / '<,'> ranges keep their
      # historical representations ([a, b], :whole, :visual); anything
      # that needs editor state to resolve stays an ExRange.
      pre_range = nil
      range_obj, rest = Rvim::ExRange.scan(str)
      if range_obj
        token = str[0, str.length - rest.length]
        str = rest.lstrip
        if str.empty?
          return Parsed.new(verb: :goto, arg: nil, bang: false, line_number: token.to_i) if token.match?(/\A\d+\z/)

          return Parsed.new(verb: :goto, arg: nil, bang: false, line_number: nil, range: legacy_range(token) || range_obj)
        end
        pre_range = legacy_range(token) || range_obj
      end

      if (m = GLOBAL_RE.match(str))
        pattern, pos = Rvim::ExRange.scan_pattern(str, m[0].length + 1, m[:delim])
        return Parsed.new(
          verb: :global,
          range: pre_range || :whole,
          sub: { pattern: pattern },
          arg: str[pos..].to_s.strip,
          bang: m[:verb].start_with?('v') || !m[:bang].nil?,
          line_number: nil,
        )
      end

      if (sub = Rvim::Substitute.parse(str))
        return Parsed.new(verb: :sub, range: pre_range || :current, sub: sub, arg: nil, bang: false, line_number: nil)
      end

      if (m = FILTER_RE.match(str))
        if pre_range || m[:range]
          return Parsed.new(verb: :filter, range: pre_range || parse_range(m[:range]), arg: m[:cmd], bang: false, line_number: nil)
        else
          return Parsed.new(verb: :bang, arg: m[:cmd], bang: false, line_number: nil)
        end
      end

      if (m = SORT_RE.match(str))
        return Parsed.new(
          verb: :sort,
          range: pre_range || (m[:range] ? parse_range(m[:range]) : nil),
          arg: m[:flags].to_s,
          bang: !m[:bang].nil?,
          line_number: nil,
        )
      end

      generic_range = pre_range

      if (m = /\A(?<dir>>+|<+)\s*(?<count>\d*)\s*\z/.match(str))
        levels = m[:dir].length * (m[:dir].start_with?('>') ? 1 : -1)
        return Parsed.new(verb: :shift, arg: m[:count], sub: { levels: levels }, bang: false, line_number: nil, range: pre_range)
      end

      # :w>>file / :w>> file — append form glued to the verb.
      if (m = /\A(?<verb>w|write)(?<bang>!?)\s*(?<rest>>>.*)\z/.match(str))
        return Parsed.new(verb: :w, arg: m[:rest], bang: !m[:bang].empty?, line_number: nil, range: pre_range)
      end

      # :ka — set mark a (the mark name may abut the verb).
      if (m = /\Ak\s*(?<name>[a-zA-Z'`\[\]<>])\z/.match(str))
        return Parsed.new(verb: :mark, arg: m[:name], bang: false, line_number: nil, range: pre_range)
      end

      tokens = str.split(/\s+/, 2)
      head = tokens[0]
      arg = tokens[1]
      # Allow short verbs with an immediate numeric argument (e.g. :1t2, :5d3).
      # Split the leading letters off the head when the rest is digits.
      if (m = /\A(?<verb>[a-zA-Z]+!?)(?<rest>\d.*)\z/.match(head))
        head = m[:verb]
        arg = arg ? "#{m[:rest]} #{arg}" : m[:rest]
      end
      # :m$ / :t. / :m-2 / :co'a — the destination address can abut the verb.
      if (m = /\A(?<verb>m|mo|mov|move|t|co|cop|copy)(?<rest>[.$'+\-\/?\\].*)\z/.match(head))
        head = m[:verb]
        arg = arg ? "#{m[:rest]} #{arg}" : m[:rest]
      end
      bang = head.end_with?('!')
      verb_str = bang ? head.chomp('!') : head

      verb = case verb_str
             when 'w', 'write' then :w
             when 'q', 'quit' then :q
             when 'qa', 'qall', 'quitall' then :qa
             when 'wq' then :wq
             when 'x', 'xit', 'exi', 'exit' then :xit
             when 'u', 'un', 'undo' then :undo
             when 'red', 'redo' then :redo
             when 'on', 'only' then :only
             when 'clo', 'close' then :close
             when 'new' then :new
             when 'vne', 'vnew' then :vnew
             when 'ene', 'enew' then :enew
             when 'wa', 'wall' then :wall
             when 'wqa', 'wqall', 'xa', 'xall' then :wqall
             when 'up', 'update' then :update
             when 'sav', 'saveas' then :saveas
             when 'bf', 'bfirst', 'br', 'brewind' then :bfirst
             when 'bl', 'blast' then :blast
             when 'cfir', 'cfirst', 'cr', 'crewind' then :cfirst
             when 'cla', 'clast' then :clast
             when 'ma', 'mark' then :mark
             when 'delm', 'delmarks' then :delmarks
             when 'winc', 'wincmd' then :wincmd
             when 'star', 'startinsert' then :startinsert
             when 'stopi', 'stopinsert' then :stopinsert
             when 'cq', 'cquit' then :cq
             when 'a', 'append' then :append
             when 'i', 'insert' then :insert_lines
             when 'c', 'change' then :change_lines
             when 'e', 'edit' then :e
             when 'r', 'read' then :r
             when 'bn', 'bnext' then :bn
             when 'bp', 'bprev', 'bprevious' then :bp
             when 'b', 'buffer' then :b
             when 'bd', 'bdelete' then :bd
             when 'sp', 'split' then :sp
             when 'vsp', 'vsplit' then :vsp
             when 'set', 'se' then :set
             when 'setlocal', 'setl' then :setlocal
             when 'ls', 'buffers', 'files' then :ls
             when 'marks' then :marks
             when 'jumps' then :jumps
             when 'registers', 'reg', 'display' then :registers
             when 'tabnext', 'tabn' then :tabnext
             when 'tabprev', 'tabp', 'tabprevious', 'tabNext' then :tabprev
             when 'tabnew', 'tabe', 'tabedit' then :tabnew
             when 'tabclose', 'tabc' then :tabclose
             when 'tabonly', 'tabo' then :tabonly
             when 'tabmove', 'tabm' then :tabmove
             when 'resize', 'res' then :resize
             when 'vertical' then :vertical
             when 'source', 'so' then :source
             when 'runtime', 'runt' then :runtime
             when 'packadd' then :packadd
             when 'messages', 'mes', 'mess' then :messages
             when 'execute', 'exe' then :execute_cmd
             when 'normal', 'norm' then :normal
             when 'redraw', 'redr' then :redraw
             when 'redrawstatus', 'redraws' then :redraw
             when 'redrawtabline', 'redrawt' then :redraw
             when 'helptags', 'helpt' then :redraw
             when 'echohl', 'echoh' then :redraw
             when 'echomsg', 'echom' then :echo
             when 'echo' then :echo
             when 'echoerr', 'echoe' then :echo
             when 'echon' then :echo
             when 'silent', 'sil' then :silent
             when 'keepjumps', 'keepj' then :keepjumps
             when 'keepmarks', 'keepm' then :keepjumps
             when 'keepalt', 'keepa' then :keepjumps
             when 'noautocmd', 'noa' then :keepjumps
             when 'verbose', 'verb' then :verbose
             when 'redir', 'redi' then :redir
             when 'command', 'com' then :user_command_def
             when 'delcommand', 'delc' then :user_command_del
             when 'help', 'h' then :help
             when 'LspStatus', 'lspstatus' then :lsp_status
             when 'LspStop', 'lspstop' then :lsp_stop
             when 'LspDiagnostics', 'lspdiagnostics' then :lsp_diagnostics
             when 'LspDiagnosticFloat', 'lspdiagnosticfloat' then :lsp_diagnostic_float
             when 'LspHover', 'lsphover' then :lsp_hover
             when 'LspSignatureHelp', 'lspsignaturehelp' then :lsp_signature_help
             when 'LspDefinition', 'lspdefinition' then :lsp_definition
             when 'LspTypeDefinition', 'lsptypedefinition' then :lsp_type_definition
             when 'LspImplementation', 'lspimplementation' then :lsp_implementation
             when 'LspFold', 'lspfold' then :lsp_fold
             when 'LspIncomingCalls', 'lspincomingcalls' then :lsp_incoming_calls
             when 'LspOutgoingCalls', 'lspoutgoingcalls' then :lsp_outgoing_calls
             when 'LspSelectionExpand', 'lspselectionexpand' then :lsp_selection_expand
             when 'LspSelectionShrink', 'lspselectionshrink' then :lsp_selection_shrink
             when 'LspCodeLens', 'lspcodelens' then :lsp_code_lens
             when 'LspWatch', 'lspwatch' then :lsp_watch
             when 'LspDocumentLinks', 'lspdocumentlinks' then :lsp_document_links
             when 'LspGotoLink', 'lspgotolink' then :lsp_goto_link
             when 'LspWorkspaceFolders', 'lspworkspacefolders' then :lsp_workspace_folders
             when 'LspAddWorkspaceFolder', 'lspaddworkspacefolder' then :lsp_add_workspace_folder
             when 'LspRemoveWorkspaceFolder', 'lspremoveworkspacefolder' then :lsp_remove_workspace_folder
             when 'LspReferences', 'lspreferences' then :lsp_references
             when 'LspFormat', 'lspformat' then :lsp_format
             when 'LspSymbols', 'lspsymbols' then :lsp_symbols
             when 'LspWorkspaceSymbols', 'lspworkspacesymbols' then :lsp_workspace_symbols
             when 'LspRename', 'lsprename' then :lsp_rename
             when 'LspCodeAction', 'lspcodeaction' then :lsp_code_action
             when 'LspLog', 'lsplog' then :lsp_log
             when 'helpclose', 'helpc' then :helpclose
             when 'earlier', 'ear' then :earlier
             when 'later', 'lat' then :later
             when 'undolist', 'undol' then :undolist
             when 'mksession', 'mks' then :mksession
             when 'badd', 'bad' then :badd
             when 'terminal', 'term' then :terminal
             when 'lua' then :lua_chunk
             when 'luafile' then :luafile
             when 'history', 'his' then :history
             when 'map' then :map
             when 'nmap' then :nmap
             when 'vmap' then :vmap
             when 'imap' then :imap
             when 'omap' then :omap
             when 'noremap', 'no' then :noremap
             when 'nnoremap', 'nn' then :nnoremap
             when 'vnoremap', 'vn' then :vnoremap
             when 'inoremap', 'ino' then :inoremap
             when 'onoremap', 'ono' then :onoremap
             when 'unmap', 'unm' then :unmap
             when 'nunmap', 'nun' then :nunmap
             when 'vunmap', 'vu' then :vunmap
             when 'iunmap', 'iu' then :iunmap
             when 'ounmap', 'ou' then :ounmap
             when 'mapclear', 'mapc' then :mapclear
             when 'nmapclear', 'nmapc' then :nmapclear
             when 'vmapclear', 'vmapc' then :vmapclear
             when 'imapclear', 'imapc' then :imapclear
             when 'omapclear', 'omapc' then :omapclear
             when 'cmap', 'cm' then :cmap
             when 'cnoremap', 'cno' then :cnoremap
             when 'cunmap', 'cun' then :cunmap
             when 'cmapclear', 'cmapc' then :cmapclear
             when 'abbreviate', 'abbreviat', 'abbrevia', 'abbrevi', 'abbrev', 'abbre', 'abbr', 'abb', 'ab' then :abbrev
             when 'iabbrev', 'iabbre', 'iabbr', 'iabb', 'iab', 'ia' then :iabbrev
             when 'cabbrev', 'cabbre', 'cabbr', 'cabb', 'cab', 'ca' then :cabbrev
             when 'noreabbrev', 'noreabbre', 'noreabbr', 'noreabb', 'noreab', 'norea' then :noreabbrev
             when 'inoreabbrev', 'inoreabbre', 'inoreabbr', 'inoreabb', 'inoreab', 'inorea' then :inoreabbrev
             when 'cnoreabbrev', 'cnoreabbre', 'cnoreabbr', 'cnoreabb', 'cnoreab', 'cnorea' then :cnoreabbrev
             when 'unabbreviate', 'unabbreviat', 'unabbrevia', 'unabbrevi', 'unabbrev', 'unabbre', 'unabbr', 'unabb', 'unab', 'una' then :unabbrev
             when 'iunabbrev', 'iunabbre', 'iunabbr', 'iunabb', 'iunab', 'iuna' then :iunabbrev
             when 'cunabbrev', 'cunabbre', 'cunabbr', 'cunabb', 'cunab', 'cuna' then :cunabbrev
             when 'abclear', 'abc' then :abclear
             when 'iabclear', 'iabc' then :iabclear
             when 'cabclear', 'cabc' then :cabclear
             when 'let' then :let
             when 'fold', 'fo' then :fold
             when 'autocmd', 'au' then :autocmd
             when 'augroup', 'aug' then :augroup
             when 'd', 'delete' then :delete
             when 'y', 'yank' then :yank
             when 'p', 'put' then :put
             when 'm', 'move' then :move
             when 'co', 'copy', 't' then :copy
             when 'j', 'join' then :join
             when 'noh', 'nohlsearch' then :nohlsearch
             when 'retab' then :retab
             when 'cd', 'chdir' then :cd
             when 'pwd' then :pwd
             when 'vimgrep', 'vim' then :vimgrep
             when 'cnext', 'cn' then :cnext
             when 'cprev', 'cp', 'cprevious' then :cprev
             when 'cc' then :cc
             when 'clist', 'cl' then :clist
             when 'copen', 'cope' then :copen
             when 'cclose', 'cclo' then :cclose
             when 'lvimgrep', 'lvim' then :lvimgrep
             when 'lnext', 'lne' then :lnext
             when 'lprev', 'lp', 'lprevious' then :lprev
             when 'll' then :ll
             when 'llist', 'll!' then :llist
             when 'lopen', 'lop' then :lopen
             when 'lclose', 'lcl' then :lclose
             when 'lmake' then :lmake
             when 'lgrep' then :lgrep
             when 'diffthis', 'difft' then :diffthis
             when 'diffoff' then :diffoff
             when 'diffupdate', 'diffu' then :diffupdate
             when 'diffsplit', 'diffs' then :diffsplit
             when 'hi', 'highlight' then :hi
             when 'colorscheme', 'colo' then :colorscheme
             when 'checkhealth', 'checkh' then :checkhealth
             when 'digraph', 'digraphs', 'dig' then :digraphs
             when 'tag', 'ta' then :tag
             when 'tags' then :tags_list
             when 'tnext', 'tn' then :tnext
             when 'tprev', 'tp', 'tprevious' then :tprev
             when 'bufdo' then :bufdo
             when 'tabdo' then :tabdo
             when 'windo' then :windo
             when 'argdo' then :argdo
             when 'args', 'ar' then :args
             when 'argadd', 'arga' then :argadd
             when 'make' then :make
             when 'grep' then :grep
             else verb_str.to_sym
             end

      if verb == :set || verb == :setlocal
        set_options = parse_set(arg)
        return Parsed.new(verb: verb, arg: arg, bang: bang, line_number: nil, set_options: set_options)
      end

      Parsed.new(verb: verb, arg: arg, bang: bang, line_number: nil, range: generic_range)
    end

    def self.parse_set(args)
      # Tokenize on UNESCAPED whitespace so values can contain spaces
      # via vim's standard "\ " escape:
      #   :setlocal commentstring=#\ %s
      # Without this, the space splits the value off ("commentstring=#"
      # and "%s") and gcc loses the placeholder.
      tokens = split_set_args(args.to_s)
      tokens.map do |tok|
        m = tok.match(SET_TOKEN_RE)
        next unless m

        name = m[2]
        if m[1] == 'no'
          [name, false]
        elsif m[3]
          raw = m[3].gsub(/\\(.)/, '\1') # collapse \X -> X (space, comma, etc.)
          val = raw.match?(/\A\d+\z/) ? raw.to_i : raw
          [name, val]
        else
          [name, true]
        end
      end.compact
    end

    def self.split_set_args(str)
      out = []
      cur = +''
      i = 0
      while i < str.length
        c = str[i]
        if c == '\\' && i + 1 < str.length
          cur << c << str[i + 1]
          i += 2
        elsif c =~ /\s/
          out << cur unless cur.empty?
          cur = +''
          i += 1
        else
          cur << c
          i += 1
        end
      end
      out << cur unless cur.empty?
      out
    end

    # The pre-ExRange representations, kept because callers and tests
    # pattern-match on them: '%' => :whole, "'<,'>" => :visual,
    # 'N' / 'N,M' => [N, M]. Returns nil for anything richer.
    def self.legacy_range(token)
      return :whole if token == '%'
      return :visual if token == "'<,'>"
      return parse_range(token) if token.match?(/\A\d+(?:,\d+)?\z/)

      nil
    end

    def self.parse_range(token)
      return :current if token.nil? || token.empty?
      return :whole if token == '%'
      return :visual if token == "'<,'>"

      if token.include?(',')
        a, b = token.split(',').map(&:to_i)
        [a, b]
      else
        [token.to_i, token.to_i]
      end
    end

    def self.execute(editor, parsed)
      return unless parsed

      case parsed.verb
      when :w
        execute_write(editor, parsed)
      when :q
        execute_quit(editor, parsed)
      when :qa
        execute_quit_all(editor, parsed)
      when :wq
        execute_quit(editor, parsed) if execute_write(editor, parsed)
      when :cq
        editor.quit!(exit_code: 1)
      when :xit
        written = !(editor.modified || (parsed.arg && !parsed.arg.empty?)) || execute_write(editor, parsed)
        execute_quit(editor, parsed) if written
      when :update
        execute_write(editor, parsed) if editor.modified
      when :wall
        save_all_modified(editor)
      when :wqall
        save_all_modified(editor)
        execute_quit_all(editor, parsed)
      when :saveas
        execute_saveas(editor, parsed)
      when :undo
        editor.send(:undo, nil)
      when :redo
        editor.send(:redo, nil)
      when :only
        editor.only_window
      when :close
        if editor.windows.size < 2
          editor.status_message = 'E444: Cannot close last window'
        else
          editor.close_current_window
        end
      when :new, :vnew
        editor.new_window(parsed.verb == :vnew ? :vertical : :horizontal, parsed.arg)
        editor.instance_variable_get(:@config).editing_mode = :vi_command
      when :enew
        if editor.modified && !parsed.bang && !editor.settings.get(:hidden)
          editor.status_message = 'E37: No write since last change (add ! to override)'
        else
          editor.open(nil)
          editor.instance_variable_get(:@config).editing_mode = :vi_command
        end
      when :bfirst, :blast
        execute_buffer_edge(editor, parsed)
      when :cfirst, :clast
        qf = editor.quickfix
        n = parsed.arg.to_s.strip
        n = (parsed.verb == :cfirst ? 1 : qf.size).to_s if n.empty?
        execute_cc(editor, Parsed.new(verb: :cc, arg: n))
      when :mark
        execute_mark(editor, parsed)
      when :delmarks
        execute_delmarks(editor, parsed)
      when :wincmd
        ch = parsed.arg.to_s.strip[0]
        editor.status_message = 'E471: Argument required' unless ch && editor.window_command(ch)
      when :startinsert
        cfg = editor.instance_variable_get(:@config)
        if parsed.bang
          editor.instance_variable_set(:@byte_pointer, editor.buffer_of_lines[editor.line_index].to_s.bytesize)
        end
        cfg.editing_mode = :vi_insert
      when :stopinsert
        editor.instance_variable_get(:@config).editing_mode = :vi_command
      when :shift
        execute_shift(editor, parsed)
      when :append
        editor.start_ex_input(:append, range: parsed.range, line_number: parsed.line_number)
      when :insert_lines
        editor.start_ex_input(:insert, range: parsed.range, line_number: parsed.line_number)
      when :change_lines
        editor.start_ex_input(:change, range: parsed.range, line_number: parsed.line_number)
      when :e
        arg = parsed.arg.to_s.strip
        current = editor.filepath
        if arg.empty? && current.nil?
          editor.status_message = 'E32: No file name'
        elsif arg.empty? || (current && File.expand_path(arg) == File.expand_path(current))
          editor.reload_file(discard_changes: parsed.bang)
          editor.instance_variable_get(:@config).editing_mode = :vi_command
        else
          editor.open(parsed.arg)
          # :edit always lands you in normal mode (matches vim).
          # Telescope's select-default closes the picker via vim.cmd
          # ("edit ..."); without this, an `i`-prefixed selection
          # leaves you in insert mode on the opened file.
          editor.instance_variable_get(:@config).editing_mode = :vi_command
        end
      when :bn
        editor.next_buffer
        editor.instance_variable_get(:@config).editing_mode = :vi_command
      when :bp
        editor.prev_buffer
        editor.instance_variable_get(:@config).editing_mode = :vi_command
      when :b
        if parsed.arg.nil? || parsed.arg.empty?
          editor.status_message = 'E32: No buffer specified'
        else
          editor.switch_buffer_by(parsed.arg)
          # Same rationale as :edit above — telescope.builtin.buffers
          # closes its picker through vim.cmd("buffer N"), so an
          # `i`-prefixed selection would otherwise land in insert mode.
          editor.instance_variable_get(:@config).editing_mode = :vi_command
        end
      when :bd
        editor.delete_current_buffer(force: parsed.bang)
      when :set
        execute_set(editor, parsed, local: false)
      when :setlocal
        execute_set(editor, parsed, local: true)
      when :ls
        editor.show_list(format_buffers(editor))
      when :marks
        editor.show_list(format_marks(editor))
      when :jumps
        editor.show_list(format_jumps(editor))
      when :registers
        filter_chars = parsed.arg.to_s.scan(/\S/).reject { |c| c == '"' }
        editor.show_list(format_registers(editor, filter: filter_chars))
      when :tabnext
        editor.tab_advance
      when :tabprev
        editor.tab_retreat
      when :tabnew
        editor.tab_new(parsed.arg)
      when :tabclose
        editor.tab_close
      when :tabonly
        editor.tab_only
      when :tabmove
        execute_tabmove(editor, parsed)
      when :resize
        execute_resize(editor, parsed, vertical: false)
      when :vertical
        # :vertical resize N — parsed.arg should start with "resize"
        if parsed.arg.to_s.strip.start_with?('resize', 'res')
          inner = parsed.arg.to_s.sub(/\A(resize|res)\s*/, '')
          execute_resize(editor, Parsed.new(verb: :resize, arg: inner, bang: false, line_number: nil), vertical: true)
        end
      when :sp
        if parsed.arg && !parsed.arg.empty?
          editor.open(parsed.arg)
        end
        editor.split_horizontal
      when :vsp
        if parsed.arg && !parsed.arg.empty?
          editor.open(parsed.arg)
        end
        editor.split_vertical
      when :goto
        last = editor.buffer_of_lines.size - 1
        target = if parsed.line_number
                   (parsed.line_number - 1).clamp(0, last)
                 else
                   resolve_sub_range(editor, parsed.range).last
                 end
        editor.push_jump
        editor.instance_variable_set(:@line_index, target)
        editor.send(:snap_to_visible)
        editor.instance_variable_set(:@byte_pointer, 0)
      when :sub
        Rvim::Substitute.execute(editor, parsed)
      when :global
        execute_global(editor, parsed)
      when :source
        if parsed.arg.nil? || parsed.arg.empty?
          editor.status_message = 'E471: Argument required'
        else
          editor.source(parsed.arg)
        end
      when :runtime
        execute_runtime(editor, parsed)
      when :packadd
        execute_packadd(editor, parsed)
      when :messages
        editor.show_list(['Messages:'] + (editor.messages || []))
      when :execute_cmd
        execute_execute(editor, parsed)
      when :silent
        execute_silent(editor, parsed)
      when :normal
        execute_normal(editor, parsed)
      when :redraw
        # :redraw / :redrawstatus / :redrawtabline force a screen repaint
        # in vim. Our render loop draws whatever changed on every tick, so
        # only :redraw! has something to do. :helptags also
        # routes here — we don't ship a tags index, but lazy.nvim
        # follows every install/update with a :helptags pass that we
        # can safely ignore. :echohl (sets the highlight group for
        # subsequent :echo) is another decorative no-op.
        editor.send(:ed_clear_screen) if parsed.bang
      when :echo
        # :echo / :echomsg / :echon / :echoerr — surface the argument
        # as a status message. We strip leading/trailing quotes that
        # plugins commonly wrap around their text but otherwise pass
        # the literal through; expression evaluation is out of scope.
        arg = parsed.arg.to_s.strip
        arg = arg[1..-2].to_s if arg.length >= 2 && ((arg.start_with?('"') && arg.end_with?('"')) || (arg.start_with?("'") && arg.end_with?("'")))
        editor.status_message = arg unless arg.empty?
      when :keepjumps
        # :keepjumps / :keepmarks / :keepalt / :noautocmd are jump-list /
        # mark / autocommand-suppressing modifiers in vim. Our editor
        # doesn't model the side effects they elide, so the modifier is
        # a no-op — just re-parse and execute the inner command.
        execute_passthrough(editor, parsed)
      when :verbose
        execute_verbose(editor, parsed)
      when :redir
        execute_redir(editor, parsed)
      when :user_command_def
        execute_user_command_def(editor, parsed)
      when :user_command_del
        execute_user_command_del(editor, parsed)
      when :help
        execute_help(editor, parsed)
      when :helpclose
        editor.close_help_buffer
      when :lsp_status
        execute_lsp_status(editor)
      when :lsp_stop
        editor.lsp.shutdown
        editor.status_message = 'LSP: shut down'
      when :lsp_diagnostics
        execute_lsp_diagnostics(editor)
      when :lsp_diagnostic_float
        execute_lsp_diagnostic_float(editor)
      when :lsp_hover
        execute_lsp_hover(editor)
      when :lsp_signature_help
        execute_lsp_signature_help(editor)
      when :lsp_definition
        execute_lsp_definition(editor)
      when :lsp_type_definition
        execute_lsp_type_definition(editor)
      when :lsp_implementation
        execute_lsp_implementation(editor)
      when :lsp_fold
        execute_lsp_fold(editor)
      when :lsp_incoming_calls
        execute_lsp_incoming_calls(editor)
      when :lsp_outgoing_calls
        execute_lsp_outgoing_calls(editor)
      when :lsp_selection_expand
        execute_lsp_selection_expand(editor)
      when :lsp_selection_shrink
        execute_lsp_selection_shrink(editor)
      when :lsp_code_lens
        execute_lsp_code_lens(editor, parsed)
      when :lsp_watch
        execute_lsp_watch(editor)
      when :lsp_document_links
        execute_lsp_document_links(editor)
      when :lsp_goto_link
        execute_lsp_goto_link(editor)
      when :lsp_workspace_folders
        execute_lsp_workspace_folders(editor)
      when :lsp_add_workspace_folder
        execute_lsp_add_workspace_folder(editor, parsed)
      when :lsp_remove_workspace_folder
        execute_lsp_remove_workspace_folder(editor, parsed)
      when :lsp_references
        execute_lsp_references(editor)
      when :lsp_format
        execute_lsp_format(editor)
      when :lsp_symbols
        execute_lsp_symbols(editor)
      when :lsp_workspace_symbols
        execute_lsp_workspace_symbols(editor, parsed)
      when :lsp_rename
        execute_lsp_rename(editor, parsed)
      when :lsp_code_action
        execute_lsp_code_action(editor, parsed)
      when :lsp_log
        execute_lsp_log(editor)
      when :earlier
        execute_earlier(editor, parsed)
      when :later
        execute_later(editor, parsed)
      when :undolist
        editor.show_list(format_undo_list(editor))
      when :mksession
        execute_mksession(editor, parsed)
      when :badd
        if parsed.arg && !parsed.arg.empty?
          editor.add_buffer(parsed.arg.strip)
        end
      when :terminal
        execute_terminal(editor, parsed)
      when :lua_chunk
        editor.lua.captured_print = []
        editor.lua.eval(parsed.arg.to_s)
        captured = editor.lua.captured_print || []
        editor.lua.captured_print = nil
        unless captured.empty?
          # Split multi-line print output ("a\nb") into discrete rows
          # so show_list can page each individually, then prompt for
          # ENTER like NeoVim's "Press ENTER or type command to continue".
          lines = captured.flat_map { |chunk| chunk.to_s.split("\n", -1) }
          lines.pop while lines.last == '' # drop trailing newline-only entries
          if lines.size > 1
            editor.show_list(lines)
          elsif lines.size == 1
            editor.status_message = lines.first
          end
        end
      when :luafile
        if parsed.arg.nil? || parsed.arg.empty?
          editor.status_message = 'E471: Argument required'
        else
          editor.lua.load_file(File.expand_path(parsed.arg.to_s.strip))
        end
      when :history
        editor.show_list(format_history(editor))
      when :map, :nmap, :vmap, :imap, :omap, :cmap,
           :noremap, :nnoremap, :vnoremap, :inoremap, :onoremap, :cnoremap
        execute_map(editor, parsed)
      when :unmap, :nunmap, :vunmap, :iunmap, :ounmap, :cunmap
        execute_unmap(editor, parsed)
      when :mapclear, :nmapclear, :vmapclear, :imapclear, :omapclear, :cmapclear
        execute_mapclear(editor, parsed)
      when :abbrev, :iabbrev, :cabbrev, :noreabbrev, :inoreabbrev, :cnoreabbrev
        execute_abbrev(editor, parsed)
      when :unabbrev, :iunabbrev, :cunabbrev
        execute_unabbrev(editor, parsed)
      when :abclear, :iabclear, :cabclear
        execute_abclear(editor, parsed)
      when :let
        execute_let(editor, parsed)
      when :fold
        execute_fold(editor, parsed)
      when :bang
        execute_bang(editor, parsed)
      when :filter
        execute_filter(editor, parsed)
      when :r
        execute_read(editor, parsed)
      when :autocmd
        execute_autocmd(editor, parsed)
      when :augroup
        execute_augroup(editor, parsed)
      when :sort
        execute_sort(editor, parsed)
      when :delete
        execute_delete(editor, parsed)
      when :yank
        execute_yank(editor, parsed)
      when :put
        execute_put(editor, parsed)
      when :move
        execute_move(editor, parsed)
      when :copy
        execute_copy(editor, parsed)
      when :join
        execute_join(editor, parsed)
      when :nohlsearch
        execute_nohlsearch(editor, parsed)
      when :retab
        execute_retab(editor, parsed)
      when :cd
        execute_cd(editor, parsed)
      when :pwd
        execute_pwd(editor, parsed)
      when :vimgrep
        execute_vimgrep(editor, parsed)
      when :cnext
        execute_cnext(editor, parsed)
      when :cprev
        execute_cprev(editor, parsed)
      when :cc
        execute_cc(editor, parsed)
      when :clist, :copen
        editor.show_list(format_quickfix(editor))
      when :cclose
        editor.dismiss_list
      when :lvimgrep
        execute_lvimgrep(editor, parsed)
      when :lnext
        execute_lnext(editor, parsed)
      when :lprev
        execute_lprev(editor, parsed)
      when :ll
        execute_ll(editor, parsed)
      when :llist, :lopen
        editor.show_list(format_location_list(editor))
      when :lclose
        editor.dismiss_list
      when :lmake
        execute_lmake(editor, parsed)
      when :lgrep
        execute_lgrep(editor, parsed)
      when :diffthis
        execute_diffthis(editor, parsed)
      when :diffoff
        execute_diffoff(editor, parsed)
      when :diffupdate
        editor.recompute_diff_status
      when :diffsplit
        execute_diffsplit(editor, parsed)
      when :hi
        execute_hi(editor, parsed)
      when :colorscheme
        execute_colorscheme(editor, parsed)
      when :checkhealth
        execute_checkhealth(editor, parsed)
      when :digraphs
        execute_digraphs(editor, parsed)
      when :tag
        execute_tag(editor, parsed)
      when :tags_list
        editor.show_list(format_tag_stack(editor))
      when :tnext
        editor.tag_next
      when :tprev
        editor.tag_prev
      when :bufdo
        execute_bufdo(editor, parsed)
      when :tabdo
        execute_tabdo(editor, parsed)
      when :windo
        execute_windo(editor, parsed)
      when :argdo
        execute_argdo(editor, parsed)
      when :args
        execute_args(editor, parsed)
      when :argadd
        execute_argadd(editor, parsed)
      when :make
        execute_make(editor, parsed)
      when :grep
        execute_grep(editor, parsed)
      else
        if (uc = editor.user_commands[parsed.verb.to_s])
          execute_user_command(editor, uc, parsed)
        else
          editor.status_message = "E492: Not an editor command: #{parsed.verb}"
        end
      end
    rescue Rvim::ExRange::Error => e
      editor.status_message = e.message
    end

    MAP_MODIFIER_RE = /\A<(silent|unique|buffer|expr|nowait|script)>\s+/i.freeze

    def self.execute_map(editor, parsed)
      arg = parsed.arg.to_s.strip
      modes = Rvim::Keymap.modes_for(parsed.verb, bang: parsed.bang)

      if arg.empty?
        editor.show_list(format_mappings(editor, modes))
        return
      end

      silent = false
      while (m = MAP_MODIFIER_RE.match(arg))
        silent = true if m[1].downcase == 'silent'
        arg = arg[m[0].length..-1]
      end

      lhs_raw, rhs_raw = arg.split(/\s+/, 2)
      if rhs_raw.nil? || rhs_raw.empty?
        lhs = Rvim::Keymap.expand(lhs_raw, leader: editor.mapleader)
        editor.show_list(format_mappings(editor, modes, lhs_filter: lhs))
        return
      end

      lhs = Rvim::Keymap.expand(lhs_raw, leader: editor.mapleader)
      rhs = Rvim::Keymap.expand(rhs_raw, leader: editor.mapleader)
      recursive = !Rvim::Keymap.noremap?(parsed.verb)
      editor.keymap.add(modes, lhs, rhs, recursive: recursive, silent: silent)
    end

    def self.execute_unmap(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E474: Invalid argument: usage: :unmap lhs'
        return
      end

      lhs = Rvim::Keymap.expand(arg, leader: editor.mapleader)
      modes = Rvim::Keymap.modes_for(parsed.verb, bang: parsed.bang)
      editor.keymap.remove(modes, lhs)
    end

    MODE_TAGS = {
      normal: 'n',
      visual: 'v',
      insert: 'i',
      op_pending: 'o',
      cmdline: 'c',
    }.freeze

    def self.format_mappings(editor, modes, lhs_filter: nil)
      header = '   mode  lhs                rhs'
      rows = []
      modes.each do |mode|
        editor.keymap.each(mode) do |lhs, mapping|
          next if lhs_filter && lhs != lhs_filter

          tag = MODE_TAGS[mode] || ' '
          marker = mapping.recursive ? ' ' : '*'
          rows << format(
            '   %s%s    %-18s %s',
            tag,
            marker,
            Rvim::Keymap.render(lhs),
            Rvim::Keymap.render(mapping.rhs),
          )
        end
      end
      ['Mappings', header, *rows]
    end

    def self.execute_delete(editor, parsed)
      start_line, end_line = resolve_range_default_current(editor, parsed)
      register = parsed.arg.to_s.strip
      lines = editor.buffer_of_lines[start_line..end_line]
      text = lines.map(&:to_s).join("\n")
      kind = :line
      if register.empty?
        editor.send(:write_register, text, kind, register: nil)
      else
        editor.send(:write_register, text, kind, register: register)
      end
      editor.replace_line_range(start_line, end_line, [])
      ensure_buffer_nonempty(editor)
    end

    def self.execute_yank(editor, parsed)
      start_line, end_line = resolve_range_default_current(editor, parsed)
      register = parsed.arg.to_s.strip
      lines = editor.buffer_of_lines[start_line..end_line]
      text = lines.map(&:to_s).join("\n")
      kind = :line
      if register.empty?
        editor.send(:write_register, text, kind, register: nil)
      else
        editor.send(:write_register, text, kind, register: register)
      end
    end

    def self.execute_put(editor, parsed)
      register = parsed.arg.to_s.strip
      register = nil if register.empty?
      entry = editor.read_register(register)
      return unless entry

      lines = entry.text.to_s.split("\n", -1)
      lines.pop if lines.last == ''

      target = if parsed.range
                 _, end_line = resolve_sub_range(editor, parsed.range)
                 end_line
               else
                 editor.line_index
               end
      target = -1 if parsed.bang # ":put!" puts above current/range start
      if parsed.bang && parsed.range
        start_line, _ = resolve_sub_range(editor, parsed.range)
        target = start_line - 1
      end

      editor.insert_lines_after(target, lines)
    end

    # Destination of :move / :copy as a 1-based line number (0 = above
    # the first line), or nil after reporting an invalid address.
    def self.resolve_destination(editor, arg)
      addr = Rvim::ExRange.parse_address(arg.to_s)
      unless addr
        editor.status_message = 'E14: Invalid address'
        return nil
      end
      (Rvim::ExRange.resolve_address(editor, addr) + 1).clamp(0, editor.buffer_of_lines.size)
    end

    def self.execute_move(editor, parsed)
      start_line, end_line = parsed.range ? resolve_sub_range(editor, parsed.range) : [editor.line_index] * 2
      target = resolve_destination(editor, parsed.arg) or return
      if target > start_line && target <= end_line
        editor.status_message = 'E134: Cannot move a range of lines into itself'
        return
      end

      moving = editor.buffer_of_lines[start_line..end_line].map(&:dup)
      # Remove from original position
      editor.buffer_of_lines.slice!(start_line, end_line - start_line + 1)
      # Adjust target if it was AFTER the cut
      target -= (end_line - start_line + 1) if target > end_line
      target = target.clamp(0, editor.buffer_of_lines.size)
      editor.buffer_of_lines.insert(target, *moving)
      editor.instance_variable_set(:@line_index, target.clamp(0, [editor.buffer_of_lines.size - 1, 0].max))
      editor.instance_variable_set(:@byte_pointer, 0)
      editor.modified = true
    end

    def self.execute_copy(editor, parsed)
      start_line, end_line = parsed.range ? resolve_sub_range(editor, parsed.range) : [editor.line_index] * 2
      target = resolve_destination(editor, parsed.arg) or return

      copied = editor.buffer_of_lines[start_line..end_line].map(&:dup)
      editor.buffer_of_lines.insert(target, *copied)
      editor.instance_variable_set(:@line_index, target)
      editor.instance_variable_set(:@byte_pointer, 0)
      editor.modified = true
    end

    def self.execute_join(editor, parsed)
      start_line, end_line = if parsed.range
                               resolve_sub_range(editor, parsed.range)
                             else
                               cur = editor.line_index
                               last = [cur + 1, editor.buffer_of_lines.size - 1].min
                               [cur, last]
                             end
      return if start_line >= end_line

      sep = parsed.bang ? '' : ' '
      lines = editor.buffer_of_lines[start_line..end_line]
      first = lines.first.to_s
      rest = lines[1..-1].map { |l| l.to_s.lstrip }
      joined = parsed.bang ? (first + rest.join) : ([first.rstrip, *rest.reject(&:empty?)].join(sep))
      editor.replace_line_range(start_line, end_line, [joined])
    end

    def self.execute_nohlsearch(editor, _parsed)
      editor.instance_variable_set(:@search_matches, [])
      editor.instance_variable_set(:@search_pattern, nil)
    end

    # Redo the blanks that contain a tab, or with ! also runs of spaces, for
    # the new 'tabstop' and 'expandtab'. The text stays in its columns.
    def self.execute_retab(editor, parsed)
      arg = parsed.arg.to_s.strip
      unless arg.match?(/\A\d*\z/)
        editor.status_message = "E475: Invalid argument: #{arg}"
        return
      end

      old_width = editor.tab_columns
      new_width = arg.to_i.positive? ? arg.to_i : old_width
      first, last = parsed.range ? resolve_sub_range(editor, parsed.range) : [0, editor.buffer_of_lines.size - 1]
      (first..last).each do |i|
        line = editor.buffer_of_lines[i]
        retabbed = retab_line(editor, line, old_width, new_width, spaces_too: parsed.bang)
        next if retabbed == line

        editor.buffer_of_lines[i] = String.new(retabbed, encoding: line.encoding)
        editor.modified = true
      end
      editor.settings.set(:tabstop, new_width)
    end

    def self.retab_line(editor, line, old_width, new_width, spaces_too:)
      return line unless line.include?("\t") || (spaces_too && line.include?('  '))

      runs = Rvim::Selection.cells(line, old_width).chunk_while { |a, b| [a, b].all? { |c| [' ', "\t"].include?(c.text) } }
      runs.map do |cells|
        text = cells.map(&:text).join
        next text unless text.include?("\t") || (spaces_too && text.match?(/\A {2,}\z/))

        blanks = editor.blanks_between(cells.first.vcol, cells.last.end_vcol + 1, new_width)
        text.include?("\t") || blanks.length < text.length ? blanks : text
      end.join
    end

    def self.execute_cd(editor, parsed)
      path = parsed.arg.to_s.strip
      target = path.empty? ? Dir.home : File.expand_path(path)
      Dir.chdir(target)
      editor.status_message = Dir.pwd
    rescue => e
      editor.status_message = "E: cd: #{e.message}"
    end

    def self.execute_pwd(editor, _parsed)
      editor.status_message = Dir.pwd
    end

    def self.resolve_range_default_current(editor, parsed)
      if parsed.range
        resolve_sub_range(editor, parsed.range)
      else
        # No range — ":delete N" treats arg as a count when arg looks like a number.
        count = parsed.arg.to_s.strip
        if count =~ /\A\d+\z/
          start_line = editor.line_index
          end_line = [start_line + count.to_i - 1, editor.buffer_of_lines.size - 1].min
          [start_line, end_line]
        else
          [editor.line_index, editor.line_index]
        end
      end
    end

    def self.ensure_buffer_nonempty(editor)
      if editor.buffer_of_lines.empty?
        editor.buffer_of_lines << String.new('', encoding: editor.encoding)
        editor.instance_variable_set(:@line_index, 0)
        editor.instance_variable_set(:@byte_pointer, 0)
      end
    end

    # Replace standalone % with current filepath and # with alternate.
    # Use \% / \# to escape.
    def self.expand_filenames(editor, str)
      out = +''
      i = 0
      bytes = str.to_s
      while i < bytes.length
        c = bytes[i]
        if c == '\\' && (bytes[i + 1] == '%' || bytes[i + 1] == '#')
          out << bytes[i + 1]
          i += 2
        elsif c == '%' && editor.filepath
          out << editor.filepath
          i += 1
        elsif c == '#' && editor.alternate_filepath
          out << editor.alternate_filepath
          i += 1
        else
          out << c
          i += 1
        end
      end
      out
    end

    def self.execute_make(editor, parsed)
      args = parsed.arg.to_s
      prg = editor.settings.get(:makeprg).to_s
      prg = 'make' if prg.empty?
      cmd = args.empty? ? prg : "#{prg} #{args}"
      result = Rvim::Filter.run(cmd, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
      output = result.stdout.to_s + result.stderr.to_s
      entries = Rvim::Errorformat.parse(output, editor.settings.get(:errorformat))
      editor.quickfix.set(entries)
      if entries.empty?
        editor.status_message = '(No errors)'
      else
        editor.status_message = "(1 of #{entries.size}) #{format_quickfix_summary(entries.first)}"
        jump_to_quickfix_entry(editor, entries.first) unless parsed.bang
      end
    end

    def self.execute_grep(editor, parsed)
      args = parsed.arg.to_s.strip
      if args.empty?
        editor.status_message = 'E471: usage: :grep PATTERN [FILES]'
        return
      end

      prg = editor.settings.get(:grepprg).to_s
      prg = 'grep -n' if prg.empty?
      cmd = if prg.include?('$*')
              prg.sub('$*', args)
            else
              "#{prg} #{args}"
            end
      result = Rvim::Filter.run(cmd, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
      output = result.stdout.to_s
      gfm = editor.settings.get(:grepformat).to_s
      gfm = editor.settings.get(:errorformat).to_s if gfm.empty?
      entries = Rvim::Errorformat.parse(output, gfm)
      editor.quickfix.set(entries)
      if entries.empty?
        editor.status_message = "E480: No match: #{args}"
      else
        editor.status_message = "(1 of #{entries.size}) #{format_quickfix_summary(entries.first)}"
        jump_to_quickfix_entry(editor, entries.first) unless parsed.bang
      end
    end

    # A step in the current buffer: the one that :bufdo etc. are run in only
    # records the changes of the buffer that it started from.
    def self.execute_as_undo_step(editor, cmd)
      editor.send(:command_undo_step) { execute(editor, parse(cmd)) }
    end

    def self.execute_bufdo(editor, parsed)
      cmd = parsed.arg.to_s
      return if cmd.empty?

      saved = editor.current_buffer
      editor.buffer_order.each do |id|
        buf = editor.buffers[id]
        next unless buf

        editor.swap_to_buffer(buf)
        execute_as_undo_step(editor, cmd)
      end
      editor.swap_to_buffer(saved) if saved && editor.buffers.values.include?(saved)
    end

    def self.execute_tabdo(editor, parsed)
      cmd = parsed.arg.to_s
      return if cmd.empty?

      saved_idx = editor.current_tab_index
      editor.tabs.size.times do |i|
        editor.swap_to_tab(i)
        execute_as_undo_step(editor, cmd)
      end
      editor.swap_to_tab(saved_idx) if saved_idx && saved_idx < editor.tabs.size
    end

    def self.execute_windo(editor, parsed)
      cmd = parsed.arg.to_s
      return if cmd.empty?

      saved = editor.current_window
      editor.windows.dup.each do |win|
        editor.send(:activate_window, win)
        execute_as_undo_step(editor, cmd)
      end
      editor.send(:activate_window, saved) if saved && editor.windows.include?(saved)
    end

    def self.execute_argdo(editor, parsed)
      cmd = parsed.arg.to_s
      return if cmd.empty?

      editor.arg_list.each do |path|
        editor.open(path)
        execute_as_undo_step(editor, cmd)
      end
    end

    def self.execute_args(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        list = editor.arg_list
        if list.empty?
          editor.status_message = 'E163: there is no argument list'
        else
          editor.show_list(['Argument list', *list.each_with_index.map { |p, i| format('   %2d  %s', i + 1, p) }])
        end
        return
      end

      paths = arg.split(/\s+/).flat_map { |p| Dir.glob(p).empty? ? [p] : Dir.glob(p) }
      editor.set_arg_list(paths)
    end

    def self.execute_argadd(editor, parsed)
      arg = parsed.arg.to_s.strip
      return if arg.empty?

      arg.split(/\s+/).each { |p| editor.add_arg(p) }
    end

    def self.execute_tag(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E471: usage: :tag NAME'
        return
      end

      editor.tag_jump(arg)
    end

    def self.format_tag_stack(editor)
      header = '   #  name              file:line'
      rows = editor.tag_stack.each_with_index.map do |e, i|
        format('   %2d  %-16s  %s:%d', i + 1, e[:name].to_s[0, 16], (e[:file] || '').to_s, e[:line_index] + 1)
      end
      ['Tag stack', header, *rows]
    end

    def self.execute_digraphs(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.show_list(format_digraphs)
        return
      end

      tokens = arg.split(/\s+/)
      pair, code_token = tokens
      if pair.nil? || pair.length != 2 || code_token.nil?
        editor.status_message = 'E471: usage: :digraph d1d2 N'
        return
      end

      code = code_token.to_i
      if code <= 0
        editor.status_message = 'E471: codepoint must be positive integer'
        return
      end

      Rvim::Digraphs.define(pair, code)
    end

    def self.format_digraphs
      header = '   pair  char  codepoint'
      rows = []
      Rvim::Digraphs.each do |pair, ch|
        rows << format('   %-4s  %-4s  U+%04X', pair, ch, ch.codepoints.first || 0)
      end
      ['Digraphs', header, *rows]
    end

    def self.execute_hi(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.show_list(format_highlights)
        return
      end

      tokens = arg.split(/\s+/)
      group = tokens.shift

      if group&.casecmp?('clear')
        if tokens.empty?
          Rvim::Highlights.reset_to_defaults!
        else
          Rvim::Highlights.clear(tokens.first)
        end
        return
      end

      attrs = {}
      tokens.each do |t|
        next unless t.include?('=')

        key, val = t.split('=', 2)
        case key.downcase
        when 'ctermfg' then attrs[:fg] = val
        when 'ctermbg' then attrs[:bg] = val
        when 'cterm', 'gui'
          val.to_s.split(',').each do |a|
            case a.downcase
            when 'bold' then attrs[:bold] = true
            when 'italic' then attrs[:italic] = true
            when 'underline' then attrs[:underline] = true
            when 'reverse', 'inverse' then attrs[:reverse] = true
            when 'none' then attrs.merge!(bold: false, italic: false, underline: false, reverse: false)
            end
          end
        end
      end

      Rvim::Highlights.set(group, **attrs)
    end

    def self.format_highlights
      header = '   group         fg              bg              attrs'
      rows = Rvim::Highlights.groups.map do |name, attr|
        attrs = []
        attrs << 'bold' if attr.bold
        attrs << 'italic' if attr.italic
        attrs << 'underline' if attr.underline
        attrs << 'reverse' if attr.reverse
        format(
          '   %-13s %-15s %-15s %s',
          name[0, 13],
          (attr.fg || '').to_s[0, 15],
          (attr.bg || '').to_s[0, 15],
          attrs.join(','),
        )
      end
      ['Highlight groups', header, *rows]
    end

    def self.execute_colorscheme(editor, parsed)
      name = parsed.arg.to_s.strip
      if name.empty?
        editor.status_message = 'colorscheme name required'
        return
      end

      if name == 'default'
        Rvim::Highlights.reset_to_defaults!
        return
      end

      target = find_colorscheme(editor, name)
      if target
        editor.source(target)
        editor.let_vars['colors_name'] = name
      else
        editor.status_message = "E185: Cannot find color scheme '#{name}'"
      end
    end

    # Walk &runtimepath (matches NeoVim) plus our legacy ~/.config
    # fallbacks. Lua plugins live under runtime/colors/*.lua; the
    # historical ones were .vim.
    # :checkhealth [name1 name2 ...]
    #
    # Bare form discovers every `lua/<plugin>/health.lua` (or
    # `lua/<plugin>/health/init.lua`) on runtimepath and runs each.
    # Named form runs only the listed plugins' health.check().
    # Output goes into a new scratch buffer named "[health]".
    def self.execute_checkhealth(editor, parsed)
      arg = parsed.arg.to_s.strip
      runtime = editor.lua
      unless runtime&.available?
        editor.status_message = 'Lua unavailable: cannot run :checkhealth'
        return
      end

      targets = if arg.empty?
                  discover_health_modules(editor)
                else
                  arg.split(/\s+/).map { |n| n.include?('.') ? n : "#{n}.health" }
                end

      if targets.empty?
        editor.status_message = 'No health checks found'
        return
      end

      lines = []
      targets.each do |modname|
        lines << ('=' * 78)
        lines << modname
        lines << ''
        entries = run_health_check(runtime, modname)
        render_health_entries(entries).each { |l| lines << l }
        lines << ''
      end

      open_health_buffer(editor, lines)
    end

    def self.discover_health_modules(editor)
      rtp = editor.settings.get(:runtimepath).to_s.split(',').map { |p| File.expand_path(p.strip) }.reject(&:empty?)
      seen = {}
      rtp.each do |dir|
        Dir.glob(File.join(dir, 'lua', '*', 'health.lua')).each do |path|
          name = File.basename(File.dirname(path))
          seen["#{name}.health"] ||= true
        end
        Dir.glob(File.join(dir, 'lua', '*', 'health', 'init.lua')).each do |path|
          name = File.basename(File.dirname(File.dirname(path)))
          seen["#{name}.health"] ||= true
        end
      end
      seen.keys.sort
    end

    def self.run_health_check(runtime, modname)
      # The Lua side returns an array of {kind, msg, advice} entries.
      result = runtime.eval("return vim.health._run(#{modname.inspect})")
      return [] unless result.respond_to?(:to_h)

      h = result.to_h
      (1..h.size).map { |i| (h[i] || h[i.to_f]) }.compact.map do |entry|
        eh = entry.respond_to?(:to_h) ? entry.to_h : {}
        { 'kind' => eh['kind'].to_s, 'msg' => eh['msg'].to_s, 'advice' => eh['advice'].to_s }
      end
    end

    HEALTH_MARKS = {
      'start' => '##',
      'ok'    => 'OK',
      'warn'  => 'WARNING',
      'error' => 'ERROR',
      'info'  => 'INFO',
    }.freeze

    def self.render_health_entries(entries)
      out = []
      entries.each do |e|
        if e['kind'] == 'start'
          out << "## #{e['msg']}"
        else
          mark = HEALTH_MARKS[e['kind']] || e['kind'].upcase
          out << "- #{mark}: #{e['msg']}"
          e['advice'].to_s.split("\n").each { |a| out << "    #{a}" } unless e['advice'].to_s.empty?
        end
      end
      out
    end

    def self.open_health_buffer(editor, lines)
      buf = Rvim::Buffer.new(editor.next_buffer_id_bump!, '[health]',
                             encoding: editor.encoding, scratch: true, listed: false)
      buf.lines = lines.map { |l| String.new(l.to_s, encoding: editor.encoding) }
      buf.lines = [String.new('', encoding: editor.encoding)] if buf.lines.empty?
      editor.register_buffer(buf)
      editor.swap_to_buffer(buf)
      editor.status_message = nil
    end

    def self.find_colorscheme(editor, name)
      rtp = editor.settings.get(:runtimepath).to_s.split(',').map { |p| File.expand_path(p.strip) }.reject(&:empty?)
      candidates = rtp.flat_map do |dir|
        [
          File.join(dir, "colors/#{name}.lua"),
          File.join(dir, "colors/#{name}.vim"),
        ]
      end
      candidates += [
        File.expand_path("~/.config/rvim/colors/#{name}.vim"),
        File.expand_path("~/.rvim/colors/#{name}.vim"),
      ]
      candidates.find { |p| File.exist?(p) }
    end

    def self.execute_diffthis(editor, _parsed)
      buf = editor.current_buffer
      return unless buf

      buf.diff_active = true
      editor.recompute_diff_status
    end

    def self.execute_diffoff(editor, parsed)
      bufs = parsed.bang ? editor.buffers.values : [editor.current_buffer].compact
      bufs.each do |b|
        b.diff_active = false
        b.diff_status = nil
      end
    end

    def self.execute_diffsplit(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E32: No file name'
        return
      end

      current = editor.current_buffer
      current.diff_active = true if current
      editor.split_vertical
      editor.open(arg)
      editor.current_buffer.diff_active = true if editor.current_buffer
      editor.recompute_diff_status
    end

    def self.execute_lvimgrep(editor, parsed)
      list = current_location_list(editor)
      return unless list

      run_vimgrep(editor, parsed, list, label: 'location list')
    end

    def self.execute_lnext(editor, _parsed)
      list = current_location_list(editor)
      if list.nil? || list.empty?
        editor.status_message = 'E776: no location list'
        return
      end

      entry = list.advance(+1)
      jump_to_quickfix_entry(editor, entry)
      editor.status_message = "(#{list.index + 1} of #{list.size}) #{format_quickfix_summary(entry)}"
    end

    def self.execute_lprev(editor, _parsed)
      list = current_location_list(editor)
      if list.nil? || list.empty?
        editor.status_message = 'E776: no location list'
        return
      end

      entry = list.advance(-1)
      jump_to_quickfix_entry(editor, entry)
      editor.status_message = "(#{list.index + 1} of #{list.size}) #{format_quickfix_summary(entry)}"
    end

    def self.execute_ll(editor, parsed)
      list = current_location_list(editor)
      if list.nil? || list.empty?
        editor.status_message = 'E776: no location list'
        return
      end

      n = parsed.arg.to_s.strip
      idx = n.empty? ? list.index : n.to_i - 1
      entry = list.at(idx)
      if entry
        jump_to_quickfix_entry(editor, entry)
      else
        editor.status_message = 'E553: No more items'
      end
    end

    def self.execute_lmake(editor, parsed)
      list = current_location_list(editor)
      return unless list

      args = parsed.arg.to_s
      prg = editor.settings.get(:makeprg).to_s
      prg = 'make' if prg.empty?
      cmd = args.empty? ? prg : "#{prg} #{args}"
      result = Rvim::Filter.run(cmd, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
      output = result.stdout.to_s + result.stderr.to_s
      entries = Rvim::Errorformat.parse(output, editor.settings.get(:errorformat))
      list.set(entries)
      report_list_status(editor, entries, parsed.bang, '(No errors)')
    end

    def self.execute_lgrep(editor, parsed)
      list = current_location_list(editor)
      return unless list

      args = parsed.arg.to_s.strip
      if args.empty?
        editor.status_message = 'E471: usage: :lgrep PATTERN [FILES]'
        return
      end

      prg = editor.settings.get(:grepprg).to_s
      prg = 'grep -n $* /dev/null' if prg.empty?
      cmd = prg.include?('$*') ? prg.sub('$*', args) : "#{prg} #{args}"
      result = Rvim::Filter.run(cmd, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
      gfm = editor.settings.get(:grepformat).to_s
      gfm = editor.settings.get(:errorformat).to_s if gfm.empty?
      entries = Rvim::Errorformat.parse(result.stdout.to_s, gfm)
      list.set(entries)
      report_list_status(editor, entries, parsed.bang, "E480: No match: #{args}")
    end

    def self.current_location_list(editor)
      win = editor.current_window
      unless win
        editor.status_message = 'E776: no location list (no current window)'
        return nil
      end

      win.location_list
    end

    def self.report_list_status(editor, entries, bang, empty_message)
      if entries.empty?
        editor.status_message = empty_message
      else
        editor.status_message = "(1 of #{entries.size}) #{format_quickfix_summary(entries.first)}"
        jump_to_quickfix_entry(editor, entries.first) unless bang
      end
    end

    def self.format_location_list(editor)
      win = editor.current_window
      return ['No window'] unless win

      list = win.location_list
      header = '   #  file:line:col  text'
      rows = list.entries.each_with_index.map do |e, i|
        marker = i == list.index ? '>' : ' '
        format('%s %3d  %s:%d:%d  %s', marker, i + 1, e.file, e.line, e.col, e.text.to_s[0, 80])
      end
      ['Location list', header, *rows]
    end

    def self.run_vimgrep(editor, parsed, target_list, label:)
      arg = parsed.arg.to_s.strip
      m = VIMGREP_RE.match(arg)
      unless m
        editor.status_message = "E682: usage: :#{label.start_with?('loc') ? 'lvimgrep' : 'vimgrep'} /pattern/ {files}"
        return
      end

      begin
        pattern = Regexp.new(m[:pat])
      rescue RegexpError => e
        editor.status_message = "E383: Invalid pattern: #{e.message}"
        return
      end

      entries = []
      m[:files].split(/\s+/).each do |g|
        Dir.glob(g).each do |path|
          next unless File.file?(path)

          File.foreach(path).with_index do |line, i|
            md = pattern.match(line)
            next unless md

            entries << Rvim::Quickfix::Entry.new(
              file: path,
              line: i + 1,
              col: md.begin(0) + 1,
              text: line.chomp,
            )
          end
        end
      end

      target_list.set(entries)
      report_list_status(editor, entries, parsed.bang, "E480: No match: #{m[:pat]}")
    end

    VIMGREP_RE = %r{\A/(?<pat>(?:\\.|[^/])*)/\s+(?<files>.+)\z}.freeze

    def self.execute_vimgrep(editor, parsed)
      run_vimgrep(editor, parsed, editor.quickfix, label: 'quickfix')
    end

    def self.execute_cnext(editor, _parsed)
      qf = editor.quickfix
      if qf.empty?
        editor.status_message = 'E42: No Errors'
        return
      end

      entry = qf.advance(+1)
      jump_to_quickfix_entry(editor, entry)
      editor.status_message = "(#{qf.index + 1} of #{qf.size}) #{format_quickfix_summary(entry)}"
    end

    def self.execute_cprev(editor, _parsed)
      qf = editor.quickfix
      if qf.empty?
        editor.status_message = 'E42: No Errors'
        return
      end

      entry = qf.advance(-1)
      jump_to_quickfix_entry(editor, entry)
      editor.status_message = "(#{qf.index + 1} of #{qf.size}) #{format_quickfix_summary(entry)}"
    end

    def self.execute_cc(editor, parsed)
      qf = editor.quickfix
      if qf.empty?
        editor.status_message = 'E42: No Errors'
        return
      end

      n = parsed.arg.to_s.strip
      idx = n.empty? ? qf.index : n.to_i - 1
      entry = qf.at(idx)
      if entry
        jump_to_quickfix_entry(editor, entry)
        editor.status_message = "(#{qf.index + 1} of #{qf.size}) #{format_quickfix_summary(entry)}"
      else
        editor.status_message = "E553: No more items"
      end
    end

    def self.jump_to_quickfix_entry(editor, entry)
      return unless entry

      if entry.file && entry.file != editor.filepath
        editor.open(entry.file)
      end
      editor.push_jump
      editor.instance_variable_set(:@line_index, [entry.line - 1, 0].max)
      target_line = editor.buffer_of_lines[editor.line_index] || ''
      editor.instance_variable_set(:@byte_pointer, (entry.col - 1).clamp(0, target_line.bytesize))
    end

    def self.format_quickfix(editor)
      header = '   #  file:line:col  text'
      rows = []
      editor.quickfix.entries.each_with_index do |e, i|
        marker = i == editor.quickfix.index ? '>' : ' '
        rows << format('%s %3d  %s:%d:%d  %s', marker, i + 1, e.file, e.line, e.col, e.text.to_s[0, 80])
      end
      ['Quickfix', header, *rows]
    end

    def self.format_quickfix_summary(entry)
      "#{entry.file}:#{entry.line}:#{entry.col} #{entry.text.to_s[0, 60]}"
    end

    def self.execute_sort(editor, parsed)
      flags = parsed.arg.to_s
      numeric = flags.include?('n')
      ignorecase = flags.include?('i')
      uniq = flags.include?('u')

      range = parsed.range || :whole
      start_line, end_line = resolve_sub_range(editor, range)
      lines = editor.buffer_of_lines[start_line..end_line].dup

      sort_key = if numeric
                   ->(line) { line.to_s[/-?\d+/].to_i }
                 elsif ignorecase
                   ->(line) { line.to_s.downcase }
                 else
                   ->(line) { line.to_s }
                 end

      sorted = lines.sort_by(&sort_key)
      sorted.reverse! if parsed.bang
      sorted = sorted.uniq if uniq

      editor.replace_line_range(start_line, end_line, sorted)
    end

    def self.execute_autocmd(editor, parsed)
      arg = parsed.arg.to_s.strip

      if parsed.bang
        if arg.empty?
          editor.autocommands.clear_group(editor.autocommands.current_group)
          return
        end

        parts = arg.split(/\s+/, 3)
        events = parts[0].split(',')
        pattern = parts[1]
        events.each do |ev|
          editor.autocommands.remove(event: ev, pattern: pattern)
        end
        return
      end

      if arg.empty?
        editor.show_list(format_autocommands(editor))
        return
      end

      parts = arg.split(/\s+/, 3)
      if parts.size < 3
        editor.status_message = 'E471: Argument required: :autocmd events pattern command'
        return
      end

      events_token, patterns_token, command = parts
      events = events_token.split(',')
      patterns = patterns_token.split(',')
      editor.autocommands.add(events, patterns, command)
    end

    def self.execute_augroup(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty? || arg.casecmp?('END')
        editor.autocommands.current_group = nil
      else
        editor.autocommands.current_group = arg
      end
    end

    def self.format_autocommands(editor)
      header = '   group     event           pattern         command'
      rows = []
      editor.autocommands.each do |e|
        rows << format(
          '   %-9s %-15s %-15s %s',
          (e.group || '').to_s[0, 9],
          e.event.to_s[0, 15],
          e.pattern.to_s[0, 15],
          e.command.to_s,
        )
      end
      ['Autocommands', header, *rows]
    end

    def self.execute_bang(editor, parsed)
      cmd = parsed.arg.to_s
      if cmd.start_with?('!')
        if editor.last_bang_cmd
          cmd = editor.last_bang_cmd + cmd[1..]
        else
          editor.status_message = 'E34: no previous command'
          return
        end
      end
      cmd = expand_filenames(editor, cmd)
      editor.last_bang_cmd = cmd

      result = Rvim::Filter.run(cmd, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
      if result.success?
        lines = result.stdout.chomp("\n").split("\n", -1)
        lines = ['(no output)'] if lines.empty? || lines == ['']
        editor.show_list(lines)
      else
        editor.status_message = filter_error_status(result)
      end
    end

    def self.execute_filter(editor, parsed)
      start_line, end_line = resolve_sub_range(editor, parsed.range)
      lines = editor.buffer_of_lines[start_line..end_line]
      cmd = expand_filenames(editor, parsed.arg.to_s)
      result = Rvim::Filter.filter_lines(cmd, lines, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
      unless result.success?
        editor.status_message = filter_error_status(result)
        return
      end

      editor.replace_line_range(start_line, end_line, Rvim::Filter.output_lines(result))
    end

    def self.execute_read(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E32: No file name'
        return
      end

      if arg.start_with?('!')
        cmd = arg.sub(/\A!\s*/, '')
        result = Rvim::Filter.run(cmd, shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
        unless result.success?
          editor.status_message = filter_error_status(result)
          return
        end

        out_lines = result.stdout.chomp("\n").split("\n", -1)
        editor.insert_lines_after(editor.line_index, out_lines)
      else
        unless File.exist?(arg)
          editor.status_message = "E484: Can't open file #{arg}"
          return
        end

        out_lines = File.readlines(arg, chomp: true)
        editor.insert_lines_after(editor.line_index, out_lines)
      end
    end

    def self.filter_error_status(result)
      msg = result.stderr.lines.first&.chomp
      msg = "exit #{result.status.exitstatus}" if msg.nil? || msg.empty?
      "E: filter: #{msg[0, 60]}"
    end

    def self.execute_fold(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.create_fold_at_cursor(1)
        return
      end

      a, b = arg.split(/[,\s]+/, 2).map { |t| t.to_i }
      if a && b && a >= 1 && b >= 1
        editor.create_fold_over(a - 1, b - 1)
      else
        editor.status_message = 'E471: Argument required: :fold N,M'
      end
    end

    LET_RE = /\A(?<name>\w+)\s*=\s*(?<value>.*)\z/.freeze

    def self.execute_let(editor, parsed)
      arg = parsed.arg.to_s.strip
      m = LET_RE.match(arg)
      unless m
        editor.status_message = 'E121: Undefined variable: usage :let name = value'
        return
      end

      raw = m[:value].strip
      value = if raw.start_with?("'") && raw.end_with?("'") && raw.length >= 2
                raw[1..-2]
              elsif raw.start_with?('"') && raw.end_with?('"') && raw.length >= 2
                raw[1..-2]
              else
                raw
              end
      editor.let_vars[m[:name]] = value
    end

    def self.execute_mapclear(editor, parsed)
      modes = Rvim::Keymap.modes_for(parsed.verb, bang: parsed.bang)
      editor.keymap.clear(modes)
    end

    ABBREV_MODES = {
      abbrev: %i[insert cmdline],
      iabbrev: %i[insert],
      cabbrev: %i[cmdline],
      noreabbrev: %i[insert cmdline],
      inoreabbrev: %i[insert],
      cnoreabbrev: %i[cmdline],
      unabbrev: %i[insert cmdline],
      iunabbrev: %i[insert],
      cunabbrev: %i[cmdline],
      abclear: %i[insert cmdline],
      iabclear: %i[insert],
      cabclear: %i[cmdline],
    }.freeze

    def self.execute_abbrev(editor, parsed)
      arg = parsed.arg.to_s.strip
      modes = ABBREV_MODES[parsed.verb] || %i[insert cmdline]

      if arg.empty?
        editor.show_list(format_abbreviations(editor, modes))
        return
      end

      lhs, rhs = arg.split(/\s+/, 2)
      if rhs.nil? || rhs.empty?
        editor.show_list(format_abbreviations(editor, modes, lhs_filter: lhs))
        return
      end

      recursive = !%i[noreabbrev inoreabbrev cnoreabbrev].include?(parsed.verb)
      rhs = Rvim::Keymap.expand(rhs.gsub("\x16", ''))
      editor.abbreviations.add(modes, lhs, rhs, recursive: recursive)
    end

    def self.execute_unabbrev(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E474: Argument required'
        return
      end

      modes = ABBREV_MODES[parsed.verb] || %i[insert cmdline]
      editor.abbreviations.remove(modes, arg)
    end

    def self.execute_abclear(editor, parsed)
      modes = ABBREV_MODES[parsed.verb] || %i[insert cmdline]
      editor.abbreviations.clear(modes)
    end

    def self.execute_runtime(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E471: Argument required'
        return
      end

      bang = parsed.bang
      pattern = arg
      paths = runtime_paths(editor).flat_map do |dir|
        Dir.glob(File.expand_path(File.join(dir, pattern)))
      end.uniq

      if paths.empty?
        editor.status_message = "E484: Can't find file in 'runtimepath': #{pattern}"
        return
      end

      if bang
        paths.each { |p| editor.source(p) }
      else
        editor.source(paths.first)
      end
    end

    def self.execute_packadd(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E471: Argument required'
        return
      end

      bang = parsed.bang
      home = File.expand_path('~/.vim')
      candidates = []
      candidates += Dir.glob(File.join(home, 'pack', '*', 'start', arg))
      candidates += Dir.glob(File.join(home, 'pack', '*', 'opt', arg))

      if candidates.empty?
        editor.status_message = "E919: Directory not found in 'packpath': #{arg}"
        return
      end

      pkg_dir = candidates.first
      # Append to runtimepath if not already present.
      rtp = editor.settings.get(:runtimepath).to_s
      unless rtp.split(',').include?(pkg_dir)
        editor.settings.set(:runtimepath, rtp.empty? ? pkg_dir : "#{rtp},#{pkg_dir}")
      end

      # Source plugin/*.vim files unless !bang (which loads structure only).
      return if bang

      Dir.glob(File.join(pkg_dir, 'plugin', '*.vim')).sort.each { |p| editor.source(p) }
    end

    def self.runtime_paths(editor)
      rtp = editor.settings.get(:runtimepath).to_s
      rtp.split(',').map { |p| File.expand_path(p.strip) }.reject(&:empty?)
    end

    def self.execute_execute(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E471: Argument required'
        return
      end

      # Strip a single pair of surrounding quotes; vim's :execute concatenates
      # quoted strings. For v1 we accept a single-quoted form.
      cmd = if (arg.start_with?("'") && arg.end_with?("'") && arg.length >= 2) ||
               (arg.start_with?('"') && arg.end_with?('"') && arg.length >= 2)
              arg[1..-2]
            else
              arg
            end

      cmd = cmd.start_with?(':') ? cmd : ":#{cmd}"
      sub = parse(cmd)
      execute(editor, sub) if sub
    end

    def self.execute_silent(editor, parsed)
      arg = parsed.arg.to_s.strip
      return if arg.empty?

      cmd = arg.start_with?(':') ? arg : ":#{arg}"
      sub = parse(cmd)
      execute(editor, sub) if sub
      # Suppress whatever status_message the inner command set.
      editor.status_message = nil
    end

    # :normal[!] {commands} — feed {commands} as if typed in normal mode.
    # Telescope's previewer drives the preview buffer with `:norm! gg`
    # and `:norm! zz` (to scroll-top / center) after refreshing content.
    # We don't implement remap-aware vs no-remap distinctly (the `!`):
    # the editor's update path already routes through mappings for
    # normal mode, and previewer use cases don't depend on the bang.
    # :g/pat/cmd — mark every line in range that matches (or, with ! / :v,
    # doesn't), then run cmd with the cursor on each marked line that
    # still exists. Lines are tracked by String identity so deletions and
    # insertions made by earlier iterations don't shift later targets.
    def self.execute_global(editor, parsed)
      if editor.instance_variable_get(:@rvim_in_global)
        editor.status_message = 'E147: Cannot do :global recursive'
        return
      end

      pattern = parsed.sub[:pattern].to_s
      pattern = editor.instance_variable_get(:@search_pattern).to_s if pattern.empty?
      if pattern.empty?
        editor.status_message = 'E35: No previous regular expression'
        return
      end
      re = Rvim::Search.compile(pattern, ignorecase: effective_sub_ignorecase(editor, pattern))
      unless re
        editor.status_message = "E383: Invalid search string: #{pattern}"
        return
      end
      editor.instance_variable_set(:@search_pattern, pattern)

      invert = parsed.bang
      start_line, end_line = resolve_sub_range(editor, parsed.range)
      buf_lines = editor.buffer_of_lines
      marked = (start_line..end_line).select { |i| re.match?(buf_lines[i].to_s) != invert }
      if marked.empty?
        editor.status_message = invert ? "Pattern found in every line: #{pattern}" : "E486: Pattern not found: #{pattern}"
        return
      end

      cmd = parsed.arg.to_s
      if cmd.empty? || %w[p print # nu number l list].include?(cmd)
        width = buf_lines.size.to_s.length
        editor.show_list(marked.map { |i| format("%#{width}d %s", i + 1, buf_lines[i]) })
        return
      end

      targets = marked.map { |i| buf_lines[i] }
      buffer = editor.current_buffer
      editor.instance_variable_set(:@rvim_in_global, true)
      hint = 0
      begin
        targets.each do |obj|
          break unless editor.current_buffer.equal?(buffer)

          lines = editor.buffer_of_lines
          # Search forward from the previous hit first (the common case
          # for :g/x/d and :g/x/s//y/), falling back to a full scan.
          idx = (hint...lines.size).find { |i| lines[i].equal?(obj) } ||
                (0...[hint, lines.size].min).find { |i| lines[i].equal?(obj) }
          next unless idx

          hint = idx
          editor.instance_variable_set(:@line_index, idx)
          editor.instance_variable_set(:@byte_pointer, 0)
          execute(editor, parse(cmd))
        end
      ensure
        editor.instance_variable_set(:@rvim_in_global, false)
      end
    end

    def self.execute_normal(editor, parsed)
      keys = parsed.arg.to_s
      return if keys.empty?

      # Make sure we're in normal mode for the duration. Save/restore
      # the editing mode so :normal from insert mode (rare but legal)
      # leaves the user back in insert when done.
      saved_mode = editor.editing_mode_label
      cfg = editor.instance_variable_get(:@config)
      cfg.editing_mode = :vi_command if saved_mode != :vi_command
      begin
        keys.each_char do |ch|
          editor.feed_key(ch)
        end
        editor.feed_key("\e") if editor.editing_mode_label != :vi_command
      ensure
        cfg.editing_mode = saved_mode if saved_mode != :vi_command
      end
    end

    def self.execute_passthrough(editor, parsed)
      arg = parsed.arg.to_s.strip
      return if arg.empty?

      cmd = arg.start_with?(':') ? arg : ":#{arg}"
      sub = parse(cmd)
      execute(editor, sub) if sub
    end

    def self.execute_verbose(editor, parsed)
      arg = parsed.arg.to_s.strip
      return if arg.empty?

      # Optional level prefix: :verbose 9 cmd. Default 1.
      level = 1
      m = arg.match(/\A(\d+)\s+(.*)\z/)
      if m
        level = m[1].to_i
        arg = m[2]
      end
      saved = editor.settings.get(:verbose)
      editor.settings.set(:verbose, level)
      cmd = arg.start_with?(':') ? arg : ":#{arg}"
      sub = parse(cmd)
      execute(editor, sub) if sub
    ensure
      editor.settings.set(:verbose, saved) if saved
    end

    UserCommand = Struct.new(:name, :nargs, :body, :callback, :bang_allowed, :range_allowed, keyword_init: true)

    # :command [-flag=val ...] Name body
    # Tolerates any combination of dashed modifiers (-nargs, -complete,
    # -range, -bang, -bar, -register, -buffer, -addr, -count). We only
    # care about -nargs for argument-count enforcement; the rest get
    # parsed-and-ignored so plugin-supplied commands don't 182.
    USER_COMMAND_RE = /\A(?<flags>(?:-[A-Za-z]+(?:=\S+)?\s+)*)(?<name>[A-Z][A-Za-z0-9_]*)\s+(?<body>.+)\z/m.freeze

    def self.execute_user_command_def(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        rows = ['user commands:'] + editor.user_commands.values.map { |uc| "  #{uc.name}    #{uc.body}" }
        editor.show_list(rows)
        return
      end

      m = USER_COMMAND_RE.match(arg)
      unless m
        editor.status_message = 'E182: Invalid command name'
        return
      end

      name = m[:name]
      if !parsed.bang && editor.user_commands.key?(name)
        editor.status_message = "E174: Command already exists: add ! to replace it: #{name}"
        return
      end

      nargs = m[:flags][/-nargs=(\S+)/, 1] || '0'
      editor.user_commands[name] = UserCommand.new(name: name, nargs: nargs, body: m[:body])
    end

    def self.execute_user_command_del(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E471: Argument required'
        return
      end
      unless editor.user_commands.delete(arg)
        editor.status_message = "E184: No such user-defined command: #{arg}"
      end
    end

    def self.execute_lsp_status(editor)
      rows = ['LSP clients:']
      editor.lsp.each_client do |c|
        rows << "  #{c.name}: #{c.status}"
      end
      rows << '  (none)' if rows.size == 1
      editor.show_list(rows)
    end

    def self.execute_lsp_diagnostics(editor)
      buf = editor.current_buffer
      return unless buf

      # Pull-mode request: ruby-lsp 0.26+ doesn't push diagnostics; the
      # client has to ask. Wait briefly for the response (typically
      # <100ms once the server has analyzed the file).
      if editor.lsp.pull_diagnostics(buf)
        deadline = Time.now + 2.0
        loop do
          editor.lsp.pump
          break if !editor.lsp.diagnostics_for(buf).empty?
          break if Time.now > deadline

          sleep 0.02
        end
      end

      diags = editor.lsp.diagnostics_for(buf)
      if diags.empty?
        editor.status_message = 'LSP: no diagnostics for this buffer'
        return
      end

      rows = ['Diagnostics:']
      diags.each do |d|
        line = d.dig(:range, :start, :line).to_i + 1
        col = d.dig(:range, :start, :character).to_i + 1
        sev = severity_label(d[:severity])
        rows << "  #{line}:#{col} [#{sev}] #{d[:message]}"
      end
      editor.show_list(rows)
    end

    SEVERITY = { 1 => 'ERROR', 2 => 'WARN', 3 => 'INFO', 4 => 'HINT' }.freeze
    def self.severity_label(n)
      SEVERITY[n] || 'NOTE'
    end

    def self.execute_lsp_diagnostic_float(editor)
      return if editor.lsp_show_diagnostic_float

      editor.status_message = 'LSP: no diagnostics at cursor'
    end

    def self.execute_lsp_log(editor)
      rows = ['LSP server stderr:']
      editor.lsp.each_client do |c|
        rows << "  -- #{c.name} --"
        lines = c.log_lines
        lines = ['    (no output)'] if lines.empty?
        lines.each { |l| rows << "    #{l}" }
      end
      rows << '  (no clients)' if rows.size == 1
      editor.show_list(rows)
    end

    def self.execute_lsp_hover(editor)
      return if editor.lsp_show_hover

      editor.status_message = 'LSP: hover unavailable for this buffer'
    end

    def self.execute_lsp_signature_help(editor)
      return if editor.lsp_show_signature_help

      editor.status_message = 'LSP: signature help unavailable for this buffer'
    end

    def self.execute_lsp_definition(editor)
      return if editor.lsp_jump_to_definition

      editor.status_message = 'LSP: definition unavailable for this buffer'
    end

    def self.execute_lsp_type_definition(editor)
      return if editor.lsp_jump_to_type_definition

      editor.status_message = 'LSP: type definition unavailable for this buffer'
    end

    def self.execute_lsp_implementation(editor)
      return if editor.lsp_jump_to_implementation

      editor.status_message = 'LSP: implementation unavailable for this buffer'
    end

    def self.execute_lsp_fold(editor)
      return if editor.lsp_apply_folding_ranges

      editor.status_message = 'LSP: folding unavailable for this buffer'
    end

    def self.execute_lsp_incoming_calls(editor)
      return if editor.lsp_show_incoming_calls

      editor.status_message = 'LSP: call hierarchy unavailable for this buffer'
    end

    def self.execute_lsp_outgoing_calls(editor)
      return if editor.lsp_show_outgoing_calls

      editor.status_message = 'LSP: call hierarchy unavailable for this buffer'
    end

    def self.execute_lsp_selection_expand(editor)
      return if editor.lsp_selection_expand

      editor.status_message = 'LSP: selection range unavailable for this buffer'
    end

    def self.execute_lsp_selection_shrink(editor)
      return if editor.lsp_selection_shrink

      editor.status_message = 'LSP: selection range unavailable for this buffer'
    end

    def self.execute_lsp_watch(editor)
      return if editor.lsp_open_watch_buffer

      editor.status_message = 'LSP: watch buffer unavailable (no LSP running)'
    end

    def self.execute_lsp_document_links(editor)
      return if editor.lsp_show_document_links

      editor.status_message = 'LSP: document links unavailable for this buffer'
    end

    def self.execute_lsp_goto_link(editor)
      return if editor.lsp_goto_document_link_at_cursor

      editor.status_message = 'LSP: document links unavailable for this buffer'
    end

    def self.execute_lsp_workspace_folders(editor)
      folders = editor.lsp.respond_to?(:workspace_folders) ? editor.lsp.workspace_folders : []
      if folders.empty?
        editor.status_message = 'LSP: no workspace folders'
        return
      end
      rows = ['LSP workspace folders:']
      folders.each_with_index do |f, i|
        rows << "  #{i + 1}. #{f[:name]} (#{f[:uri]})"
      end
      editor.show_list(rows)
    end

    def self.execute_lsp_add_workspace_folder(editor, parsed)
      path = parsed.arg.to_s.strip
      if path.empty?
        editor.status_message = 'LSP: usage :LspAddWorkspaceFolder <path>'
        return
      end
      abs = File.expand_path(path)
      n = editor.lsp.add_workspace_folder("file://#{abs}", File.basename(abs))
      editor.status_message = if n.zero?
                                'LSP: no running server to notify (folder may already be tracked)'
                              else
                                "LSP: added workspace folder #{abs} (#{n} server#{'s' unless n == 1})"
                              end
    end

    def self.execute_lsp_remove_workspace_folder(editor, parsed)
      path = parsed.arg.to_s.strip
      if path.empty?
        editor.status_message = 'LSP: usage :LspRemoveWorkspaceFolder <path>'
        return
      end
      abs = File.expand_path(path)
      n = editor.lsp.remove_workspace_folder("file://#{abs}")
      editor.status_message = if n.zero?
                                'LSP: workspace folder not tracked'
                              else
                                "LSP: removed workspace folder #{abs} (#{n} server#{'s' unless n == 1})"
                              end
    end

    # `:LspCodeLens`        — list the buffer's lenses in the quickfix.
    # `:LspCodeLens <N>`    — execute the Nth (1-based) cached lens.
    def self.execute_lsp_code_lens(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        return if editor.lsp_show_code_lenses

        editor.status_message = 'LSP: code lens unavailable for this buffer'
        return
      end

      n = arg.to_i
      if n < 1
        editor.status_message = 'LSP: usage :LspCodeLens [N]'
        return
      end
      unless editor.lsp_execute_code_lens(n)
        editor.status_message = "LSP: no cached lens #{n} (run :LspCodeLens first)"
      end
    end

    def self.execute_lsp_references(editor)
      return if editor.lsp_find_references

      editor.status_message = 'LSP: references unavailable for this buffer'
    end

    def self.execute_lsp_format(editor)
      return if editor.lsp_format_buffer

      editor.status_message = 'LSP: format unavailable for this buffer'
    end

    def self.execute_lsp_symbols(editor)
      return if editor.lsp_show_document_symbols

      editor.status_message = 'LSP: symbols unavailable for this buffer'
    end

    # `:LspWorkspaceSymbols <query>` — ruby-lsp (and most servers)
    # returns [] for an empty query rather than dumping the whole
    # index, so require an arg with a usage hint.
    def self.execute_lsp_workspace_symbols(editor, parsed)
      query = parsed.arg.to_s.strip
      if query.empty?
        editor.status_message = 'LSP: usage :LspWorkspaceSymbols <query>'
        return
      end
      return if editor.lsp_show_workspace_symbols(query)

      editor.status_message = 'LSP: workspace symbols unavailable for this buffer'
    end

    def self.execute_lsp_rename(editor, parsed)
      new_name = parsed.arg.to_s.strip
      if new_name.empty?
        editor.status_message = 'LSP: usage :LspRename <newname>'
        return
      end
      return if editor.lsp_rename_symbol(new_name)

      editor.status_message = 'LSP: rename unavailable for this buffer'
    end

    # `:LspCodeAction`        — list available actions, cache them
    # `:LspCodeAction <N>`    — apply the Nth (1-based) cached action
    def self.execute_lsp_code_action(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        return if editor.lsp_show_code_actions

        editor.status_message = 'LSP: code actions unavailable for this buffer'
        return
      end
      n = arg.to_i
      if n <= 0
        editor.status_message = 'LSP: usage :LspCodeAction [N]'
        return
      end
      return if editor.lsp_apply_code_action(n)

      editor.status_message = "LSP: no cached code action ##{n} (run :LspCodeAction first)"
    end

    def self.execute_help(editor, parsed)
      topic = parsed.arg.to_s.strip
      editor.open_help_buffer(topic.empty? ? nil : topic)
    end

    def self.execute_earlier(editor, parsed)
      count, unit = parse_undo_arg(parsed.arg)
      if unit == :count
        count.times { editor.send(:undo, nil) }
      elsif unit == :seconds
        editor.travel_undo_seconds(-count)
      end
    end

    def self.execute_later(editor, parsed)
      count, unit = parse_undo_arg(parsed.arg)
      if unit == :count
        count.times { editor.send(:redo, nil) }
      elsif unit == :seconds
        editor.travel_undo_seconds(count)
      end
    end

    def self.parse_undo_arg(arg)
      a = arg.to_s.strip
      return [1, :count] if a.empty?

      m = a.match(/\A(\d+)([smhd])?\z/)
      return [1, :count] unless m

      n = m[1].to_i
      case m[2]
      when nil then [n, :count]
      when 's' then [n, :seconds]
      when 'm' then [n * 60, :seconds]
      when 'h' then [n * 3600, :seconds]
      when 'd' then [n * 86_400, :seconds]
      end
    end

    def self.execute_terminal(editor, parsed)
      cmd = parsed.arg.to_s.strip
      cmd = editor.settings.get(:shell).to_s if cmd.empty?
      cmd = '/bin/sh' if cmd.empty?

      result = Rvim::Filter.run(
        cmd,
        shell: editor.settings.get(:shell).to_s,
        shellcmdflag: editor.settings.get(:shellcmdflag).to_s,
      )

      output = result.stdout.to_s
      output += result.stderr.to_s if result.stderr && !result.stderr.empty?
      lines = output.lines.map { |l| l.chomp }
      lines = [''] if lines.empty?

      editor.open_terminal_buffer("term://#{cmd}", lines, status: result.status.exitstatus)
    end

    def self.execute_mksession(editor, parsed)
      arg = parsed.arg.to_s.strip
      target = arg.empty? ? 'Session.vim' : arg
      target = File.expand_path(target)

      if File.exist?(target) && !parsed.bang
        editor.status_message = "E189: \"#{File.basename(target)}\" exists (add ! to override)"
        return
      end

      lines = build_session_script(editor)
      File.write(target, lines.join("\n") + "\n")
      editor.status_message = "Session written to #{target}"
    rescue => e
      editor.status_message = "E: mksession: #{e.message}"
    end

    def self.build_session_script(editor)
      out = []
      out << '" rvim session script — re-source with :source <file>'
      out << "cd #{Dir.pwd}"

      # Buffers — :badd adds them without switching.
      editor.buffers.each_value do |buf|
        next unless buf.filepath

        out << "badd #{buf.filepath}"
      end

      # Current file gets focused via :edit.
      if editor.filepath
        out << "edit #{editor.filepath}"
      end

      out
    end

    def self.format_undo_list(editor)
      rows = ['number changes  when']
      stamps = editor.undo_timestamps || []
      hist = editor.instance_variable_get(:@undo_redo_history) || []
      hist.each_with_index do |_, i|
        when_ago = stamps[i] ? "#{(Time.now - stamps[i]).to_i}s ago" : '?'
        marker = i == editor.instance_variable_get(:@undo_redo_index) ? '>' : ' '
        rows << format(' %s%5d %7d  %s', marker, i, i, when_ago)
      end
      rows
    end

    def self.execute_user_command(editor, uc, parsed)
      args = parsed.arg.to_s
      if uc.callback
        fargs = args.split(/\s+/).reject(&:empty?)
        line1, line2 = parsed.range ? resolve_sub_range(editor, parsed.range).map { |i| i + 1 } : [0, 0]
        opts = {
          'name'  => uc.name,
          'args'  => args,
          'fargs' => fargs,
          'bang'  => parsed.bang ? true : false,
          'line1' => line1,
          'line2' => line2,
          'range' => parsed.range ? 2 : 0,
          'count' => -1,
          'mods'  => '',
          'smods' => {},
        }
        uc.callback.call(opts)
        return
      end

      body = uc.body.to_s.gsub('<args>', args).gsub('<bang>', parsed.bang ? '!' : '')
      cmd = body.start_with?(':') ? body : ":#{body}"
      sub = parse(cmd)
      execute(editor, sub) if sub
    end

    def self.execute_redir(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg == 'END' || arg.upcase == 'END'
        editor.close_redir
        return
      end

      m = arg.match(/\A(>>?)\s*(.+)\z/)
      if m
        path = File.expand_path(m[2].strip)
        mode = m[1] == '>>' ? 'a' : 'w'
        editor.open_redir_file(path, mode)
        return
      end

      m = arg.match(/\A@([A-Za-z*"+])\z/)
      if m
        editor.open_redir_register(m[1])
        return
      end

      editor.status_message = 'E474: Invalid argument: usage: :redir > file'
    end

    ABBREV_MODE_TAGS = { insert: 'i', cmdline: 'c' }.freeze

    def self.format_abbreviations(editor, modes, lhs_filter: nil)
      header = '   mode  lhs                rhs'
      rows = []
      modes.each do |mode|
        editor.abbreviations.each(mode) do |lhs, entry|
          next if lhs_filter && lhs != lhs_filter

          tag = ABBREV_MODE_TAGS[mode] || ' '
          marker = entry.recursive ? ' ' : '*'
          rows << format('   %s%s    %-18s %s', tag, marker, lhs, Rvim::Keymap.render(entry.rhs))
        end
      end
      [header] + rows
    end

    # :[range]w[rite][!] [file]   :w >> file   :[range]w !cmd
    # Returns true when the write happened.
    def self.execute_write(editor, parsed)
      arg = parsed.arg.to_s.strip
      lines = editor.buffer_of_lines
      lines = lines[Range.new(*resolve_sub_range(editor, parsed.range))] if parsed.range

      if arg.start_with?('!')
        cmd = arg[1..].strip
        result = Rvim::Filter.run(cmd, input: lines.map { |l| "#{l}\n" }.join,
                                       shell: editor.settings.get(:shell), shellcmdflag: editor.settings.get(:shellcmdflag))
        output = (result.stdout.to_s + result.stderr.to_s).split("\n")
        editor.show_list(output) unless output.empty?
        return result.status.success?
      end

      append = false
      if arg.start_with?('>>')
        append = true
        arg = arg[2..].strip
      end
      target = arg.empty? ? editor.filepath : File.expand_path(arg)
      if target.nil?
        editor.status_message = 'E32: No file name'
        return false
      end

      own_file = editor.filepath && File.expand_path(editor.filepath) == File.expand_path(target)
      if append
        editor.write_to(target, lines: lines, append: true)
        editor.status_message = "\"#{arg.empty? ? editor.filepath : arg}\" #{lines.size}L appended"
        return true
      end

      if own_file && !parsed.bang && editor.current_buffer&.file_changed_externally?
        # Something else (git, another editor, a formatter) rewrote the
        # file since we read it; writing now would silently discard it.
        editor.status_message = "W12: \"#{editor.filepath}\" has changed since reading it (add ! to overwrite, :e! to reload)"
        return false
      end

      if own_file && !parsed.range
        editor.save
      elsif editor.filepath.nil? && !parsed.range
        # Writing an unnamed buffer gives it that name, like vim.
        editor.save(arg)
      else
        if File.exist?(target) && !parsed.bang && !own_file
          editor.status_message = 'E13: File exists (add ! to override)'
          return false
        end
        editor.write_to(target, lines: lines)
      end
      shown = arg.empty? ? editor.filepath : arg
      editor.status_message = "\"#{shown}\" #{lines.size}L, #{lines.sum { |l| l.bytesize + 1 }}B written"
      true
    rescue SystemCallError, IOError => e
      editor.status_message = "E212: Can't open file for writing: #{e.message}"
      false
    end

    # :sav[eas][!] {file} — write to {file} and make it the buffer's file.
    def self.execute_saveas(editor, parsed)
      arg = parsed.arg.to_s.strip
      if arg.empty?
        editor.status_message = 'E471: Argument required'
        return
      end
      if File.exist?(arg) && !parsed.bang
        editor.status_message = 'E13: File exists (add ! to override)'
        return
      end
      editor.save(arg)
      editor.status_message = "\"#{arg}\" #{editor.buffer_of_lines.size}L written"
    rescue SystemCallError, IOError => e
      editor.status_message = "E212: Can't open file for writing: #{e.message}"
    end

    def self.execute_buffer_edge(editor, parsed)
      order = editor.buffer_order
      return if order.empty?

      if editor.modified && !parsed.bang && !editor.settings.get(:hidden) && !editor.settings.get(:autowrite)
        editor.status_message = 'E37: No write since last change (add ! to override)'
        return
      end
      editor.autowrite_if_modified
      id = parsed.verb == :bfirst ? order.first : order.last
      editor.swap_to_buffer(editor.buffers[id]) unless editor.current_buffer&.id == id
      editor.instance_variable_get(:@config).editing_mode = :vi_command
    end

    # :[range]ma[rk] {a-zA-Z'} / :[range]k{a-zA-Z'}
    def self.execute_mark(editor, parsed)
      name = parsed.arg.to_s.strip
      unless name.length == 1
        editor.status_message = name.empty? ? 'E471: Argument required' : 'E488: Trailing characters'
        return
      end
      line = parsed.range ? resolve_sub_range(editor, parsed.range).last : editor.line_index
      case name
      when /\A[a-z]\z/
        editor.instance_variable_get(:@marks).set(name, line, 0)
      when /\A[A-Z]\z/
        editor.instance_variable_get(:@global_marks).set(name, editor.current_buffer&.id, line, 0)
      when "'", '`'
        saved = editor.line_index
        editor.instance_variable_set(:@line_index, line)
        editor.push_jump
        editor.instance_variable_set(:@line_index, saved)
      else
        editor.status_message = 'E191: Argument must be a letter or forward/backward quote'
      end
    end

    # :delm[arks] {marks}  (a b, a-d, A)   :delm[arks]!  (all a-z)
    def self.execute_delmarks(editor, parsed)
      local = editor.instance_variable_get(:@marks)
      global = editor.instance_variable_get(:@global_marks)
      if parsed.bang
        ('a'..'z').each { |c| local.delete(c) }
        return
      end
      spec = parsed.arg.to_s.delete(' ')
      if spec.empty?
        editor.status_message = 'E471: Argument required'
        return
      end
      names = []
      spec.scan(/([a-zA-Z0-9])-([a-zA-Z0-9])|(.)/) do |from, to, single|
        if from
          unless (from =~ /[a-z]/ && to =~ /[a-z]/) || (from =~ /[A-Z]/ && to =~ /[A-Z]/) || (from =~ /\d/ && to =~ /\d/)
            editor.status_message = "E475: Invalid argument: #{from}-#{to}"
            return
          end
          names.concat((from..to).to_a)
        else
          names << single
        end
      end
      names.each do |n|
        if n.match?(/\A[a-z]\z/) then local.delete(n)
        elsif n.match?(/\A[A-Z0-9]\z/) then global.delete(n)
        end
      end
    end

    # :[range]> [count] / :[range]< [count] (repeat the char for more levels)
    def self.execute_shift(editor, parsed)
      first, last = parsed.range ? resolve_sub_range(editor, parsed.range) : [editor.line_index] * 2
      count = parsed.arg.to_s
      unless count.empty?
        first = last
        last = [first + count.to_i - 1, editor.buffer_of_lines.size - 1].min
      end
      Rvim::Operations.shift_range(editor, first, last, parsed.sub[:levels])
      editor.move_cursor_to(last, editor.buffer_of_lines[last][/\A[ \t]*/].bytesize)
      editor.modified = true
    end

    def self.execute_quit(editor, parsed)
      if editor.windows.size > 1
        editor.close_current_window
        return
      end

      # Last window in the current tab. If more tabs exist, close the tab.
      if editor.tabs.size > 1
        editor.tab_close
        return
      end

      if any_modified?(editor) && !parsed.bang
        if editor.settings.get(:confirm)
          confirm_destructive_quit(editor)
        else
          editor.status_message = 'E37: No write since last change (add ! to override)'
        end
      else
        editor.quit!
      end
    end

    def self.execute_quit_all(editor, parsed)
      if any_modified?(editor) && !parsed.bang
        if editor.settings.get(:confirm)
          confirm_destructive_quit(editor)
        else
          editor.status_message = 'E37: No write since last change (add ! to override)'
        end
      else
        editor.quit!
      end
    end

    def self.confirm_destructive_quit(editor)
      editor.confirm_prompt('Save changes before closing?', %w[y n c]) do |choice|
        case choice
        when 'y'
          save_all_modified(editor)
          editor.quit! unless any_modified?(editor)
        when 'n'
          editor.quit!
        when 'c'
          editor.status_message = 'Cancelled'
        end
      end
    end

    def self.save_all_modified(editor)
      editor.send(:save_current_buffer) if editor.current_buffer
      editor.buffers.values.each do |b|
        next unless b.modified
        next unless b.filepath

        previous = editor.current_buffer
        editor.swap_to_buffer(b)
        editor.save
        editor.swap_to_buffer(previous) if previous && previous != b
      end
    end

    KIND_TAGS = { char: 'c', line: 'l', block: 'b' }.freeze

    def self.format_registers(editor, filter: nil)
      header = 'type  name  content'
      table = editor.instance_variable_get(:@registers).instance_variable_get(:@table) || {}
      rows = []
      # Order: " (unnamed), "0-"9 (numbered), "a-"z (named)
      ordered_keys = ['"', *('0'..'9'), *('a'..'z')].select { |k| table[k] }
      ordered_keys = ordered_keys & filter if filter && !filter.empty?
      ordered_keys.each do |name|
        entry = table[name]
        next unless entry

        kind = KIND_TAGS[entry.kind] || '?'
        text = entry.text.is_a?(Array) ? entry.text.join("\\n") : entry.text.to_s
        preview = text.gsub("\n", '\\n')[0, 60]
        rows << format('   %s   "%s   %s', kind, name, preview)
      end
      # Add "% if filepath set and not filtered out
      if editor.filepath && (filter.nil? || filter.empty? || filter.include?('%'))
        rows << format('   c   "%%   %s', editor.filepath[0, 60])
      end
      [header, *rows]
    end

    def self.format_jumps(editor)
      header = ' jump line  col  text'
      jumps = editor.jump_list || []
      idx = editor.jump_index || 0
      rows = jumps.each_with_index.map do |(line, col), i|
        marker = (i == idx) ? '>' : ' '
        text = (editor.buffer_of_lines[line] || '').lstrip[0, 60]
        format('%s %4d  %4d  %4d  %s', marker, jumps.size - i, line + 1, col, text)
      end
      [header, *rows]
    end

    def self.format_marks(editor)
      header = 'mark  line  col  file/text'
      rows = []
      # Local marks (a-z) — fetch from current buffer
      local = editor.instance_variable_get(:@marks).instance_variable_get(:@table)
      local.sort.each do |name, (line, col)|
        text = editor.buffer_of_lines[line].to_s.lstrip[0, 60]
        rows << format(' %s   %4d  %4d  %s', name, line + 1, col, text)
      end
      # Global marks (A-Z)
      global = editor.instance_variable_get(:@global_marks).instance_variable_get(:@table)
      global.sort.each do |name, (buf_id, line, col)|
        buf = editor.buffers[buf_id]
        info = buf ? buf.display_name : "(buffer #{buf_id})"
        rows << format(' %s   %4d  %4d  %s', name, line + 1, col, info)
      end
      [header, *rows]
    end

    def self.execute_tabmove(editor, parsed)
      arg = parsed.arg.to_s.strip
      return if editor.tabs.size <= 1

      src = editor.current_tab_index
      dst = if arg.empty?
              editor.tabs.size - 1
            elsif arg.start_with?('+', '-')
              src + arg.to_i
            else
              arg.to_i
            end
      editor.tab_move(dst)
    end

    def self.execute_resize(editor, parsed, vertical: false)
      arg = parsed.arg.to_s.strip
      return if arg.empty?

      axis = vertical ? :width : :height
      if arg.start_with?('+', '-')
        editor.resize_current(axis, arg.to_i)
      else
        editor.resize_to(axis, arg.to_i)
      end
    end

    def self.format_history(editor)
      header = '      #  cmd'
      hist = editor.ex_history
      rows = hist.each_with_index.map do |line, i|
        format('%7d  %s', i + 1, line)
      end
      ['Command Line History', header, *rows]
    end

    def self.format_buffers(editor)
      header = '  N  flags  Name'
      rows = editor.buffer_order.map do |id|
        b = editor.buffers[id]
        cur = (id == editor.current_buffer&.id) ? '%' : ' '
        mod = b.modified ? '+' : ' '
        format('%s %2d  %s     %s', cur, id, mod, b.display_name)
      end
      [header, *rows]
    end

    def self.execute_set(editor, parsed, local: false)
      messages = []
      target_buffer = local ? editor.current_buffer : nil
      Array(parsed.set_options).each do |name, value|
        if editor.settings.known?(name)
          editor.settings.set(name, value, buffer: target_buffer)
          normalized = editor.settings.normalize(name)
          if normalized == :foldmethod
            editor.rebuild_folds_for_method
          elsif normalized == :foldlevel
            editor.apply_fold_level
          end
        else
          messages << "E518: Unknown option: #{name}"
        end
      end
      editor.status_message = messages.join('; ') unless messages.empty?
    end

    def self.any_modified?(editor)
      editor.send(:save_current_buffer) if editor.current_buffer
      return true if editor.modified

      editor.buffers.values.any?(&:modified)
    end

    def self.compile_sub_pattern(str, ignorecase: false)
      Regexp.new(str, ignorecase ? Regexp::IGNORECASE : 0)
    rescue RegexpError
      nil
    end

    def self.effective_sub_ignorecase(editor, pattern_str)
      Rvim::Search.effective_ignorecase(
        pattern_str,
        ignorecase: editor.settings.get(:ignorecase),
        smartcase: editor.settings.get(:smartcase),
      )
    end

    def self.resolve_sub_range(editor, range)
      last = editor.buffer_of_lines.size - 1
      case range
      when :current
        [editor.line_index, editor.line_index]
      when :whole
        [0, last]
      when :visual
        last_visual = editor.instance_variable_get(:@last_visual)
        if last_visual
          al = last_visual[:anchor][0]
          el = last_visual[:last_end][0]
          [[al, el].min, [al, el].max].map { |v| v.clamp(0, last) }
        else
          [editor.line_index, editor.line_index]
        end
      when Array
        a, b = range
        [(a - 1).clamp(0, last), (b - 1).clamp(0, last)].minmax # vim swaps a backwards range
      when Rvim::ExRange
        range.resolve(editor)
      else
        [editor.line_index, editor.line_index]
      end
    end
  end
end
