# frozen_string_literal: true

require 'reline'
require 'fileutils'

module Rvim
  class Editor < Reline::LineEditor
    attr_reader :filepath, :visual_mode, :visual_anchor, :prompt_mode, :prompt_buffer
    attr_accessor :modified
    attr_reader :status_message, :messages

    MESSAGES_MAX = 200

    def status_message=(msg)
      @status_message = msg
      return if msg.nil? || msg.to_s.empty?

      @messages ||= []
      @messages << msg.to_s
      @messages.shift while @messages.size > MESSAGES_MAX
      @redir_sink&.<<(msg.to_s)
    end

    def initialize(config)
      super
      @config.editing_mode = :vi_command
      multiline_on
      # Never terminate the multiline buffer — Enter always inserts a newline.
      self.confirm_multiline_termination_proc = ->(_buffer) { false }
      @filepath = nil
      @modified = false
      @quit = false
      @prompt_mode = nil
      @prompt_buffer = +''
      @status_message = nil
      @messages = []
      @redir_sink = nil
      @visual_mode = nil
      @visual_anchor = nil
      @last_visual = nil
      @rvim_text_object_pending = nil
      @rvim_visual_textobj_pending = nil
      @rvim_visual_g_pending = false
      @search_pattern = nil
      @search_direction = :forward
      @search_matches = []
      @change_keys = []
      @last_change_keys = []
      @replaying = false
      @macros = {}
      @recording_macro = nil
      @macro_keys = []
      @last_macro_register = nil
      @registers = Rvim::Registers.new
      @pending_register = nil
      @last_register_op = nil
      @marks = Rvim::Marks.new
      @global_marks = Rvim::GlobalMarks.new
      @last_change_pos = nil
      @last_insert_pos = nil
      # Vim's "curswant": the column the user *wants* to be in for
      # vertical motions, infinite after `$`. j/k preserve it across
      # short-line clamps so `abcd` ↓ `ef` ↑ returns to `d`, not `b`.
      # It holds only as long as the cursor and its line are as the last
      # vertical motion left them, see wanted_column.
      @want_column = nil
      @want_line = nil
      @last_vertical_pos = nil
      @last_yank_range = nil
      @jump_list = []
      @jump_index = 0
      @buffers = {}
      @buffer_order = []
      @next_buffer_id = 1
      @current_buffer = nil
      @windows = []
      @floating_windows = [] # detached, user-positioned floats
      @namespaces = {} # name -> id  (vim.api.nvim_create_namespace)
      @next_namespace_id = 0
      @hl_groups = Rvim::HighlightGroups.new
      @current_window = nil
      @split_orientation = nil
      @tabs = []
      @current_tab_index = 0
      @settings = Rvim::Settings.new
      @settings.editor = self
      @ex_history = []
      @history_cursor = nil
      @history_pending = nil
      @keymap = Rvim::Keymap.new
      @abbreviations = Rvim::Abbreviations.new
      @user_commands = {}
      @block_insert_state = nil
      @map_pending_keys = +''
      @map_recursion_depth = 0
      @map_noremap_active = false
      @let_vars = {}
      @folds = Rvim::Folds.new
      @completion_active = false
      @completion_candidates = []
      @completion_index = 0
      @completion_base = +''
      @completion_base_byte = 0
      @completion_line_index = 0
      @completion_popup = nil
      @completion_items_by_label = {} # label -> CompletionItem hash from LSP
      @completion_detail_popup = nil  # side popup showing resolved docs
      @completion_resolve_pending_for = nil # label currently being resolved
      @hover_popup = nil
      @signature_popup = nil
      @diagnostic_popup = nil
      @selection_range_state = nil
      @last_code_lenses = nil
      @async_commands = [] # [{job: AsyncCommand, buffer: Buffer, label: String}]
      @lsp_watch_buffers = [] # [{buffer:, last_index: Integer}]
      @jobs = Rvim::JobRegistry.new(self)
      @fs_events = Rvim::FsEventRegistry.new(self)
      @last_code_actions = nil
      @cmdline_popup = nil
      @cmdline_completion_context = nil
      @digraph_pending = false
      @digraph_chars = +''
      @completion_chain_pending = false
      @tag_stack = []
      @tag_matches = []
      @tag_match_index = 0
      @last_bang_cmd = nil
      @arg_list = []
      @arg_index = 0
      @alternate_filepath = nil
      @rvim_pending_format_op = false
      @rvim_pending_filter_op = false
      @rvim_pending_equal_op = false
      @rvim_pending_op = nil # :delete / :change / :yank
      @rvim_pending_op_count = 1
      @confirm_question = nil
      @confirm_options = nil
      @confirm_callback = nil
      @autocommands = Rvim::Autocommands.new
      @quickfix = Rvim::Quickfix.new
      install_key_bindings
    end

    attr_reader :autocommands, :quickfix

    attr_reader :folds

    attr_reader :let_vars

    def mapleader
      @let_vars['mapleader'] || '\\'
    end

    EX_HISTORY_MAX = 100

    attr_reader :ex_history

    attr_reader :keymap

    attr_reader :abbreviations

    attr_reader :user_commands

    attr_reader :block_insert_state

    def lua
      @lua ||= Rvim::Lua::Runtime.new(self)
    end

    def lsp
      @lsp ||= Rvim::Lsp::Manager.new(self)
    end

    def cwd
      Dir.pwd
    end

    # Single pump tick: fire any scheduler timers whose deadline has
    # arrived, then drain uv-spawn pipes once. Returns the number of
    # timers that fired this tick. Called by drain_lua_until_idle
    # (render loop) and from inside vim.wait.
    def pump_lua_loop
      sched = @lua_scheduler
      n = sched&.pump || 0
      # uv-spawn drain: pulls stdout/stderr lines from any libuv-style
      # spawned process and dispatches them to the registered pipe
      # callbacks. Telescope/plenary's async finders only produce
      # output after this fires.
      drainer = @lua_uv_drainer
      drainer.call if drainer
      n
    end

    # Render-loop hook: tick the Lua loop until quiescent OR a budget
    # is exhausted. Each tick delivers one chunk to telescope's
    # LinesPipe (per its read_stop/read_start cycle), so a single
    # render iteration needs many ticks to populate a results buffer.
    # Budget caps prevent a chatty process from pinning the render
    # loop and starving keyboard input.
    LUA_PUMP_MAX_ITERS = 256
    LUA_PUMP_MAX_MS    = 50
    def drain_lua_until_idle
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + (LUA_PUMP_MAX_MS / 1000.0)
      LUA_PUMP_MAX_ITERS.times do
        before_pending = lua_uv_total_pending
        timers_fired = pump_lua_loop
        after_pending = lua_uv_total_pending
        # Idle: no timers fired this tick AND nothing was delivered
        # AND no chunks are queued waiting for a reader. Stop.
        break if timers_fired.zero? && before_pending == after_pending && after_pending.zero?
        break if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
      end
      surface_captured_lua_print
    end

    # When a Lua callback scheduled via vim.schedule prints something,
    # the :lua_chunk command handler has already returned by the time
    # the print fires — its captured-print buffer never gets drained.
    # Surface anything that accumulates between render ticks: single
    # line goes to status_message, multi-line opens the listing
    # overlay just like a sync print would.
    private def surface_captured_lua_print
      runtime = @lua
      return unless runtime && runtime.respond_to?(:captured_print)

      captured = runtime.captured_print
      return if captured.nil? || captured.empty?

      runtime.captured_print = nil
      lines = captured.flat_map { |chunk| chunk.to_s.split("\n", -1) }
      lines.pop while lines.last == ''
      if lines.size > 1
        show_list(lines)
      elsif lines.size == 1
        @status_message = lines.first
      end
    end

    # True while any libuv-spawned process is still alive or has
    # pending chunks to deliver. Used to shorten the render loop's
    # input-poll timeout so async finders keep producing output
    # without the user having to mash keys.
    def lua_loop_busy?
      jobs  = @lua_uv_jobs
      pipes = @lua_uv_pipes
      return false unless jobs && pipes

      jobs.any? { |_, entry| !entry[:exited] } ||
        pipes.any? { |_, p| !p[:pending].empty? }
    end

    private def lua_uv_total_pending
      pipes = @lua_uv_pipes
      return 0 unless pipes

      pipes.values.sum { |p| p[:pending].size }
    end

    # Re-sync Lua's package.path with the current &runtimepath. Called by
    # Settings#set when the user (or a plugin) mutates :runtimepath.
    def lua_loader_refresh
      return unless @lua && @lua.available? && @lua.state

      Rvim::Lua::Loader.refresh(@lua.state, self)
    end

    attr_reader :settings

    attr_reader :search_pattern, :search_direction, :search_matches

    private def install_key_bindings
      @config.add_default_key_binding_by_keymap(:vi_command, [?g.ord], :rvim_g_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?$.ord], :rvim_end_of_line)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x20], :rvim_char_right)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x08], :rvim_char_left)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x7F], :rvim_char_left)
      @config.add_default_key_binding_by_keymap(:vi_command, [?o.ord], :rvim_open_below)
      @config.add_default_key_binding_by_keymap(:vi_command, [?O.ord], :rvim_open_above)
      @config.add_default_key_binding_by_keymap(:vi_command, [?Z.ord], :rvim_z_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?:.ord], :rvim_enter_command_mode)
      @config.add_default_key_binding_by_keymap(:vi_command, [?/.ord], :rvim_enter_search_forward)
      @config.add_default_key_binding_by_keymap(:vi_command, [??.ord], :rvim_enter_search_backward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?n.ord], :rvim_search_next)
      @config.add_default_key_binding_by_keymap(:vi_command, [?N.ord], :rvim_search_prev)
      @config.add_default_key_binding_by_keymap(:vi_command, [?*.ord], :rvim_search_word_forward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?#.ord], :rvim_search_word_backward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?u.ord], :undo)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x12], :redo) # Ctrl-R
      @config.add_default_key_binding_by_keymap(:vi_command, [?p.ord], :rvim_paste_after)
      @config.add_default_key_binding_by_keymap(:vi_command, [?P.ord], :rvim_paste_before)
      @config.add_default_key_binding_by_keymap(:vi_command, [?H.ord], :rvim_window_top)
      @config.add_default_key_binding_by_keymap(:vi_command, [?M.ord], :rvim_window_middle)
      @config.add_default_key_binding_by_keymap(:vi_command, [?L.ord], :rvim_window_bottom)

      # Arrow keys in insert mode: move the cursor without leaving
      # insert (vim/NeoVim default). Without these bindings the Esc
      # in `\e[A` would exit insert mode and `[A` would dangle in
      # command mode doing nothing. Same bindings on vi_command for
      # users who reach for arrows there.
      arrow_keys = {
        [0x1b, 0x5b, 0x41] => :rvim_arrow_up,
        [0x1b, 0x5b, 0x42] => :rvim_arrow_down,
        [0x1b, 0x5b, 0x43] => :rvim_arrow_right,
        [0x1b, 0x5b, 0x44] => :rvim_arrow_left,
        "\e[H".bytes => :ed_move_to_beg,
        "\e[F".bytes => :rvim_end_of_line,
        "\e[5~".bytes => :rvim_page_up,
        "\e[6~".bytes => :rvim_page_down,
      }
      arrow_keys.each do |bytes, sym|
        @config.add_default_key_binding_by_keymap(:vi_insert, bytes, sym)
        @config.add_default_key_binding_by_keymap(:vi_command, bytes, sym)
      end
      @config.add_default_key_binding_by_keymap(:vi_insert, "\e[3~".bytes, :key_delete)
      @config.add_default_key_binding_by_keymap(:vi_command, "\e[3~".bytes, :rvim_delete_char)
      @config.add_default_key_binding_by_keymap(:vi_command, [?v.ord], :rvim_visual_char)
      @config.add_default_key_binding_by_keymap(:vi_command, [?V.ord], :rvim_visual_line)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x16], :rvim_visual_block) # Ctrl-V
      @config.add_default_key_binding_by_keymap(:vi_command, [?>.ord], :rvim_shift_right_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?<.ord], :rvim_shift_left_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?..ord], :rvim_dot)
      @config.add_default_key_binding_by_keymap(:vi_command, [?q.ord], :rvim_q_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?@.ord], :rvim_at_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?".ord], :rvim_register_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?m.ord], :rvim_mark_prefix)
      @config.add_default_key_binding_by_keymap(:vi_command, [?'.ord], :rvim_mark_jump_line)
      @config.add_default_key_binding_by_keymap(:vi_command, [?`.ord], :rvim_mark_jump_exact)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x0F], :rvim_jump_back)    # Ctrl-O
      @config.add_default_key_binding_by_keymap(:vi_command, [0x09], :rvim_jump_forward) # Ctrl-I (Tab)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x17], :rvim_window_prefix) # Ctrl-W
      @config.add_default_key_binding_by_keymap(:vi_command, [0x06], :rvim_page_down)     # Ctrl-F
      @config.add_default_key_binding_by_keymap(:vi_command, [0x02], :rvim_page_up)       # Ctrl-B
      @config.add_default_key_binding_by_keymap(:vi_command, [0x01], :rvim_increment)     # Ctrl-A
      @config.add_default_key_binding_by_keymap(:vi_command, [0x18], :rvim_decrement)     # Ctrl-X
      @config.add_default_key_binding_by_keymap(:vi_command, [?z.ord], :rvim_fold_prefix)
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x0E], :rvim_complete_next) # Ctrl-N
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x10], :rvim_complete_prev) # Ctrl-P
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x0B], :rvim_digraph_start) # Ctrl-K
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x09], :rvim_insert_tab)    # Tab
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x12], :rvim_insert_register) # Ctrl-R
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x18], :rvim_completion_chain) # Ctrl-X
      @config.add_default_key_binding_by_keymap(:vi_insert, [0x0D], :rvim_insert_newline)   # Enter
      @config.add_default_key_binding_by_keymap(:vi_command, [?%.ord], :rvim_match_motion)
      @config.add_default_key_binding_by_keymap(:vi_command, [?G.ord], :rvim_goto_last_line)
      @config.add_default_key_binding_by_keymap(:vi_command, [?[.ord], :rvim_bracket_left)
      @config.add_default_key_binding_by_keymap(:vi_command, [?].ord], :rvim_bracket_right)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x1D], :rvim_tag_jump)   # Ctrl-]
      @config.add_default_key_binding_by_keymap(:vi_command, [0x14], :rvim_tag_pop)    # Ctrl-T
      @config.add_default_key_binding_by_keymap(:vi_command, [?!.ord], :rvim_filter_operator)
      @config.add_default_key_binding_by_keymap(:vi_command, [?K.ord], :rvim_keyword_lookup)
      @config.add_default_key_binding_by_keymap(:vi_command, [?~.ord], :rvim_tilde)
      @config.add_default_key_binding_by_keymap(:vi_command, [?=.ord], :rvim_equal_operator)
      @config.add_default_key_binding_by_keymap(:vi_command, [?(.ord], :rvim_sentence_backward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?).ord], :rvim_sentence_forward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?{.ord], :rvim_paragraph_backward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?}.ord], :rvim_paragraph_forward)
      @config.add_default_key_binding_by_keymap(:vi_command, [?R.ord], :rvim_enter_replace_mode)
      @config.add_default_key_binding_by_keymap(:vi_command, [?r.ord], :rvim_replace_one)
      @config.add_default_key_binding_by_keymap(:vi_command, [?d.ord], :rvim_delete_op)
      @config.add_default_key_binding_by_keymap(:vi_command, [?c.ord], :rvim_change_op)
      @config.add_default_key_binding_by_keymap(:vi_command, [?y.ord], :rvim_yank_op)
      @config.add_default_key_binding_by_keymap(:vi_command, [?;.ord], :rvim_repeat_char_search)
      @config.add_default_key_binding_by_keymap(:vi_command, [?,.ord], :rvim_repeat_char_search_reverse)
      @config.add_default_key_binding_by_keymap(:vi_command, [?_.ord], :rvim_underscore_motion)
      @config.add_default_key_binding_by_keymap(:vi_command, [?+.ord], :rvim_next_line_first_nonblank)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x0D], :rvim_next_line_first_nonblank)
      @config.add_default_key_binding_by_keymap(:vi_command, [?-.ord], :rvim_prev_line_first_nonblank)
      @config.add_default_key_binding_by_keymap(:vi_command, [?Y.ord], :rvim_yank_to_eol)
      @config.add_default_key_binding_by_keymap(:vi_command, [0x1E], :rvim_alternate_file) # Ctrl-^
      @config.add_default_key_binding_by_keymap(:vi_command, [?s.ord], :rvim_substitute_char)
      @config.add_default_key_binding_by_keymap(:vi_command, [?S.ord], :rvim_substitute_line)
      @config.add_default_key_binding_by_keymap(:vi_command, [?x.ord], :rvim_delete_char)
      @config.add_default_key_binding_by_keymap(:vi_command, [?X.ord], :rvim_delete_prev_char)
      @config.add_default_key_binding_by_keymap(:vi_command, [?D.ord], :rvim_delete_to_eol)
      @config.add_default_key_binding_by_keymap(:vi_command, [?C.ord], :rvim_change_to_eol)
    end

    def open(path)
      is_new = path && !@buffers.values.find { |b| b.filepath == path }
      buf = find_or_create_buffer(path)
      swap_to_buffer(buf)
      if is_new
        Rvim::Modeline.apply(self, buf) if path
        load_persistent_undo(path) if path && @settings.get(:undofile)
        @autocommands&.fire(:bufread, path.to_s, self)
        ft = Rvim::Syntax.detect_language(path)
        if ft
          # ftplugin sourcing has to happen AFTER swap_to_buffer so
          # `:setlocal commentstring=...` lands on the right buffer
          # (find_or_create_buffer pre-swap leaves @current_buffer as
          # whatever was current before).
          Rvim::FileType.run(ft, buf, self)
          load_filetype_scripts(ft)
        end
        @autocommands&.fire(:filetype, ft.to_s, self) if ft
        lsp.did_open(buf) if path && @settings.get(:lsp_enabled)
      end
    end

    # :edit on the current file: read it again. The undo history is kept,
    # so the text from before can be brought back.
    def reload_file(discard_changes: false)
      if @modified && !discard_changes
        @status_message = 'E37: No write since last change (add ! to override)'
        return false
      end
      unless File.file?(@filepath)
        @status_message = "E484: Can't open file #{@filepath}"
        return false
      end

      save_current_buffer
      line_count = @buffer_of_lines.size
      @current_buffer.reload(encoding: encoding)
      @buffer_of_lines = @current_buffer.lines
      @line_index = @current_buffer.line_index
      @byte_pointer = Rvim::DisplayMotion.snap_back_to_char_boundary(current_line, @current_buffer.byte_pointer)
      @modified = @current_buffer.modified = false
      # Folds are line ranges, which may not exist any more.
      @folds = @current_buffer.folds = Rvim::Folds.new if line_count != @buffer_of_lines.size
      @autocommands&.fire(:bufread, @filepath.to_s, self)
      true
    end

    private def load_persistent_undo(path)
      data = Rvim::UndoFile.read(path)
      return unless data

      history, index = data
      return if history.nil? || history.empty?

      head_state = history[index] || history.last
      return unless head_state.is_a?(Array) && head_state[0] == @buffer_of_lines

      @undo_redo_history = history
      @undo_redo_index = index
      @current_buffer.undo_redo_history = history
      @current_buffer.undo_redo_index = index
    end

    SOURCE_MAX_DEPTH = 10

    def source(path, depth: 0)
      expanded = File.expand_path(path.to_s)
      unless File.exist?(expanded)
        @status_message = "E484: Can't open file #{path}"
        return false
      end
      if depth > SOURCE_MAX_DEPTH
        @status_message = "E22: Scripts nested too deep"
        return false
      end

      if expanded.end_with?('.lua')
        lua.load_file(expanded)
        return true
      end

      # Join vimscript line-continuation: a line whose first
      # non-whitespace character is `\` is a continuation of the
      # previous logical line. plenary's plugin/plenary.vim uses
      # this pattern liberally.
      logical_lines = []
      File.foreach(expanded) do |raw|
        line = raw.chomp
        if line.lstrip.start_with?('\\') && !logical_lines.empty?
          logical_lines[-1] << ' ' << line.lstrip.sub(/\A\\/, '').lstrip
        else
          logical_lines << line.dup
        end
      end

      logical_lines.each do |line|
        next if line.strip.empty?
        next if line.lstrip.start_with?('"', '#')

        parsed = Rvim::Command.parse(line)
        next unless parsed

        if parsed.verb == :source || parsed.verb == :so
          source(parsed.arg.to_s, depth: depth + 1) unless parsed.arg.to_s.empty?
        else
          Rvim::Command.execute(self, parsed)
        end
      end
      true
    rescue => e
      @status_message = "E: source #{path}: #{e.message}"
      false
    end

    def add_buffer(path)
      find_or_create_buffer(path)
    end

    # Allocate the next buffer id without creating the buffer.
    # vim.api.nvim_create_buf calls this — the buffer object is
    # built on the Lua side, then registered via register_buffer.
    def next_buffer_id_bump!
      id = @next_buffer_id
      @next_buffer_id += 1
      id
    end

    # Insert a freshly-built buffer into the editor's registries.
    # Used by vim.api.nvim_create_buf and any other path that
    # constructs a Buffer outside of swap_to_buffer.
    def register_buffer(buf)
      @buffers[buf.id] = buf
      @buffer_order << buf.id unless @buffer_order.include?(buf.id)
      buf
    end

    def open_terminal_buffer(name, lines, status: 0)
      buf = Rvim::Buffer.new(@next_buffer_id, name, encoding: encoding)
      @next_buffer_id += 1
      buf.lines = lines.map { |l| l.dup.force_encoding(encoding) }
      buf.line_index = 0
      buf.byte_pointer = 0
      buf.modified = false
      @buffers[buf.id] = buf
      @buffer_order << buf.id
      swap_to_buffer(buf)
      @status_message = "[terminal] #{name} exited #{status}"
    end

    private def find_or_create_buffer(path)
      existing = @buffers.values.find { |b| b.filepath == path } if path
      return existing if existing

      buf = Rvim::Buffer.new(@next_buffer_id, path, encoding: encoding)
      @next_buffer_id += 1
      @buffers[buf.id] = buf
      @buffer_order << buf.id

      # ft hooks + ftplugin scripts run in `open` after swap_to_buffer
      # so `:setlocal` lands on the right buffer.
      buf
    end

    class RedirFile
      def initialize(path, mode)
        @file = File.open(path, mode)
      end

      def <<(msg)
        @file.puts(msg)
        @file.flush
      end

      def close
        @file.close
      end
    end

    class RedirRegister
      def initialize(editor, name)
        @editor = editor
        @name = name
        @buf = +''
      end

      def <<(msg)
        @buf << msg.to_s << "\n"
      end

      def close
        @editor.write_register(@buf, :line, register: @name) if @editor.respond_to?(:write_register)
      end
    end

    def open_redir_file(path, mode)
      close_redir
      @redir_sink = RedirFile.new(path, mode)
    rescue => e
      @status_message = "E484: Can't open file #{path}: #{e.message}"
    end

    def open_redir_register(name)
      close_redir
      @redir_sink = RedirRegister.new(self, name)
    end

    def close_redir
      @redir_sink&.close
      @redir_sink = nil
    end

    attr_reader :undo_timestamps

    # An entry of the undo history is a state of the buffer and the cursor,
    # followed by where the cursor was before the change that led to it.
    def push_undo_redo(modified)
      entry = @undo_redo_history[@undo_redo_index]
      before = modified ? @change_cursor || entry&.values_at(2, 1) : entry&.[](3)
      super
      @undo_redo_history[@undo_redo_index][3] = before
      @undo_timestamps ||= []
      if modified
        # Reline replaces history past @undo_redo_index then pushes one.
        # Mirror that for our timestamps array.
        @undo_timestamps = @undo_timestamps[0..(@undo_redo_index - 1)] || []
        @undo_timestamps.push(Time.now)
      else
        # Same-index update — refresh that timestamp.
        @undo_timestamps[@undo_redo_index] = Time.now
      end
    end

    private def undo(_key, arg: 1)
      move_undo_redo(-arg.clamp(1, [@undo_redo_index, 1].max))
    end

    private def redo(_key, arg: 1)
      move_undo_redo(arg.clamp(1, [@undo_redo_history.size - 1 - @undo_redo_index, 1].max))
    end

    private def move_undo_redo(direction)
      from = @undo_redo_index
      super
      return if @undo_redo_index == from

      undone = @undo_redo_index < from
      change = @undo_redo_history[undone ? @undo_redo_index + 1 : @undo_redo_index]
      other = undone ? change : @undo_redo_history[@undo_redo_index - 1]
      move_cursor_to_change(change[3], other.first)
    end

    # After undo and redo: back to where the change was made or, if the
    # cursor was elsewhere, to the first line that changed.
    private def move_cursor_to_change(cursor, other_lines)
      first = 0
      first += 1 while first < @buffer_of_lines.size && @buffer_of_lines[first] == other_lines[first]
      same_below = 0
      room = [@buffer_of_lines.size, other_lines.size].min - first
      same_below += 1 while same_below < room && @buffer_of_lines[-1 - same_below] == other_lines[-1 - same_below]
      after = @buffer_of_lines.size - same_below

      if cursor && cursor[0].between?(first - 1, after) && cursor[0] < @buffer_of_lines.size
        Rvim::Operations.keep_cursor_on_line(self, *cursor)
      else
        move_cursor_to_line(first, current_byte_pointer_cursor)
      end
    end

    def travel_undo_seconds(delta)
      stamps = @undo_timestamps || []
      return if stamps.empty?

      target_time = Time.now + delta
      # Find the nearest history entry whose timestamp is <= target_time when
      # going earlier, or >= target_time when going later. Default to clamping.
      target_index = if delta < 0
                       i = stamps.size - 1
                       i -= 1 while i > 0 && stamps[i] && stamps[i] > target_time
                       i
                     else
                       i = 0
                       i += 1 while i < stamps.size - 1 && stamps[i] && stamps[i] < target_time
                       i
                     end
      diff = target_index - @undo_redo_index
      if diff < 0
        diff.abs.times { send(:undo, nil) }
      elsif diff > 0
        diff.times { send(:redo, nil) }
      end
    end

    HELP_PATH = File.expand_path(File.join(__dir__, 'help', 'help.txt')).freeze

    def open_help_buffer(topic = nil)
      unless File.file?(HELP_PATH)
        @status_message = 'E149: No help available'
        return
      end

      open(HELP_PATH)
      jump_to_help_tag(topic) if topic
    end

    def close_help_buffer
      buf = @buffers.values.find { |b| b.filepath == HELP_PATH }
      return unless buf

      remove_buffer(buf) if respond_to?(:remove_buffer)
    end

    private def jump_to_help_tag(topic)
      tag_pattern = "*#{topic}*"
      lines = @buffer_of_lines || []
      idx = lines.find_index { |line| line.include?(tag_pattern) }
      if idx
        @line_index = idx
        @byte_pointer = (lines[idx] || '').index(tag_pattern) || 0
      else
        @status_message = "E149: Sorry, no help for #{topic}"
      end
    end

    def load_filetype_scripts(ft)
      return unless ft

      ft = ft.to_s
      rtp = @settings.get(:runtimepath).to_s.split(',').map { |p| File.expand_path(p.strip) }.reject(&:empty?)
      return if rtp.empty?

      %w[ftplugin indent syntax].each do |kind|
        rtp.each do |dir|
          path = File.join(dir, kind, "#{ft}.vim")
          source(path) if File.file?(path)
        end
      end
    end

    def swap_to_buffer(buf)
      @alternate_filepath = @filepath if @current_buffer && @filepath != buf.filepath
      save_current_buffer if @current_buffer
      if @settings.get(:autoread) && buf.file_changed_externally? && !buf.modified
        buf.reload(encoding: encoding)
      end
      @current_buffer = buf
      @filepath = buf.filepath
      @buffer_of_lines = buf.lines
      @line_index = buf.line_index
      @byte_pointer = buf.byte_pointer
      @modified = buf.modified
      @marks = buf.marks
      @last_visual = buf.last_visual
      @undo_redo_history = buf.undo_redo_history
      @undo_redo_index = buf.undo_redo_index
      @folds = buf.folds
      ensure_current_window(buf)
      @autocommands&.fire(:bufenter, buf.filepath.to_s, self)
    end

    private def ensure_current_window(buf)
      if @current_window.nil?
        # No window of any kind yet — fall back to a tiled one.
        if @windows.empty?
          win = Rvim::Window.new(buf)
          @windows << win
          @current_window = win
        else
          @current_window = @windows.first
        end
      else
        # Already have a current window (tiled or float); just point
        # it at the new buffer.
        @current_window.buffer = buf
      end
      ensure_current_tab
    end

    private def ensure_current_tab
      return unless @tabs.empty? && @current_window

      tab = Rvim::Tab.new(@current_window)
      tab.windows = @windows
      tab.split_orientation = @split_orientation
      @tabs << tab
      @current_tab_index = 0
    end

    attr_reader :tabs, :current_tab_index

    def current_tab
      @tabs[@current_tab_index]
    end

    def swap_to_tab(idx)
      return if idx < 0 || idx >= @tabs.size || idx == @current_tab_index

      autowrite_if_modified
      save_current_tab_state
      @current_tab_index = idx
      load_current_tab_state
    end

    private def save_current_tab_state
      tab = @tabs[@current_tab_index]
      return unless tab

      tab.windows = @windows
      tab.current_window = @current_window
      tab.split_orientation = @split_orientation
    end

    private def load_current_tab_state
      tab = @tabs[@current_tab_index]
      return unless tab

      @windows = tab.windows
      @current_window = tab.current_window
      @split_orientation = tab.split_orientation
      activate_window(@current_window) if @current_window
    end

    attr_reader :windows, :current_window, :split_orientation, :list_view
    attr_reader :floating_windows

    # vim.api.nvim_open_win equivalent. `buf` is a Rvim::Buffer, `enter`
    # focuses the new float, `config` is a Hash:
    #   { relative: 'editor', row:, col:, width:, height:,
    #     border: :none / :single / :double / :rounded / :solid,
    #     focusable: true, zindex: 50, title:, footer: }
    def open_floating_window(buf, enter: true, config: {})
      win = Rvim::Window.new(buf)
      win.floating = true
      apply_floating_config(win, config)
      @floating_windows << win
      enter_window(win) if enter && win.focusable
      win
    end

    def apply_floating_config(win, config)
      h = config.transform_keys(&:to_s)
      win.relative  = h['relative']  || win.relative
      win.row       = h['row'].to_i       if h.key?('row')
      win.col       = h['col'].to_i       if h.key?('col')
      win.width     = h['width'].to_i     if h.key?('width')
      win.height    = h['height'].to_i    if h.key?('height')
      win.border    = normalize_border(h['border']) if h.key?('border')
      win.focusable = h['focusable'] != false
      win.zindex    = h['zindex'].to_i if h.key?('zindex')
      win.anchor    = h['anchor']    || win.anchor
      win.title     = h['title']     if h.key?('title')
      win.footer    = h['footer']    if h.key?('footer')
      win.hide      = h['hide'] == true if h.key?('hide')
    end

    private def normalize_border(b)
      case b
      when nil, false, 'none', :none then :none
      when true, 'single', :single then :single
      when 'double', :double then :double
      when 'rounded', :rounded then :rounded
      when 'solid', :solid then :solid
      when 'shadow', :shadow then :single # treated as single for V1
      else :single
      end
    end

    # Close a window (regular or floating). For floats this removes
    # them from @floating_windows. If the closed window was focused,
    # refocus the previous current_window (last tiled window).
    def close_floating_window(win)
      return false unless win&.floating?
      return false unless @floating_windows.include?(win)

      @floating_windows.delete(win)
      if @current_window.equal?(win)
        # Prefer the most-recently-active tiled window.
        @current_window = @windows.first if @current_window.equal?(win)
        swap_to_buffer(@current_window.buffer) if @current_window
      end
      true
    end

    attr_reader :namespaces, :hl_groups

    # Allocate (or look up by name) an extmark namespace. Returns
    # the integer id. Matching NeoVim, empty / nil names get a
    # fresh anonymous id each call.
    def create_namespace(name = nil)
      key = name.to_s
      return @namespaces[key] if !key.empty? && @namespaces.key?(key)

      @next_namespace_id += 1
      id = @next_namespace_id
      @namespaces[key] = id unless key.empty?
      id
    end

    # Activate any window (tiled or float). Updates @current_window
    # and swaps cursor/byte state to that window's buffer. The other
    # `focus_window(:l/:h/:k/:j)` takes a direction symbol for window
    # navigation; this one takes the window object directly.
    def enter_window(win)
      return unless win

      save_current_buffer if @current_buffer && !@current_buffer.equal?(win.buffer)
      @current_window = win
      @filepath = win.buffer.filepath if win.buffer.respond_to?(:filepath)
      swap_to_buffer(win.buffer) if win.buffer && !@current_buffer.equal?(win.buffer)
    end

    def show_list(lines)
      @list_view = Rvim::ListView.new(lines.compact)
      @prompt_mode = :listing
    end

    def dismiss_list
      @list_view = nil
      @prompt_mode = nil
    end

    def list_rows
      base = @screen ? @screen.list_overlay_rows : 6
      [base, 4].max
    end

    def split_horizontal(buffer = nil)
      return mixed_split_error if @split_orientation == :vertical && @windows.size > 1

      @split_orientation = :horizontal
      add_split(buffer)
    end

    def split_vertical(buffer = nil)
      return mixed_split_error if @split_orientation == :horizontal && @windows.size > 1

      @split_orientation = :vertical
      add_split(buffer)
    end

    private def add_split(buffer)
      target_buffer = buffer || @current_buffer
      win = Rvim::Window.new(target_buffer)
      win.scroll_top = @current_window&.scroll_top || 0
      idx = @windows.index(@current_window) || (@windows.size - 1)
      # splitright (vertical) / splitbelow (horizontal) put the new window AFTER
      # the current one. The opposite putt puts it BEFORE (default vim behavior).
      after = if @split_orientation == :vertical
                @settings.get(:splitright)
              else
                @settings.get(:splitbelow)
              end
      insert_at = after ? idx + 1 : idx
      @windows.insert(insert_at, win)
      @current_window = win
      equalize_windows if @settings.get(:equalalways)
    end

    private def mixed_split_error
      @status_message = 'E36: Not enough room (mixed splits not supported)'
    end

    private def rvim_window_prefix(key)
      @waiting_proc = lambda do |k, _sym|
        @waiting_proc = nil
        window_command(k.is_a?(Integer) ? k.chr : k.to_s)
      end
    end

    # One CTRL-W command (also reachable as :wincmd {ch}).
    def window_command(ch)
      case ch
      when 's', 'S', "\x13" then split_horizontal
      when 'v', 'V', "\x16" then split_vertical
      when 'n', "\x0E" then new_window(:horizontal)
      when 'h', "\x08" then focus_window(:left)
      when 'j', "\x0A" then focus_window(:down)
      when 'k', "\x0B" then focus_window(:up)
      when 'l', "\x0C" then focus_window(:right)
      when 'w', "\x17" then focus_next_window
      when 'c' then close_current_window
      when 'o', "\x0F" then only_window
      when 'q', "\x11" then Rvim::Command.execute(self, Rvim::Command.parse('quit'))
      when '+' then resize_current(:height, +1)
      when '-' then resize_current(:height, -1)
      when '>' then resize_current(:width, +1)
      when '<' then resize_current(:width, -1)
      when '=' then equalize_windows
      else return false
      end
      true
    end

    # :only / CTRL-W o — close every other window in the tab.
    def only_window
      return if @windows.size < 2

      @windows = [@current_window]
      @split_orientation = nil
    end

    # :new / :vnew / CTRL-W n — split, then edit +path+ (or a fresh
    # [No Name] buffer) in the new window.
    def new_window(orientation, path = nil)
      orientation == :vertical ? split_vertical : split_horizontal
      open(path.nil? || path.empty? ? nil : path)
    end

    def resize_current(axis, delta)
      return if @windows.size < 2

      attr = axis == :height ? :extra_rows : :extra_cols
      cur = @current_window
      idx = @windows.index(cur) || 0
      neighbor = @windows[idx + 1] || @windows[idx - 1]
      return unless neighbor

      cur.send("#{attr}=", cur.send(attr) + delta)
      neighbor.send("#{attr}=", neighbor.send(attr) - delta)
    end

    def equalize_windows
      ead = @settings.get(:eadirection).to_s
      @windows.each do |w|
        case ead
        when 'hor'
          w.extra_rows = 0
        when 'ver'
          w.extra_cols = 0
        else
          w.extra_rows = 0
          w.extra_cols = 0
        end
      end
    end

    def resize_to(axis, target)
      return if @windows.size < 2

      attr = axis == :height ? :extra_rows : :extra_cols
      total = axis == :height ? content_rows_total : @cols_for_resize
      total ||= @windows.sum { |w| axis == :height ? w.height : w.width }
      baseline = total / @windows.size
      delta = target - baseline
      cur = @current_window
      neighbor = @windows[(@windows.index(cur) || 0) + 1] || @windows[(@windows.index(cur) || 0) - 1]
      return unless neighbor

      old_extra = cur.send(attr)
      cur.send("#{attr}=", delta)
      neighbor.send("#{attr}=", neighbor.send(attr) - (delta - old_extra))
    end

    private def content_rows_total
      return nil unless @screen

      @screen.respond_to?(:rows) ? (@screen.rows - 1) : nil
    end

    private def rvim_page_down(key, arg: 1)
      page_jump(+1, arg)
    end

    private def rvim_page_up(key, arg: 1)
      page_jump(-1, arg)
    end

    attr_reader :tag_stack, :tag_matches, :tag_match_index
    attr_accessor :last_bang_cmd, :alternate_filepath
    attr_reader :arg_list
    attr_accessor :arg_index

    private def rvim_tag_jump(key, arg: 1)
      word = word_at_cursor
      return unless word

      tag_jump(word)
    end

    private def rvim_tag_pop(key, arg: 1)
      tag_pop
    end

    def tag_jump(name)
      reload_tags_if_needed
      matches = Rvim::Tags.find(name)
      if matches.empty?
        @status_message = "E426: tag not found: #{name}"
        return
      end

      push_tag_stack(name)
      @tag_matches = matches
      @tag_match_index = 0
      jump_to_tag_entry(matches.first)
    end

    def tag_pop
      if @tag_stack.empty?
        @status_message = 'E555: at bottom of tag stack'
        return
      end

      entry = @tag_stack.pop
      open(entry[:file]) if entry[:file] && entry[:file] != @filepath
      @line_index = entry[:line_index].clamp(0, [@buffer_of_lines.size - 1, 0].max)
      target = @buffer_of_lines[@line_index] || ''
      @byte_pointer = entry[:byte_pointer].clamp(0, target.bytesize)
    end

    def tag_next
      return @status_message = 'E73: no more matches' if @tag_matches.empty?

      @tag_match_index = (@tag_match_index + 1).clamp(0, @tag_matches.size - 1)
      jump_to_tag_entry(@tag_matches[@tag_match_index])
    end

    def tag_prev
      return @status_message = 'E73: no more matches' if @tag_matches.empty?

      @tag_match_index = (@tag_match_index - 1).clamp(0, @tag_matches.size - 1)
      jump_to_tag_entry(@tag_matches[@tag_match_index])
    end

    private def push_tag_stack(name)
      @tag_stack << {
        name: name,
        file: @filepath,
        line_index: @line_index,
        byte_pointer: @byte_pointer,
      }
    end

    private def jump_to_tag_entry(entry)
      open(entry.file) if entry.file && entry.file != @filepath
      target = Rvim::Tags.locate(entry.excmd, @buffer_of_lines)
      if target
        push_jump
        @line_index = target[0].clamp(0, [@buffer_of_lines.size - 1, 0].max)
        line_text = @buffer_of_lines[@line_index] || ''
        @byte_pointer = target[1].clamp(0, line_text.bytesize)
      else
        @status_message = "E433: tag location not found: #{entry.excmd}"
      end
    end

    def set_arg_list(paths)
      @arg_list = Array(paths).map(&:to_s)
      @arg_index = 0
    end

    def add_arg(path)
      @arg_list << path.to_s
    end

    def reload_tags_if_needed
      paths = @settings.get(:tags).to_s.split(',').map(&:strip).reject(&:empty?)
      return if paths == Rvim::Tags.loaded_paths

      Rvim::Tags.load(paths)
    end

    private def rvim_completion_chain(key, arg: 1)
      @completion_chain_pending = true
    end

    private def configured_pum_height
      h = @settings.get(:pumheight).to_i
      h.positive? ? h : Rvim::CompletionPopup::DEFAULT_MAX_HEIGHT
    end

    private def start_completion_with_source(source, delta)
      line = @buffer_of_lines[@line_index] || ''
      case source
      when :filenames
        base = Rvim::Completion.path_base_at(line, @byte_pointer)
        base_byte = Rvim::Completion.path_base_start(line, @byte_pointer)
        candidates = Rvim::Completion.candidates_files(base)
      when :dictionary
        base = Rvim::Completion.base_at(line, @byte_pointer)
        base_byte = Rvim::Completion.base_start(line, @byte_pointer)
        candidates = Rvim::Completion.candidates_dictionary(base)
      when :lines
        base = line.byteslice(0, @byte_pointer) || ''
        base_byte = 0
        candidates = Rvim::Completion.candidates_lines(@buffer_of_lines, base)
      end

      if candidates.empty?
        @status_message = 'Pattern not found'
        return
      end

      @completion_active = true
      @completion_candidates = candidates
      @completion_index = delta < 0 ? candidates.size - 1 : 0
      @completion_base = base
      @completion_base_byte = base_byte
      @completion_line_index = @line_index
      @completion_popup = Rvim::CompletionPopup.new(contents: candidates, pointer: @completion_index, max_height: configured_pum_height)
      replace_completion_with(@completion_candidates[@completion_index])
      update_completion_status
    end

    private def rvim_insert_newline(key, arg: 1)
      cur_line = @buffer_of_lines[@line_index] || ''
      head = cur_line.byteslice(0, @byte_pointer) || +''
      tail = cur_line.byteslice(@byte_pointer, cur_line.bytesize - @byte_pointer) || +''

      indent = auto_indent_of(cur_line)
      if smart_indent?
        indent += smart_indent_step if head.rstrip.end_with?('{')
        indent = indent[0, [indent.length - smart_indent_step.length, 0].max] if tail.lstrip.start_with?('}')
      end
      head = +'' if untouched_auto_indent?

      @buffer_of_lines[@line_index] = String.new(head, encoding: encoding)
      new_line = String.new(indent + tail, encoding: encoding)
      @buffer_of_lines.insert(@line_index + 1, new_line)
      @line_index += 1
      @byte_pointer = indent.bytesize
      remember_auto_indent
      @modified = true
    end

    # As wide as the indent of line, but made of tabs or, with 'expandtab',
    # spaces.
    private def auto_indent_of(line)
      blanks_between(0, Rvim::Selection.width(kept_indent_of(line), tab_columns))
    end

    # The indent that changing a whole line leaves.
    private def kept_indent_of(line)
      return '' if @settings.get(:paste)
      return '' unless @settings.get(:autoindent) || @settings.get(:smartindent)

      line[/\A[ \t]*/].to_s
    end

    private def smart_indent?
      @settings.get(:smartindent) && !@settings.get(:paste)
    end

    private def smart_indent_step
      sw = @settings.get(:shiftwidth).to_i
      ' ' * (sw.positive? ? sw : 2)
    end

    # With 'smartindent', a `}` typed as the first character of a line
    # gets the indent of the line with the matching `{`.
    private def align_closing_brace(key)
      return unless charify(key.char) == '}' && smart_indent? && !@in_pasting

      line = @buffer_of_lines[@line_index] || ''
      return unless line.match?(/\A[ \t]+\}/) && @byte_pointer == line.index('}') + 1

      depth = 1
      (@line_index - 1).downto(0) do |i|
        @buffer_of_lines[i].scan(/[{}]/).reverse_each do |brace|
          depth += brace == '}' ? 1 : -1
          next unless depth.zero?

          indent = auto_indent_of(@buffer_of_lines[i])
          @buffer_of_lines[@line_index] = String.new(indent + line.lstrip, encoding: encoding)
          @byte_pointer = indent.bytesize + 1
          return
        end
      end

      # Without a `{`, one level to the left of an indent that was inserted
      # automatically.
      return unless @auto_indent && @auto_indent[0] == @line_index && line.start_with?("#{@auto_indent[1]}}")

      Rvim::Operations.shift_range(self, @line_index, @line_index, -1)
      @byte_pointer = current_line.index('}') + 1
    end

    # An indent that was inserted automatically goes away again when
    # nothing is typed after it, rather than leaving trailing blanks.
    private def remember_auto_indent
      line = @buffer_of_lines[@line_index]
      @auto_indent = line.match?(/\A[ \t]+\z/) ? [@line_index, line.dup] : nil
    end

    private def untouched_auto_indent?
      !@auto_indent.nil? && @auto_indent == [@line_index, @buffer_of_lines[@line_index]]
    end

    private def drop_untouched_auto_indent
      if untouched_auto_indent?
        @buffer_of_lines[@line_index] = String.new(encoding: encoding)
        @byte_pointer = 0
      end
      @auto_indent = nil
    end

    # With 'expandtab', Tab fills up to the next multiple of 'shiftwidth'
    # in the indent (if 'smarttab'), else of 'softtabstop' or 'tabstop'.
    private def rvim_insert_tab(key, arg: 1)
      return insert_at_cursor("\t") unless @settings.get(:expandtab)

      before = current_line.byteslice(0, @byte_pointer)
      step = soft_tab_width(before) || tab_columns
      insert_at_cursor(' ' * (step - Rvim::Selection.width(before, tab_columns) % step))
    end

    private def soft_tab_width(before)
      shiftwidth = @settings.get(:shiftwidth).to_i
      shiftwidth = tab_columns unless shiftwidth.positive?
      return shiftwidth if @settings.get(:smarttab) && before.match?(/\A[ \t]*\z/)

      softtabstop = @settings.get(:softtabstop).to_i
      softtabstop = shiftwidth if softtabstop.negative?
      softtabstop if softtabstop.positive?
    end

    # Backspace after blanks goes back to the previous such stop. A tab that
    # was typed without 'expandtab' is removed as a whole.
    private def vi_delete_prev_char(key)
      before = current_line.byteslice(0, @byte_pointer)
      step = soft_tab_width(before) if before.match?(/[ \t]\z/)
      return super unless step && (before.end_with?(' ') || @settings.get(:expandtab))

      column = (Rvim::Selection.width(before, tab_columns) - 1) / step * step
      kept = before
      kept = kept[0...-1] while kept.match?(/[ \t]\z/) && Rvim::Selection.width(kept, tab_columns) > column
      kept += ' ' * [column - Rvim::Selection.width(kept, tab_columns), 0].max # out of a tab
      after = current_line.byteslice(@byte_pointer..)
      @buffer_of_lines[@line_index] = String.new(kept + after, encoding: encoding)
      @byte_pointer = kept.bytesize
    end

    # Ctrl-R {register} inserts the register as if it was typed, Ctrl-R
    # Ctrl-O {register} without indenting it. Ctrl-R Ctrl-R is like Ctrl-R.
    private def rvim_insert_register(key)
      literal = false
      choose = lambda do |k, _sym|
        name = charify(k)
        if ["\x12", "\x0F"].include?(name)
          literal = name == "\x0F"
          next
        end

        @waiting_proc = nil
        skip_expression if name == '='
        next unless name.match?(/\A[a-zA-Z0-9"+*%:-]\z/)

        entry = read_register(name == '*' ? '+' : name)
        literal ? insert_register_literally(entry) : type_register(entry) if entry
      end
      @waiting_proc = choose
    end

    # Swallow the expression, so that it doesn't end up in the text.
    private def skip_expression
      @status_message = 'Expression register is not supported'
      @waiting_proc = lambda do |k, _sym|
        @waiting_proc = nil if ["\r", "\n", "\e"].include?(charify(k))
        @status_message = 'Expression register is not supported'
      end
    end

    private def type_register(entry)
      text = register_text(entry)
      text.each_char do |ch|
        if ch == "\n"
          rvim_insert_newline(nil)
        elsif @replace_mode
          replace_overwrite_at_cursor(ch)
        else
          insert_at_cursor(ch)
          align_closing_brace(Reline::Key.new(ch, :ed_insert, false))
        end
      end
    end

    # Lines go above the current one.
    private def insert_register_literally(entry)
      @byte_pointer = 0 if entry.kind == :line
      rows = register_text(entry).split("\n", -1)
      rest = current_line.byteslice(@byte_pointer, current_line.bytesize - @byte_pointer)
      rows[0] = current_line.byteslice(0, @byte_pointer) + rows[0].to_s
      column = rows.last.bytesize
      rows[-1] += rest
      @buffer_of_lines[@line_index, 1] = rows.map { |row| String.new(row, encoding: encoding) }
      move_cursor_to(@line_index + rows.size - 1, column)
      @modified = true
    end

    private def register_text(entry)
      text = ensure_utf8(entry.text.is_a?(Array) ? entry.text.join("\n") : entry.text.to_s)
      entry.kind == :line ? "#{text}\n" : text
    end

    private def rvim_digraph_start(key, arg: 1)
      @digraph_pending = true
      @digraph_chars = +''
    end

    private def capture_digraph_key(key)
      ch = key.char.to_s
      @digraph_chars << ch
      return if @digraph_chars.length < 2

      pair = @digraph_chars[0, 2]
      result = Rvim::Digraphs.lookup(pair)
      @digraph_pending = false
      @digraph_chars = +''
      if result
        insert_at_cursor(result)
      else
        @status_message = "E1050: unknown digraph: #{pair}"
      end
    end

    # Coerce a string to valid UTF-8 so downstream String#split / regex work
    # safely. Pasted content from the system clipboard, file contents loaded
    # with a different external encoding, or yanked binary blobs may all
    # arrive labeled as ASCII-8BIT or with invalid byte sequences.
    private def ensure_utf8(s)
      return s if s.encoding == Encoding::UTF_8 && s.valid_encoding?

      out = s.dup.force_encoding(Encoding::UTF_8)
      out.valid_encoding? ? out : out.scrub('?')
    end

    def insert_at_cursor(s)
      line = @buffer_of_lines[@line_index] || +''
      head = line.byteslice(0, @byte_pointer) || +''
      tail = line.byteslice(@byte_pointer, line.bytesize - @byte_pointer) || +''
      @buffer_of_lines[@line_index] = String.new(head + s + tail, encoding: encoding)
      @byte_pointer += s.bytesize
      @modified = true
    end

    private def rvim_enter_replace_mode(key)
      @replace_mode = true
      @replace_originals = []
      @config.editing_mode = :vi_insert
    end

    # Reline's own x / D / C keep the deleted text to themselves, out of
    # reach of our registers, and it has no X.
    private def rvim_delete_char(key, arg: 1)
      line = @buffer_of_lines[@line_index] || +''
      stop = @byte_pointer
      arg.times do
        break if stop >= line.bytesize

        stop += mbchar_size_forward(line, stop)
      end
      cut_within_line(@byte_pointer, stop)
    end

    private def rvim_delete_prev_char(key, arg: 1)
      return if @visual_mode

      line = @buffer_of_lines[@line_index] || +''
      start = @byte_pointer
      arg.times do
        break unless start.positive?

        start -= [Reline::Unicode.get_prev_mbchar_size(line, start), 1].max
      end
      cut_within_line(start, @byte_pointer)
    end

    # With a count, also deletes the count - 1 lines below.
    private def rvim_delete_to_eol(key, arg: 1)
      if arg > 1
        operate_to_eol(:delete, arg)
      else
        cut_within_line(@byte_pointer, current_line.bytesize)
      end
    end

    private def rvim_change_to_eol(key, arg: 1)
      return operate_to_eol(:change, arg) if arg > 1

      cut_within_line(@byte_pointer, current_line.bytesize)
      @config.editing_mode = :vi_insert
    end

    # Fails on the last line, like `2$`.
    private def operate_to_eol(op, count)
      return if @line_index == @buffer_of_lines.size - 1

      last_line = [@line_index + count - 1, @buffer_of_lines.size - 1].min
      to = [last_line, @buffer_of_lines[last_line].bytesize]
      apply_op_to_range(op, [@line_index, @byte_pointer], to, kind: :char, inclusive: true, single_char_ok: true)
    end

    # Delete bytes start...stop of the current line into the register,
    # leaving the cursor at start.
    private def cut_within_line(start, stop)
      return if start >= stop || !register_writable?

      line = @buffer_of_lines[@line_index]
      text = line.byteslice(start, stop - start)
      write_register(text, :char, register: @pending_register)
      record_deleted_text(text, :char)
      consume_pending_register
      @buffer_of_lines[@line_index] = String.new(
        line.byteslice(0, start) + line.byteslice(stop, line.bytesize - stop),
        encoding: encoding,
      )
      @byte_pointer = start
    end

    # `s` — substitute character: delete N chars under the cursor and enter
    # insert mode. Equivalent to `cl` with a count. The deleted text goes
    # into the unnamed register, matching vim.
    private def rvim_substitute_char(key, arg: 1)
      count = arg
      line = @buffer_of_lines[@line_index] || +''
      pos = @byte_pointer
      # Advance by `count` *characters* (mbchar-aware), not bytes — so `s` on
      # 'あ' deletes the whole 3-byte codepoint, not a single leading byte
      # that would leave invalid UTF-8 behind.
      take = 0
      remaining = count
      while remaining.positive? && (pos + take) < line.bytesize
        size = Reline::Unicode.get_next_mbchar_size(line, pos + take)
        size = 1 if size <= 0
        take += size
        remaining -= 1
      end
      if take.positive? && register_writable?
        deleted = line.byteslice(pos, take)
        write_register(deleted, :char, register: @pending_register) if deleted
        record_deleted_text(deleted, :char) if deleted
        @buffer_of_lines[@line_index] = String.new(
          line.byteslice(0, pos).to_s + line.byteslice(pos + take, line.bytesize - pos - take).to_s,
          encoding: encoding,
        )
        sync_current_buffer_lines
        @modified = true
      end
      @config.editing_mode = :vi_insert
    end

    # `S` — substitute line: same as `cc`.
    private def rvim_substitute_line(key, arg: 1)
      return if arg > 1 && @line_index == @buffer_of_lines.size - 1 # like `2cc`

      change_lines_linewise(arg)
      @modified = true
    end

    private def rvim_alternate_file(key)
      alt = @alternate_filepath
      if alt.nil? || alt.empty?
        @status_message = 'E23: No alternate file'
        return
      end
      buf = @buffers.values.find { |b| b.filepath == alt }
      if buf
        swap_to_buffer(buf)
      else
        # Alternate file isn't in the buffer list — load it.
        open(alt)
      end
    end

    private def rvim_replace_one(key, arg: 1)
      count = arg
      @waiting_proc = lambda do |k, _sym|
        @waiting_proc = nil
        ch = k.is_a?(Integer) ? k.chr : k.to_s
        next if ch.nil? || ch.empty?
        next if ch == "\e" # Esc cancels

        replace_chars_at_cursor(ch, count)
      end
    end

    private def rvim_delete_op(key, arg: 1)
      enter_pending_op(:delete, arg)
    end

    private def rvim_change_op(key, arg: 1)
      enter_pending_op(:change, arg)
    end

    private def rvim_yank_op(key, arg: 1)
      enter_pending_op(:yank, arg)
    end

    private def enter_pending_op(op, count)
      @operator_column = wanted_column
      @rvim_pending_op = op
      @forced_kind = nil
      @rvim_pending_op_count = (count.is_a?(Integer) && count > 0) ? count : 1
    end

    def replace_chars_at_cursor(ch, count)
      line = current_line
      replaced = line.byteslice(@byte_pointer..).to_s.chars.first(count)
      return if replaced.size < count

      @change_ran = true

      stop = @byte_pointer + replaced.sum(&:bytesize)
      if ch == "\r" || ch == "\n" # a single line break for all of them
        head, tail = split_line_at(@line_index, stop)
        @buffer_of_lines[@line_index] = String.new(head.byteslice(0, @byte_pointer), encoding: encoding)
        insert_rows(@line_index + 1, [auto_indent_of(line) + tail])
        @byte_pointer = auto_indent_of(line).bytesize
      else
        @buffer_of_lines[@line_index] =
          String.new(line.byteslice(0, @byte_pointer) + ch * count + line.byteslice(stop..), encoding: encoding)
        @byte_pointer += ch.bytesize * (count - 1)
      end
      @modified = true
    end

    def replace_overwrite_at_cursor(s)
      line = @buffer_of_lines[@line_index] || +''
      pos = @byte_pointer
      if pos >= line.bytesize
        @replace_originals << :extend
        @buffer_of_lines[@line_index] = String.new(line + s, encoding: encoding)
      else
        size = Reline::Unicode.get_next_mbchar_size(line, pos)
        size = 1 if size <= 0
        original = line.byteslice(pos, size)
        @replace_originals << original
        @buffer_of_lines[@line_index] = String.new(line.byteslice(0, pos).to_s + s + line.byteslice(pos + size, line.bytesize - pos - size).to_s, encoding: encoding)
      end
      @byte_pointer += s.bytesize
      @modified = true
    end

    def replace_undo_at_cursor
      return false if @replace_originals.empty?

      original = @replace_originals.pop
      line = @buffer_of_lines[@line_index] || +''
      if original == :extend
        # Char was appended past the original EOL — drop the last byte.
        return false if @byte_pointer <= 0

        size = Reline::Unicode.get_prev_mbchar_size(line, @byte_pointer)
        @buffer_of_lines[@line_index] = String.new(line.byteslice(0, @byte_pointer - size).to_s + line.byteslice(@byte_pointer, line.bytesize - @byte_pointer).to_s, encoding: encoding)
        @byte_pointer -= size
      else
        # Step back over the inserted char and restore the original byte(s).
        return false if @byte_pointer <= 0

        size = Reline::Unicode.get_prev_mbchar_size(line, @byte_pointer)
        before = line.byteslice(0, @byte_pointer - size).to_s
        after = line.byteslice(@byte_pointer, line.bytesize - @byte_pointer).to_s
        @buffer_of_lines[@line_index] = String.new(before + original + after, encoding: encoding)
        @byte_pointer -= size
      end
      true
    end

    private def rvim_complete_next(key, arg: 1)
      step_completion(+1)
    end

    private def rvim_complete_prev(key, arg: 1)
      step_completion(-1)
    end

    private def step_completion(delta)
      if @completion_active
        return if @completion_candidates.empty?

        # After the last candidate comes the text that was typed.
        @completion_index = (@completion_index + delta) % (@completion_candidates.size + 1)
        candidate = @completion_candidates[@completion_index]
        replace_completion_with(candidate || @completion_base)
        @completion_popup&.pointer = candidate && @completion_index
        update_completion_status
        kick_off_completion_detail
      else
        start_completion(delta)
      end
    end

    # `auto_insert: false` opens the popup WITHOUT replacing the
    # typed text with the first candidate. Used by trigger-char
    # auto-fire (after `.`, `:`, `@`, …) where surprise-inserting a
    # method name onto a freshly-typed `.` is jarring; the user still
    # cycles with <C-N>/<C-P> or types to filter.
    private def start_completion(delta, auto_insert: true)
      line = @buffer_of_lines[@line_index] || ''
      base = Rvim::Completion.base_at(line, @byte_pointer)

      keyword = Rvim::Completion.candidates(@buffer_of_lines, base, infercase: @settings.get(:infercase),
                                                                 cursor: [@line_index, @byte_pointer], backward: delta.negative?)
      lsp_cands = collect_lsp_completion_candidates(base)

      # Order: LSP candidates first (when present), then keyword
      # candidates with anything already in the LSP list filtered out.
      # Always offer keyword candidates so the popup has something even
      # when ruby-lsp returns [] for bare-identifier contexts.
      candidates = lsp_cands + (keyword - lsp_cands)
      if candidates.empty?
        @status_message = 'Pattern not found' if auto_insert
        return
      end

      @completion_active = true
      @completion_candidates = candidates
      @completion_index = delta < 0 ? candidates.size - 1 : 0
      @completion_base = base
      @completion_base_byte = Rvim::Completion.base_start(line, @byte_pointer)
      @completion_line_index = @line_index
      @completion_popup = Rvim::CompletionPopup.new(contents: candidates, pointer: @completion_index, max_height: configured_pum_height)
      if auto_insert && !completeopt_flags.include?('noinsert')
        replace_completion_with(@completion_candidates[@completion_index])
      end
      update_completion_status
      kick_off_completion_detail
    end

    # Send completionItem/resolve for whichever candidate is selected.
    # Skipped when there's no LSP item behind the label (keyword-only
    # candidate) or when the server doesn't support resolveProvider.
    # If the item already carries `documentation` we render it
    # immediately; otherwise we wait for the response via
    # pump_completion_detail.
    private def kick_off_completion_detail
      label = @completion_candidates[@completion_index]
      item = @completion_items_by_label[label]
      if item.nil?
        @completion_detail_popup = nil
        @completion_resolve_pending_for = nil
        return
      end

      # If docs are already present (some servers do this on the
      # initial response), render right away.
      if item[:documentation] || item[:detail]
        @completion_detail_popup = build_completion_detail_popup(item)
      else
        @completion_detail_popup = nil
      end

      return unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return unless buf
      return unless lsp.respond_to?(:request_completion_item_resolve)

      sent = lsp.request_completion_item_resolve(buf, item)
      @completion_resolve_pending_for = (sent == true ? label : nil)
    end

    # Render-loop hook. Drains a completionItem/resolve response if
    # one arrived AND the user is still on the same candidate that
    # we asked about. Out-of-band responses (user already moved on)
    # are silently dropped.
    def pump_completion_detail
      return unless @completion_active
      return unless @settings.get(:lsp_enabled)
      return unless lsp.respond_to?(:last_completion_item_resolve_result)

      result = lsp.last_completion_item_resolve_result
      return unless result.is_a?(Hash)

      lsp.clear_completion_item_resolve_result if lsp.respond_to?(:clear_completion_item_resolve_result)
      label = completion_item_text(result)
      return unless label == @completion_resolve_pending_for
      return unless label == @completion_candidates[@completion_index]

      @completion_items_by_label[label] = result
      @completion_detail_popup = build_completion_detail_popup(result)
      @completion_resolve_pending_for = nil
    end

    COMPLETION_DETAIL_MAX_WIDTH  = 60
    COMPLETION_DETAIL_MAX_HEIGHT = 12

    # Compose the side-popup lines from a resolved CompletionItem.
    # First line is `detail` (typically the signature / type), then
    # the rendered documentation. Empty result returns nil so the
    # caller drops the popup.
    private def build_completion_detail_popup(item)
      lines = []
      detail = item[:detail].to_s.strip
      lines << detail unless detail.empty?
      doc = item[:documentation]
      doc_text = case doc
                 when String then doc
                 when Hash then doc[:value].to_s
                 else ''
                 end
      unless doc_text.strip.empty?
        lines << '' unless lines.empty?
        lines.concat(render_markdown_for_popup(doc_text))
      end
      return nil if lines.empty?

      Rvim::CompletionPopup.new(
        contents: lines,
        max_width: COMPLETION_DETAIL_MAX_WIDTH,
        max_height: COMPLETION_DETAIL_MAX_HEIGHT,
      )
    end

    LSP_COMPLETION_TIMEOUT = 1.5

    # Send textDocument/completion at the cursor, wait briefly, return
    # the candidate text strings (insertText preferred, else label),
    # filtered to those starting with `base`. Empty array when LSP is
    # off / no client / no items / timed out.
    private def collect_lsp_completion_candidates(base)
      return [] unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return [] unless buf
      lsp.flush_changes(buf)
      return [] unless lsp.request_completion(buf)

      deadline = Time.now + LSP_COMPLETION_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_completion_result
        break if result
        break unless lsp.pending_for?('textDocument/completion')
        break if Time.now > deadline

        sleep 0.02
      end

      items = extract_completion_items(result)
      # Keep raw CompletionItem objects keyed by their displayed text
      # so we can send completionItem/resolve when the user navigates
      # to them in the popup.
      items.each do |it|
        txt = completion_item_text(it)
        @completion_items_by_label[txt] = it if txt
      end
      texts = items.map { |it| completion_item_text(it) }.compact.uniq
      texts = texts.select { |t| t.start_with?(base) } unless base.empty?
      texts
    end

    # Normalize the raw textDocument/completion result into a flat
    # Array of CompletionItem hashes. Handles CompletionItem[],
    # CompletionList ({ isIncomplete, items }), and null.
    private def extract_completion_items(result)
      case result
      when nil then []
      when Array then result
      when Hash then Array(result[:items])
      else []
      end
    end

    # Text used to display + insert for a CompletionItem. Prefer
    # `insertText` when present, otherwise `label`.
    private def completion_item_text(item)
      txt = item[:insertText] || item[:label]
      txt&.to_s
    end

    private def completeopt_flags
      @settings.get(:completeopt).to_s.split(',').map(&:strip)
    end

    private def replace_completion_with(word)
      line = @buffer_of_lines[@completion_line_index] || ''
      head = line.byteslice(0, @completion_base_byte) || +''
      # Compute current end of the inserted word: head + previously inserted portion.
      # We know the previously inserted span was the most-recent candidate or the
      # original base. byte_pointer should point at end of that span.
      tail = line.byteslice(@byte_pointer, line.bytesize - @byte_pointer) || +''
      new_line = String.new(head + word + tail, encoding: encoding)
      @buffer_of_lines[@completion_line_index] = new_line
      @byte_pointer = (head + word).bytesize
      @modified = true
    end

    private def update_completion_status
      return @status_message = 'Back at original' if @completion_index == @completion_candidates.size

      n = @completion_index + 1
      total = @completion_candidates.size
      @status_message = "match #{n} of #{total}: #{@completion_candidates[@completion_index]}"
    end

    private def cancel_completion
      @completion_active = false
      @completion_candidates = []
      @completion_index = 0
      @completion_base = +''
      @completion_base_byte = 0
      @completion_line_index = 0
      @completion_popup = nil
      @completion_detail_popup = nil
      @completion_items_by_label = {}
      @completion_resolve_pending_for = nil
    end

    attr_reader :completion_popup, :completion_base_byte, :completion_line_index
    attr_reader :completion_detail_popup
    attr_reader :hover_popup, :signature_popup, :diagnostic_popup

    private def completion_key?(key)
      sym = key.method_symbol
      sym == :rvim_complete_next || sym == :rvim_complete_prev
    end

    attr_reader :completion_active, :completion_candidates, :completion_index

    private def rvim_bracket_left(key, arg: 1)
      @waiting_proc = lambda do |k, _sym|
        @waiting_proc = nil
        ch = k.is_a?(Integer) ? k.chr : k.to_s
        case ch
        when 'c' then diff_jump(:prev)
        when 's' then jump_to_misspelling(:prev)
        when 'd' then jump_to_diagnostic(:prev)
        end
      end
    end

    private def rvim_bracket_right(key, arg: 1)
      @waiting_proc = lambda do |k, _sym|
        @waiting_proc = nil
        ch = k.is_a?(Integer) ? k.chr : k.to_s
        case ch
        when 'c' then diff_jump(:next)
        when 's' then jump_to_misspelling(:next)
        when 'd' then jump_to_diagnostic(:next)
        end
      end
    end

    # Jump to the next or previous LSP diagnostic relative to the cursor.
    # Diagnostics are walked in (line, character) order. No-wrap: when
    # there's nothing further in `direction`, surface a status message
    # and leave the cursor where it is. Push the current position onto
    # the jump list so Ctrl-O comes back.
    def jump_to_diagnostic(direction)
      buf = current_buffer
      return unless buf

      diags = lsp.diagnostics_for(buf)
      if diags.empty?
        @status_message = 'LSP: no diagnostics'
        return
      end

      positions = diags.map do |d|
        [d.dig(:range, :start, :line).to_i, d.dig(:range, :start, :character).to_i]
      end.sort

      cur = [@line_index, @byte_pointer]
      target = if direction == :next
                 positions.find { |p| (p <=> cur) > 0 }
               else
                 positions.reverse_each.find { |p| (p <=> cur) < 0 }
               end

      if target.nil?
        @status_message = direction == :next ? 'LSP: no next diagnostic' : 'LSP: no previous diagnostic'
        return
      end

      push_jump
      @line_index = target[0]
      @byte_pointer = target[1]
    end

    def jump_to_misspelling(direction)
      return unless @settings.get(:spell)

      bp = @byte_pointer
      li = @line_index
      lines = @buffer_of_lines
      total = lines.size

      forward = direction == :next
      step = forward ? +1 : -1
      cur_li = li
      cur_bp = bp

      visited = 0
      while visited < total
        line = lines[cur_li] || ''
        positions = scan_word_positions(line)
        positions.sort_by! { |s, _| s }
        positions.reverse! unless forward
        positions.each do |start_byte, end_byte|
          if cur_li == li
            next if forward && start_byte <= bp
            next if !forward && start_byte >= bp
          end

          word = line.byteslice(start_byte, end_byte - start_byte)
          if Rvim::Spell.misspelled?(word)
            push_jump
            @line_index = cur_li
            @byte_pointer = start_byte
            return
          end
        end

        cur_li += step
        break if cur_li.negative? || cur_li >= total

        visited += 1
      end
    end

    private def scan_word_positions(line)
      positions = []
      line.to_s.scan(/[A-Za-z]+/) do |w|
        m = Regexp.last_match
        positions << [m.begin(0), m.end(0)]
      end
      positions
    end

    private def rvim_match_motion(key, arg: 1)
      if (pct = explicit_count(arg))
        # N% — go to N percent of the file (linewise).
        push_jump
        goto_line_first_nonblank(((pct * @buffer_of_lines.size) + 99) / 100 - 1)
        return
      end

      target = Rvim::MatchMotion.match_at(@buffer_of_lines, @line_index, @byte_pointer)
      return unless target

      push_jump
      @line_index, @byte_pointer = target
    end

    # `G` — go to line `arg` (1-based) or to the last line when no
    # count was typed. Reline's default binding for G is its history-
    # line jump (vi_to_history_line → line 0), which is the wrong
    # semantics for an editor: `G` should land on the LAST buffer line
    # and serve as the linewise endpoint for `dG` / `yG` / `cG`.
    #
    # The operator-pending dispatcher passes arg=1 as its default even
    # when the user typed nothing, so distinguish via @vi_arg (set by
    # Reline only when a real count was accumulated).
    private def rvim_goto_last_line(key, arg: nil)
      last = [(@buffer_of_lines.size - 1), 0].max
      explicit_count = @vi_arg if @vi_arg.is_a?(Integer) && @vi_arg > 0
      explicit_count ||= arg if arg.is_a?(Integer) && arg > 1
      target = explicit_count ? (explicit_count - 1).clamp(0, last) : last
      push_jump
      move_cursor_to_line(target, wanted_column)
    end

    private def rvim_sentence_forward(key, arg: 1)
      arg.times do
        target = Rvim::TextMotion.next_sentence(@buffer_of_lines, @line_index, @byte_pointer)
        break unless target

        push_jump
        @line_index, @byte_pointer = target
      end
    end

    private def rvim_sentence_backward(key, arg: 1)
      arg.times do
        target = Rvim::TextMotion.prev_sentence(@buffer_of_lines, @line_index, @byte_pointer)
        break unless target

        push_jump
        @line_index, @byte_pointer = target
      end
    end

    private def rvim_paragraph_forward(key, arg: 1)
      arg.times do
        target_line = Rvim::TextMotion.next_paragraph(@buffer_of_lines, @line_index)
        last = @buffer_of_lines[target_line].to_s
        # No blank line ahead: like vim, stop on the LAST character of
        # the buffer rather than column 0 of the last line.
        target_byte = if Rvim::TextMotion.blank?(last) then 0
                      else last.bytesize - Reline::Unicode.get_prev_mbchar_size(last, last.bytesize)
                      end
        break if [target_line, target_byte] == [@line_index, @byte_pointer]

        push_jump
        @line_index = target_line
        @byte_pointer = target_byte
      end
    end

    private def rvim_paragraph_backward(key, arg: 1)
      arg.times do
        target_line = Rvim::TextMotion.prev_paragraph(@buffer_of_lines, @line_index)
        break if target_line == @line_index

        push_jump
        @line_index = target_line
        @byte_pointer = 0
      end
    end

    private def goto_definition
      # Prefer LSP textDocument/definition when an LSP client is available
      # for this filetype. Falls through to vim's classic in-buffer search
      # when LSP is off / no server / no result.
      return if lsp_jump_to_definition

      word = word_at_cursor
      return unless word

      pattern = Rvim::WordClass.pattern_for(word)
      matches = Rvim::Search.scan(@buffer_of_lines, pattern, ignorecase: false)
      return if matches.empty?

      first = matches.first
      target_line, target_byte = first[0], first[1]
      return if target_line == @line_index && target_byte == @byte_pointer

      push_jump
      @line_index = target_line
      @byte_pointer = target_byte
    end

    # Send textDocument/definition for the cursor's symbol, poll for the
    # response, and jump to the target. Returns true when the LSP path
    # took over (whether it found a target or surfaced "no definition"
    # status), false to let the caller try a fallback.
    LSP_DEFINITION_TIMEOUT = 2.0

    def lsp_jump_to_definition
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      return false unless lsp.request_definition(buf)

      deadline = Time.now + LSP_DEFINITION_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_definition_result
        break if result
        break unless lsp.pending_for?('textDocument/definition')
        break if Time.now > deadline

        sleep 0.02
      end

      location = first_lsp_location(result)
      if location.nil?
        @status_message = 'LSP: no definition found'
        return true
      end

      target_uri = location[:uri] || location[:targetUri]
      target_range = location[:range] || location[:targetRange] || location[:targetSelectionRange]
      return true if target_uri.nil? || target_range.nil?

      target_path = target_uri.sub(/\Afile:\/\//, '')
      target_line = target_range.dig(:start, :line).to_i
      target_char = target_range.dig(:start, :character).to_i

      push_jump
      open(target_path) if target_path != @filepath
      @line_index = target_line
      @byte_pointer = target_char
      true
    end

    LSP_TYPE_DEFINITION_TIMEOUT = 2.0
    LSP_IMPLEMENTATION_TIMEOUT  = 2.0
    LSP_FOLDING_RANGE_TIMEOUT   = 2.0
    LSP_CALL_HIERARCHY_TIMEOUT  = 3.0
    LSP_SELECTION_RANGE_TIMEOUT = 2.0
    LSP_CODE_LENS_TIMEOUT       = 2.0
    LSP_DOCUMENT_LINK_TIMEOUT   = 2.0

    # Fetch textDocument/documentLink results and populate the
    # quickfix — one entry per link with its tooltip (or target) as
    # the text. Caches the raw result on @last_document_links so
    # :LspGotoLink can find the entry covering the cursor.
    def lsp_show_document_links
      links = fetch_document_links
      return false if links == false
      return true if links == :unsupported_msg_set

      if links.empty?
        @status_message = 'LSP: no document links'
        return true
      end

      entries = links.each_with_index.map do |link, i|
        text = link[:tooltip].to_s
        text = link[:target].to_s if text.empty?
        text = 'link' if text.empty?
        line = link.dig(:range, :start, :line).to_i + 1
        col  = link.dig(:range, :start, :character).to_i + 1
        Rvim::Quickfix::Entry.new(file: @filepath.to_s, line: line, col: col,
                                  text: "#{i + 1}. #{text}")
      end
      @quickfix.set(entries)
      show_list(Rvim::Command.format_quickfix(self))
      true
    end

    # Find the document link whose range covers the cursor and open
    # its target. file:// URIs with `#N` fragments open the file and
    # jump to that line. http(s):// targets just show the URL in the
    # status bar (no browser to launch from a terminal editor).
    def lsp_goto_document_link_at_cursor
      links = fetch_document_links
      return false if links == false
      return true if links == :unsupported_msg_set

      hit = links.find { |link| diagnostic_covers?(link, @line_index, @byte_pointer) }
      if hit.nil?
        @status_message = 'LSP: no document link at cursor'
        return true
      end

      open_document_link(hit)
      true
    end

    # Shared body for the two public commands above. Returns:
    # - false when LSP off / no buffer (caller surfaces fallback msg)
    # - :unsupported_msg_set when the server doesn't speak documentLink
    #   (status_message already set; caller short-circuits with true)
    # - Array<DocumentLink> otherwise (possibly empty)
    private def fetch_document_links
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      sent = lsp.request_document_link(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support documentLink'
        return :unsupported_msg_set
      end
      return false unless sent

      result = poll_lsp_result(LSP_DOCUMENT_LINK_TIMEOUT, 'textDocument/documentLink') do
        lsp.last_document_link_result
      end
      result || []
    end

    # Open one DocumentLink's target. For file:// URIs we honor a
    # `#N` line-number fragment (ruby-lsp uses these to point inside
    # gem sources).
    private def open_document_link(link)
      target = link[:target].to_s
      if target.empty?
        @status_message = 'LSP: link has no target'
        return
      end

      if target.start_with?('file://')
        path_with_frag = target.sub(/\Afile:\/\//, '')
        path, frag = path_with_frag.split('#', 2)
        push_jump
        open(path) if path && path != @filepath
        if frag && frag.to_i.positive?
          @line_index = (frag.to_i - 1).clamp(0, [@buffer_of_lines.size - 1, 0].max)
          @byte_pointer = 0
        end
        @status_message = "LSP: opened #{path}#{frag ? ":#{frag}" : ''}"
      else
        # http(s):// — no portable way to open a browser from inside
        # a terminal editor. Show the URL so the user can copy it.
        @status_message = "LSP: link -> #{target}"
      end
    end

    # Send textDocument/codeLens, poll, populate the quickfix with
    # one entry per lens. Each lens's command.title is the entry text;
    # the entry's line/col jumps to the lens's range start. Doesn't
    # try to EXECUTE the lens — ruby-lsp's commands are client-side
    # (rubyLsp.runTest etc.), so a generic workspace/executeCommand
    # would 404. Users read the title and act manually.
    def lsp_show_code_lenses
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      sent = lsp.request_code_lens(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support codeLens'
        return true
      end
      return false unless sent

      result = poll_lsp_result(LSP_CODE_LENS_TIMEOUT, 'textDocument/codeLens') do
        lsp.last_code_lens_result
      end

      lenses = result || []
      if lenses.empty?
        @status_message = 'LSP: no code lenses'
        return true
      end

      kept = lenses.select { |lens| !lens.dig(:command, :title).to_s.empty? }
      if kept.empty?
        @status_message = 'LSP: no code lenses'
        return true
      end

      @last_code_lenses = kept
      entries = kept.each_with_index.map do |lens, i|
        title = lens.dig(:command, :title).to_s
        line = lens.dig(:range, :start, :line).to_i + 1
        col  = lens.dig(:range, :start, :character).to_i + 1
        Rvim::Quickfix::Entry.new(file: @filepath.to_s, line: line, col: col,
                                  text: "#{i + 1}. #{title}")
      end
      @quickfix.set(entries)
      show_list(Rvim::Command.format_quickfix(self))
      true
    end

    # Execute the Nth (1-based) lens from the last :LspCodeLens listing.
    # ruby-lsp's commands (rubyLsp.runTest, ...) are client-side: their
    # third argument is the full shell command to invoke. We shell it
    # out via Rvim::Filter and dump the output into a terminal-style
    # buffer. Spec-compliant server commands go through
    # workspace/executeCommand.
    def lsp_execute_code_lens(index_1_based)
      return false unless @settings.get(:lsp_enabled)
      return false unless @last_code_lenses && !@last_code_lenses.empty?

      idx = index_1_based.to_i - 1
      return false unless idx.between?(0, @last_code_lenses.size - 1)

      lens = @last_code_lenses[idx]
      cmd_name = lens.dig(:command, :command).to_s
      args = lens.dig(:command, :arguments) || []
      title = lens.dig(:command, :title).to_s

      if cmd_name.start_with?('rubyLsp.run')
        shell_cmd = args[2].to_s
        if shell_cmd.empty?
          @status_message = 'LSP: lens has no command to run'
          return true
        end
        run_code_lens_shell_command(shell_cmd)
        @status_message = "LSP: ran '#{title}'"
        return true
      end

      if cmd_name == 'rubyLsp.debugTest'
        @status_message = 'LSP: debug lens not supported'
        return true
      end

      buf = current_buffer
      if buf && !cmd_name.empty?
        lsp.request_execute_command(buf, cmd_name, args)
        @status_message = "LSP: executed '#{title}'"
      else
        @status_message = "LSP: lens '#{title}' has no executable command"
      end
      true
    end

    # Open a terminal-style buffer for the lens output and spawn the
    # shell command asynchronously. Output streams into the buffer as
    # lines arrive (see pump_async_commands) so long test runs don't
    # freeze the editor.
    private def run_code_lens_shell_command(shell_cmd)
      buf = open_async_terminal_buffer(shell_cmd)
      job = Rvim::AsyncCommand.new(shell_cmd,
                                   shell: @settings.get(:shell).to_s,
                                   shellcmdflag: @settings.get(:shellcmdflag).to_s)
      job.start
      @async_commands << { job: job, buffer: buf, label: shell_cmd }
    end

    # Create the terminal buffer pre-filled with a "Running:" header
    # and a blank slot; output appends after these. Cursor starts at
    # the LAST line so tail-mode engages automatically: every batch
    # of output lands at the cursor's line, keeping the view glued
    # to the bottom (until the user scrolls up).
    private def open_async_terminal_buffer(shell_cmd)
      buf = Rvim::Buffer.new(@next_buffer_id, "term://#{shell_cmd}", encoding: encoding)
      @next_buffer_id += 1
      header = "Running: #{shell_cmd}"
      buf.lines = [header.dup.force_encoding(encoding), '']
      buf.line_index = buf.lines.size - 1
      buf.byte_pointer = 0
      buf.modified = false
      @buffers[buf.id] = buf
      @buffer_order << buf.id
      swap_to_buffer(buf)
      buf
    end

    # Open a buffer that tails window/{log,show}Message notifications
    # from every running LSP server. New messages stream in as the
    # server emits them (see pump_lsp_watch_buffers). Returns false
    # when there's no LSP — caller surfaces a status message.
    def lsp_open_watch_buffer
      return false unless @settings.get(:lsp_enabled)

      messages = lsp.window_messages
      lines = ['LSP server log (window/logMessage + window/showMessage):', '']
      lines.concat(messages.map { |m| format_lsp_watch_line(m) })
      buf = open_log_terminal_buffer('term://lsp-watch', lines)
      @lsp_watch_buffers << { buffer: buf, last_index: messages.size }
      true
    end

    # Render-loop hook. Appends any window messages that landed since
    # the last pump to every open :LspWatch buffer; if the user is
    # viewing that buffer, keeps @buffer_of_lines synced so the new
    # lines render on the next tick.
    def pump_lsp_watch_buffers
      return if @lsp_watch_buffers.empty?
      return unless @settings.get(:lsp_enabled)
      return unless lsp.respond_to?(:window_messages)

      messages = lsp.window_messages
      @lsp_watch_buffers.each do |entry|
        next if messages.size <= entry[:last_index]

        fresh_lines = messages[entry[:last_index]..].map { |m| format_lsp_watch_line(m) }
        append_to_streaming_buffer(entry[:buffer], fresh_lines)
        entry[:last_index] = messages.size
      end

      # Drop watch entries whose buffer was closed.
      @lsp_watch_buffers.reject! { |e| @buffers[e[:buffer].id].nil? }
    end

    private def format_lsp_watch_line(m)
      tag = LSP_WATCH_TYPE_TAGS[m[:type]] || 'L'
      kind = m[:kind] == 'showMessage' ? '*' : ' '
      ts = m[:time].strftime('%H:%M:%S')
      "#{ts} [#{tag}]#{kind} (#{m[:source]}) #{m[:message]}"
    end

    LSP_WATCH_TYPE_TAGS = { 1 => 'E', 2 => 'W', 3 => 'I', 4 => 'L' }.freeze

    # Like open_terminal_buffer but doesn't set an exit-status status
    # message (the buffer never "exits"). Cursor starts at the last
    # line so tail-mode engages automatically.
    private def open_log_terminal_buffer(name, lines)
      buf = Rvim::Buffer.new(@next_buffer_id, name, encoding: encoding)
      @next_buffer_id += 1
      buf.lines = lines.map { |l| l.dup.force_encoding(encoding) }
      buf.line_index = [buf.lines.size - 1, 0].max
      buf.byte_pointer = 0
      buf.modified = false
      @buffers[buf.id] = buf
      @buffer_order << buf.id
      swap_to_buffer(buf)
      buf
    end

    # Render-loop hook. Drains each active async command's queue into
    # its target buffer; finalizes (and removes) jobs that have exited.
    # Render-loop hook for the Lua jobstart family. Drains every
    # registered Rvim::Job's output queue and dispatches on_stdout /
    # on_stderr / on_exit callbacks on the MAIN thread.
    def pump_jobs
      @jobs.drain_all
    end

    # Render-loop hook for vim.uv.new_fs_event. Drains every active
    # FsWatcher's event queue and fires libuv-shape callbacks on the
    # main thread.
    def pump_fs_events
      @fs_events.drain_all
    end

    attr_reader :jobs, :fs_events

    def pump_async_commands
      return if @async_commands.empty?

      @async_commands.each do |entry|
        new_lines = entry[:job].drain
        next if new_lines.empty?

        append_to_streaming_buffer(entry[:buffer], new_lines)
      end

      @async_commands.reject! do |entry|
        next false unless entry[:job].done?

        status = entry[:job].exit_status
        footer = "[Exit #{status.inspect}]"
        append_to_streaming_buffer(entry[:buffer], [footer])
        @status_message = "[async] #{entry[:label]} → #{footer}"
        true
      end
    end

    # Append lines to a streaming buffer (async command output or
    # :LspWatch log), keeping the renderer in sync AND auto-scrolling
    # to the bottom in "tail mode" — i.e. when the cursor sits on
    # what was previously the last line. If the user scrolled up to
    # read older content, we leave the cursor alone; pressing `G`
    # re-engages tail-follow on the next batch.
    private def append_to_streaming_buffer(buf, new_lines)
      return if new_lines.empty?

      is_current = @current_buffer&.equal?(buf)
      was_at_bottom = if is_current
                        @line_index >= [buf.lines.size - 1, 0].max
                      else
                        buf.line_index >= [buf.lines.size - 1, 0].max
                      end

      buf.lines.concat(new_lines)
      new_bottom = buf.lines.size - 1

      if was_at_bottom
        if is_current
          @line_index = new_bottom
          @byte_pointer = 0
        else
          buf.line_index = new_bottom
          buf.byte_pointer = 0
        end
      end
      @buffer_of_lines = buf.lines if is_current
    end

    # Expand the visual selection to the next-larger syntactic unit
    # (word → expression → statement → method → class). Caches the
    # server's range hierarchy so subsequent expands are instant; the
    # cache invalidates whenever the user moves the cursor or breaks
    # the selection between calls.
    def lsp_selection_expand
      lsp_selection_step(+1)
    end

    # Shrink the visual selection one level back toward the innermost
    # range. No-op (with status message) once at level 0.
    def lsp_selection_shrink
      lsp_selection_step(-1)
    end

    private def lsp_selection_step(direction)
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf

      # Reuse cache if the current selection is exactly what we set
      # last time — the user has done nothing else since.
      state = @selection_range_state
      if state && selection_matches_state?(state)
        new_level = state[:level] + direction
        if new_level.negative?
          @status_message = 'LSP: at innermost selection'
          return true
        end
        if new_level >= state[:ranges].size
          @status_message = 'LSP: at outermost selection'
          return true
        end
        apply_selection_level(state, new_level)
        return true
      end

      # Fresh request — fetch the hierarchy at cursor.
      lsp.flush_changes(buf)
      sent = lsp.request_selection_range(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support selectionRange'
        return true
      end
      return false unless sent

      result = poll_lsp_result(LSP_SELECTION_RANGE_TIMEOUT, 'textDocument/selectionRange') do
        lsp.last_selection_range_result
      end
      ranges = flatten_selection_range(result)
      if ranges.empty?
        @status_message = 'LSP: no selection range'
        return true
      end

      # First expand goes to level 0 (innermost); first shrink with no
      # state is also a no-op preceded by a fresh fetch — treat it as
      # "show me the innermost".
      state = { ranges: ranges, level: -1, recorded_anchor: nil, recorded_cursor: nil }
      apply_selection_level(state, 0)
      true
    end

    # Walk the LSP SelectionRange hierarchy (linked list via .parent),
    # collect each unique Range as `{start_line, start_char, end_line,
    # end_char}` from innermost to outermost. Consecutive duplicate
    # ranges (servers often emit them) collapse to one entry.
    private def flatten_selection_range(result)
      return [] unless result.is_a?(Array) && result.first

      out = []
      node = result.first
      while node
        r = node[:range]
        rec = {
          start_line: r.dig(:start, :line).to_i,
          start_char: r.dig(:start, :character).to_i,
          end_line:   r.dig(:end,   :line).to_i,
          end_char:   r.dig(:end,   :character).to_i,
        }
        out << rec unless out.last == rec
        node = node[:parent]
      end
      out
    end

    private def selection_matches_state?(state)
      state[:recorded_anchor] && state[:recorded_cursor] &&
        @visual_anchor == state[:recorded_anchor] &&
        [@line_index, @byte_pointer] == state[:recorded_cursor]
    end

    # Set the visual selection to the range at `level`, save state.
    private def apply_selection_level(state, level)
      range = state[:ranges][level]
      sb = lsp_char_pos_to_byte(range[:start_line], range[:start_char])
      eb = lsp_char_pos_to_byte(range[:end_line],   range[:end_char])
      # Visual selection is inclusive on the end; LSP end is exclusive.
      end_byte_inclusive = [eb - 1, 0].max

      @visual_mode = :char
      @visual_anchor = [range[:start_line], sb]
      @line_index    = range[:end_line]
      @byte_pointer  = end_byte_inclusive

      @selection_range_state = state.merge(
        level: level,
        recorded_anchor: @visual_anchor.dup,
        recorded_cursor: [@line_index, @byte_pointer],
      )
    end

    # LSP positions are character indices; rvim's byte_pointer is bytes.
    # For ASCII these are identical; for multibyte we count chars.
    private def lsp_char_pos_to_byte(line_idx, char_idx)
      line = @buffer_of_lines[line_idx] || ''
      return 0 if char_idx <= 0
      return line.bytesize if char_idx >= line.length

      line[0, char_idx].bytesize
    end

    # Show incoming calls to the symbol at the cursor — two-step
    # protocol: prepareCallHierarchy then callHierarchy/incomingCalls.
    # The list of callers populates the quickfix.
    def lsp_show_incoming_calls
      lsp_show_call_hierarchy(direction: :incoming)
    end

    # Show outgoing calls from the symbol at the cursor.
    def lsp_show_outgoing_calls
      lsp_show_call_hierarchy(direction: :outgoing)
    end

    private def lsp_show_call_hierarchy(direction:)
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      sent = lsp.request_prepare_call_hierarchy(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support callHierarchy'
        return true
      end
      return false unless sent

      item = poll_lsp_result(LSP_CALL_HIERARCHY_TIMEOUT, 'textDocument/prepareCallHierarchy') do
        lsp.last_call_hierarchy_prepare_result
      end
      items = item.is_a?(Array) ? item : (item ? [item] : [])
      target = items.first
      if target.nil?
        @status_message = 'LSP: no callable symbol at cursor'
        return true
      end

      if direction == :incoming
        return true unless lsp.request_call_hierarchy_incoming(buf, target)

        calls = poll_lsp_result(LSP_CALL_HIERARCHY_TIMEOUT, 'callHierarchy/incomingCalls') do
          lsp.last_call_hierarchy_incoming_result
        end
      else
        return true unless lsp.request_call_hierarchy_outgoing(buf, target)

        calls = poll_lsp_result(LSP_CALL_HIERARCHY_TIMEOUT, 'callHierarchy/outgoingCalls') do
          lsp.last_call_hierarchy_outgoing_result
        end
      end

      entries = build_call_hierarchy_entries(calls || [], direction)
      label = direction == :incoming ? 'incoming' : 'outgoing'
      if entries.empty?
        @status_message = "LSP: no #{label} calls"
        return true
      end

      @quickfix.set(entries)
      show_list(Rvim::Command.format_quickfix(self))
      true
    end

    # Generic poll loop for an LSP result accessor. Yields each tick
    # and returns the first non-nil value. Used by the two-step
    # call-hierarchy flow so we don't duplicate the loop verbatim.
    private def poll_lsp_result(timeout, method_name)
      deadline = Time.now + timeout
      loop do
        lsp.pump
        result = yield
        return result if result
        return nil unless lsp.pending_for?(method_name)
        return nil if Time.now > deadline

        sleep 0.02
      end
    end

    private def build_call_hierarchy_entries(calls, direction)
      calls.flat_map do |call|
        item = direction == :incoming ? call[:from] : call[:to]
        next [] unless item

        uri = item[:uri].to_s
        path = uri.sub(/\Afile:\/\//, '')
        name = item[:name].to_s
        # `fromRanges` points to the actual call-site lines (incoming)
        # or the call expressions inside `item` (outgoing). One entry
        # per range, falling back to the item's own selectionRange.
        ranges = call[:fromRanges]
        ranges = [item[:selectionRange] || item[:range]] if ranges.nil? || ranges.empty?
        ranges.map do |r|
          line = r.dig(:start, :line).to_i + 1
          col  = r.dig(:start, :character).to_i + 1
          Rvim::Quickfix::Entry.new(file: path, line: line, col: col, text: name)
        end
      end
    end

    # Send textDocument/foldingRange, poll, and rebuild the buffer's
    # fold list from the server's ranges. Replaces any existing folds
    # — the user invoked :LspFold deliberately, so it's a refresh.
    # All folds are created in the OPEN state so the buffer doesn't
    # suddenly collapse; the user can zM / zc to close.
    def lsp_apply_folding_ranges
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      sent = lsp.request_folding_range(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support foldingRange'
        return true
      end
      return false unless sent

      deadline = Time.now + LSP_FOLDING_RANGE_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_folding_range_result
        break if result
        break unless lsp.pending_for?('textDocument/foldingRange')
        break if Time.now > deadline

        sleep 0.02
      end

      ranges = result || []
      if ranges.empty?
        @status_message = 'LSP: no folding ranges'
        return true
      end

      buf.folds.clear
      added = 0
      # Process largest ranges first so containing folds are added
      # before contained ones — Folds#add allows proper containment
      # but rejects partial overlap, and the outer-first order plays
      # well with insertion sort by start_line.
      sorted = ranges
                 .reject { |r| r[:endLine].to_i <= r[:startLine].to_i }
                 .uniq   { |r| [r[:startLine].to_i, r[:endLine].to_i] }
                 .sort_by { |r| -(r[:endLine].to_i - r[:startLine].to_i) }
      sorted.each do |r|
        added += 1 if buf.folds.add(r[:startLine].to_i, r[:endLine].to_i, closed: false)
      end

      # Folds are no use if foldenable is off — the renderer skips
      # them entirely. Flip it on so :LspFold actually shows results;
      # the user can :set nofoldenable to hide them again.
      @settings.set(:foldenable, true) if added > 0

      @status_message = "LSP: applied #{added} fold#{'s' unless added == 1}"
      true
    end

    # Send textDocument/typeDefinition for the cursor, poll, jump.
    # Returns true when the LSP path took over (whether it found a
    # target or surfaced "no type definition" status), false if LSP
    # isn't available for this buffer.
    def lsp_jump_to_type_definition
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      sent = lsp.request_type_definition(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support typeDefinition'
        return true
      end
      return false unless sent

      deadline = Time.now + LSP_TYPE_DEFINITION_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_type_definition_result
        break if result
        break unless lsp.pending_for?('textDocument/typeDefinition')
        break if Time.now > deadline

        sleep 0.02
      end

      jump_to_first_location(result, kind: 'type definition')
    end

    # Send textDocument/implementation for the cursor, poll, jump.
    def lsp_jump_to_implementation
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      sent = lsp.request_implementation(buf)
      if sent == :unsupported
        @status_message = 'LSP: server does not support implementation'
        return true
      end
      return false unless sent

      deadline = Time.now + LSP_IMPLEMENTATION_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_implementation_result
        break if result
        break unless lsp.pending_for?('textDocument/implementation')
        break if Time.now > deadline

        sleep 0.02
      end

      jump_to_first_location(result, kind: 'implementation')
    end

    # Shared tail of definition/typeDefinition/implementation jumps:
    # pulls the first Location out of the response, opens the target
    # file if it's a different one, and moves the cursor. Returns true
    # in all cases — the request path itself succeeded; "no result"
    # surfaces as a status message rather than a fallback.
    private def jump_to_first_location(result, kind:)
      location = first_lsp_location(result)
      if location.nil?
        @status_message = "LSP: no #{kind} found"
        return true
      end

      target_uri = location[:uri] || location[:targetUri]
      target_range = location[:range] || location[:targetRange] || location[:targetSelectionRange]
      return true if target_uri.nil? || target_range.nil?

      target_path = target_uri.sub(/\Afile:\/\//, '')
      target_line = target_range.dig(:start, :line).to_i
      target_char = target_range.dig(:start, :character).to_i

      push_jump
      open(target_path) if target_path != @filepath
      @line_index = target_line
      @byte_pointer = target_char
      true
    end

    private def first_lsp_location(result)
      case result
      when nil then nil
      when Array then result.first
      when Hash then result
      end
    end

    LSP_HOVER_TIMEOUT = 2.0
    HOVER_POPUP_MAX_WIDTH = 80
    HOVER_POPUP_MAX_HEIGHT = 16

    # Send textDocument/hover for the cursor's symbol, poll for the
    # response, and build @hover_popup. Returns true when the LSP path
    # took action (popup shown OR "no info" status), false to let the
    # caller fall back to keywordprg.
    def lsp_show_hover
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      return false unless lsp.request_hover(buf)

      deadline = Time.now + LSP_HOVER_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_hover_result
        break if result
        break unless lsp.pending_for?('textDocument/hover')
        break if Time.now > deadline

        sleep 0.02
      end

      lines = parse_hover_contents(result)
      if lines.empty?
        @status_message = 'LSP: no hover info'
        return true
      end

      @hover_popup = Rvim::CompletionPopup.new(
        contents: lines,
        max_width: HOVER_POPUP_MAX_WIDTH,
        max_height: HOVER_POPUP_MAX_HEIGHT,
      )
      true
    end

    # Normalize LSP hover responses to an Array<String>. Handles:
    # - { contents: { kind:, value: } }     (MarkupContent)
    # - { contents: { language:, value: } } (legacy MarkedString object)
    # - { contents: "..." }                 (legacy MarkedString string)
    # - { contents: [...] }                 (MarkedString[])
    # - nil / empty                          → []
    # Markdown content is run through render_markdown_for_popup so
    # `**bold**`, fenced code blocks, links, and HTML comments don't
    # leak into the popup as raw syntax.
    private def parse_hover_contents(result)
      return [] unless result

      contents = result.is_a?(Hash) ? result[:contents] : nil
      return [] unless contents

      raw = case contents
            when String then contents
            when Hash then (contents[:value] || '').to_s
            when Array
              contents.map do |c|
                case c
                when String then c
                when Hash then (c[:value] || '').to_s
                else ''
                end
              end.join("\n")
            else ''
            end

      markdown = case contents
                 when Hash then contents[:kind] != 'plaintext'
                 else true
                 end
      markdown ? render_markdown_for_popup(raw) : raw.split("\n", -1)
    end

    # Strip markdown syntax so the hover popup reads as prose rather
    # than literal `**bold**` and `` `code` `` markers.
    # - Fenced code blocks (```lang ... ```) keep their content; the
    #   fence delimiter lines are dropped.
    # - HTML comments and bare tags are removed.
    # - Inline emphasis (**, __, *, _, `) markers are stripped, keeping
    #   the inner text.
    # - Links `[text](url)` collapse to `text`.
    # - Heading prefixes (#, ##, …) are dropped.
    # - Runs of 3+ blank lines collapse to a single blank.
    # - Leading / trailing blanks are trimmed.
    def render_markdown_for_popup(text)
      lines = text.to_s.split("\n", -1)

      # Drop HTML comments first — they may span multiple lines and
      # the per-line transforms below would otherwise see partial markers.
      joined = lines.join("\n").gsub(/<!--.*?-->/m, '')
      lines = joined.split("\n", -1)

      out = []
      in_fence = false
      lines.each do |raw|
        if raw.match?(/\A\s*```/)
          in_fence = !in_fence
          next
        end

        line = raw.dup
        unless in_fence
          line.sub!(/\A\s{0,3}#{'\#'}{1,6}\s+/, '') # heading prefix
          line.gsub!(/\[([^\]]*)\]\([^)]*\)/, '\1') # [text](url) -> text
          line.gsub!(/(\*\*|__)([^*_]+)\1/, '\2')  # bold
          line.gsub!(/(?<![*_])[*_]([^*_\n]+)[*_](?![*_])/, '\1') # italic
          line.gsub!(/`([^`]*)`/, '\1')            # inline code
          line.gsub!(/<\/?[A-Za-z][^>]*>/, '')     # bare HTML tags
        end
        out << line
      end

      # Collapse runs of 3+ blank lines down to one, and trim
      # leading/trailing blanks. Keeps the popup tight.
      out = collapse_blank_runs(out)
      out.shift while out.first&.strip&.empty?
      out.pop while out.last&.strip&.empty?
      out
    end

    private def collapse_blank_runs(lines)
      result = []
      blanks = 0
      lines.each do |l|
        if l.strip.empty?
          blanks += 1
          result << '' if blanks == 1
        else
          blanks = 0
          result << l
        end
      end
      result
    end

    def dismiss_hover_popup
      @hover_popup = nil
    end

    # Returns true when the key was a popup-control key (scrolled or
    # explicit dismiss). False means "this key dismisses the popup
    # AND should be processed by the rest of update()" — the caller
    # clears @hover_popup and falls through.
    private def consume_hover_popup_key(key)
      ch = key.char
      ch_str = ch.is_a?(Integer) ? ch.chr(Encoding::ASCII_8BIT) : ch.to_s
      case ch_str
      when 'q', "\e"
        @hover_popup = nil
        true
      when "\x05" # Ctrl-E: scroll one line down (vim convention)
        scroll_hover_popup(+1)
        true
      when "\x19" # Ctrl-Y: scroll one line up
        scroll_hover_popup(-1)
        true
      when "\x04" # Ctrl-D: half-page down
        scroll_hover_popup(+(@hover_popup.visible_height / 2))
        true
      when "\x15" # Ctrl-U: half-page up
        scroll_hover_popup(-(@hover_popup.visible_height / 2))
        true
      when "\x06" # Ctrl-F: page down
        scroll_hover_popup(+@hover_popup.visible_height)
        true
      when "\x02" # Ctrl-B: page up
        scroll_hover_popup(-@hover_popup.visible_height)
        true
      else
        false
      end
    end

    private def scroll_hover_popup(delta)
      return unless @hover_popup

      max = [@hover_popup.size - 1, 0].max
      @hover_popup.pointer = (@hover_popup.pointer + delta).clamp(0, max)
    end

    DIAGNOSTIC_POPUP_MAX_WIDTH  = 80
    DIAGNOSTIC_POPUP_MAX_HEIGHT = 8
    SEVERITY_NAMES = { 1 => 'E', 2 => 'W', 3 => 'I', 4 => 'H' }.freeze

    # Render-loop hook: open/close @diagnostic_popup based on whether
    # the cursor currently sits inside a diagnostic range. Cheap —
    # diagnostics are already cached locally, no LSP round-trip.
    def update_diagnostic_popup_for_cursor
      unless @settings.get(:lsp_enabled) && @settings.get(:lsp_diagnostic_float)
        @diagnostic_popup = nil
        return
      end
      buf = current_buffer
      diags = diagnostics_at_cursor(buf)
      if diags.empty?
        @diagnostic_popup = nil
        return
      end
      @diagnostic_popup = build_diagnostic_popup(diags)
    end

    # Manually open the popup (used by :LspDiagnosticFloat). Returns
    # true when something was shown, false when there's nothing under
    # the cursor — caller falls back to a status message.
    def lsp_show_diagnostic_float
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      diags = diagnostics_at_cursor(buf)
      return false if diags.empty?

      @diagnostic_popup = build_diagnostic_popup(diags)
      true
    end

    # Returns the diagnostics whose range covers the current cursor.
    # Handles single- and multi-line ranges. LSP positions are
    # `character` indices; for byte-based byte_pointer this matches
    # for ASCII (the common case).
    private def diagnostics_at_cursor(buffer)
      return [] unless buffer
      return [] unless lsp.respond_to?(:diagnostics_for)

      cursor_line = @line_index
      cursor_char = @byte_pointer
      lsp.diagnostics_for(buffer).select do |d|
        diagnostic_covers?(d, cursor_line, cursor_char)
      end
    end

    private def diagnostic_covers?(d, line, char)
      r = d[:range]
      return false unless r

      sl = r.dig(:start, :line).to_i
      el = r.dig(:end,   :line).to_i
      return false unless sl <= line && line <= el

      sc = r.dig(:start, :character).to_i
      ec = r.dig(:end,   :character).to_i
      # Empty ranges (sc == ec) match the single column they point at.
      ec = sc + 1 if sl == el && sc == ec
      return false if sl == line && char < sc
      return false if el == line && char >= ec

      true
    end

    private def build_diagnostic_popup(diagnostics)
      lines = diagnostics.flat_map do |d|
        sev = SEVERITY_NAMES[d[:severity]] || '*'
        src = d[:source] ? " (#{d[:source]})" : ''
        prefix = "[#{sev}]#{src} "
        first, *rest = d[:message].to_s.split("\n", -1)
        [prefix + first.to_s, *rest.map { |l| "    #{l}" }]
      end
      Rvim::CompletionPopup.new(
        contents: lines,
        max_width: DIAGNOSTIC_POPUP_MAX_WIDTH,
        max_height: DIAGNOSTIC_POPUP_MAX_HEIGHT,
      )
    end

    def dismiss_diagnostic_popup
      @diagnostic_popup = nil
    end

    LSP_SIGNATURE_HELP_TIMEOUT = 1.5
    SIGNATURE_POPUP_MAX_WIDTH  = 80
    SIGNATURE_POPUP_MAX_HEIGHT = 8

    # Send textDocument/signatureHelp, poll, parse the SignatureHelp
    # response, build @signature_popup. Returns true when the LSP path
    # took action (popup shown OR "no info" status), false when LSP is
    # off / unavailable. `position_offset` lets the auto-trigger path
    # pull the request position one column back so it lands ON the
    # `(` / `,` rather than past it (ruby-lsp's CallNode end_offset is
    # exclusive).
    def lsp_show_signature_help(position_offset: 0)
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf

      # ruby-lsp 0.26.x has a race: its reader thread pre-parses on
      # requests, but its worker thread applies didChange edits. A
      # signatureHelp sent right after a didChange can run against the
      # OLD parse_result (or worse, parse against stale @source). When
      # we just sent a didChange via flush_changes, settle briefly so
      # the worker has time to apply the edit before our request lands.
      flushed = lsp.flush_changes(buf)
      sleep SIGNATURE_HELP_DIDCHANGE_SETTLE if flushed

      char = [@byte_pointer + position_offset, 0].max
      return false unless lsp.request_signature_help(buf, line: @line_index, character: char)

      deadline = Time.now + LSP_SIGNATURE_HELP_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_signature_help_result
        break if result
        break unless lsp.pending_for?('textDocument/signatureHelp')
        break if Time.now > deadline

        sleep 0.02
      end

      lines = parse_signature_help(result)
      if lines.empty?
        @signature_popup = nil
        @status_message = 'LSP: no signature info'
        return true
      end

      @signature_popup = Rvim::CompletionPopup.new(
        contents: lines,
        max_width: SIGNATURE_POPUP_MAX_WIDTH,
        max_height: SIGNATURE_POPUP_MAX_HEIGHT,
      )
      true
    end

    SIGNATURE_HELP_DIDCHANGE_SETTLE = 0.05

    # Normalize a SignatureHelp response into Array<String> for the popup.
    # The active signature gets a `> ` prefix; the active parameter is
    # wrapped in « » markers. Documentation strings are intentionally
    # omitted — ruby-lsp returns huge rdoc markdown that would flood
    # the popup; users can press K for the full hover anyway.
    private def parse_signature_help(result)
      return [] unless result.is_a?(Hash)

      sigs = result[:signatures]
      return [] unless sigs.is_a?(Array) && !sigs.empty?

      active_sig_idx = (result[:activeSignature] || 0).to_i.clamp(0, sigs.size - 1)
      sigs.each_with_index.map do |sig, idx|
        prefix = idx == active_sig_idx ? '> ' : '  '
        active_param_idx = (sig[:activeParameter] || result[:activeParameter] || 0).to_i
        "#{prefix}#{format_signature_label(sig, active_param_idx)}"
      end
    end

    # Highlight the active parameter inside the signature label using
    # « » markers. ParameterInformation.label can be a String or a
    # [start, end] byte offset pair into the signature label.
    private def format_signature_label(sig, active_param_idx)
      label = sig[:label].to_s
      params = sig[:parameters]
      return label unless params.is_a?(Array)
      return label unless active_param_idx >= 0 && active_param_idx < params.size

      param_label = params[active_param_idx][:label]
      case param_label
      when Array
        s, e = param_label.map(&:to_i)
        return label if s.nil? || e.nil? || s > e || e > label.length

        "#{label[0...s]}«#{label[s...e]}»#{label[e..]}"
      when String
        idx = label.index(param_label)
        return label unless idx

        head = label[0...idx]
        tail = label[(idx + param_label.length)..]
        "#{head}«#{param_label}»#{tail}"
      else label
      end
    end

    def dismiss_signature_popup
      @signature_popup = nil
    end

    LSP_REFERENCES_TIMEOUT = 2.0

    # Send textDocument/references for the cursor's symbol, poll for the
    # response, populate the quickfix list with one entry per Location,
    # and jump to the first. Returns true when the LSP path took action,
    # false to allow caller fallback.
    def lsp_find_references
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      return false unless lsp.request_references(buf)

      deadline = Time.now + LSP_REFERENCES_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_references_result
        break if result
        break unless lsp.pending_for?('textDocument/references')
        break if Time.now > deadline

        sleep 0.02
      end

      locations = result || []
      if locations.empty?
        @status_message = 'LSP: no references'
        return true
      end

      entries = build_references_entries(locations)
      if entries.empty?
        @status_message = 'LSP: no references'
        return true
      end

      @quickfix.set(entries)
      jump_to_quickfix_entry(entries.first)
      first = entries.first
      @status_message = "(1 of #{entries.size}) #{first.file}:#{first.line}:#{first.col}"
      true
    end

    private def build_references_entries(locations)
      file_lines_cache = {}
      locations.filter_map do |loc|
        uri = loc[:uri] || loc[:targetUri]
        range = loc[:range] || loc[:targetRange] || loc[:targetSelectionRange]
        next nil if uri.nil? || range.nil?

        path = uri.sub(/\Afile:\/\//, '')
        line_idx = range.dig(:start, :line).to_i
        col_idx = range.dig(:start, :character).to_i
        file_lines_cache[path] ||= safe_read_lines(path)
        text = (file_lines_cache[path][line_idx] || '').strip
        Rvim::Quickfix::Entry.new(file: path, line: line_idx + 1, col: col_idx + 1, text: text)
      end
    end

    private def safe_read_lines(path)
      File.readlines(path, chomp: true)
    rescue StandardError
      []
    end

    LSP_FORMAT_TIMEOUT = 5.0
    LSP_SYMBOLS_TIMEOUT = 2.0
    LSP_WORKSPACE_SYMBOLS_TIMEOUT = 5.0
    LSP_RENAME_TIMEOUT = 5.0
    LSP_CODE_ACTION_TIMEOUT = 3.0

    # Request available code actions at the cursor, cache them on the
    # editor, and show the list in the listing overlay numbered so the
    # user can apply one via `:LspCodeAction N`. Returns true when the
    # LSP path took action (list shown or "none available" surfaced).
    def lsp_show_code_actions
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      lsp.flush_changes(buf)
      return false unless lsp.request_code_actions(buf)

      deadline = Time.now + LSP_CODE_ACTION_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_code_actions_result
        break if result
        break unless lsp.pending_for?('textDocument/codeAction')
        break if Time.now > deadline

        sleep 0.02
      end

      actions = Array(result)
      if actions.empty?
        @last_code_actions = nil
        @status_message = 'LSP: no code actions available'
        return true
      end

      @last_code_actions = actions
      rows = ['Code actions:']
      actions.each_with_index do |a, i|
        title = a[:title].to_s
        kind = a[:kind].to_s
        suffix = kind.empty? ? '' : " [#{kind}]"
        rows << format('  %d. %s%s', i + 1, title, suffix)
      end
      rows << '(:LspCodeAction <N> to apply)'
      show_list(rows)
      true
    end

    # Apply the Nth (1-based) cached code action. CodeAction may carry an
    # `edit` (WorkspaceEdit) and/or a `command` (executed server-side via
    # workspace/executeCommand). When the server returned the action
    # unresolved (only `data`, no `edit`/`command`), this calls
    # codeAction/resolve first to fill it in. Both edit and command are
    # honored when present, in spec order: edits first, then command.
    def lsp_apply_code_action(index_1_based)
      return false unless @last_code_actions
      idx = index_1_based.to_i - 1
      return false unless idx.between?(0, @last_code_actions.size - 1)

      action = @last_code_actions[idx]
      buf = current_buffer

      # If the server can resolve (deferred edit/command) and this action
      # is incomplete, fetch the resolved form before applying.
      if buf && action[:edit].nil? && action[:command].nil? &&
         lsp.respond_to?(:code_action_resolve_required?) &&
         lsp.code_action_resolve_required?(buf)
        if lsp.request_code_action_resolve(buf, action)
          deadline = Time.now + LSP_CODE_ACTION_TIMEOUT
          loop do
            lsp.pump
            resolved = lsp.last_code_action_resolve_result
            break action = resolved if resolved
            break unless lsp.pending_for?('codeAction/resolve')
            break if Time.now > deadline

            sleep 0.02
          end
        end
      end

      applied = false

      if action[:edit]
        pre_buffer = @buffer_of_lines.map(&:dup)
        apply_workspace_edit(action[:edit])
        push_undo_redo(true) if pre_buffer != @buffer_of_lines
        @modified = true if pre_buffer != @buffer_of_lines
        sync_current_buffer_lines
        applied = true
      end

      if action[:command]
        cmd = action[:command]
        # CodeAction's command field can be a Command object or a string
        # (rare; older spec). Normalize.
        cmd_obj = cmd.is_a?(Hash) ? cmd : { command: cmd.to_s }
        if buf && cmd_obj[:command]
          lsp.request_execute_command(buf, cmd_obj[:command].to_s, cmd_obj[:arguments])
          applied = true
        end
      end

      @status_message = applied ? "LSP: applied '#{action[:title]}'" : 'LSP: action had nothing to apply'
      true
    end

    # Send textDocument/rename for the cursor's symbol, poll for the
    # response, then apply the returned WorkspaceEdit across files.
    # Returns true when the LSP path took action, false to allow caller
    # fallback (e.g. the ex-command's status message).
    #
    # When the server advertises `renameProvider.prepareProvider: true`
    # (ruby-lsp does), `textDocument/prepareRename` is called first to
    # validate the position — if the server can't rename the symbol at
    # this point we surface a clearer message instead of "no edits".
    def lsp_rename_symbol(new_name)
      new_name = new_name.to_s
      return false if new_name.strip.empty?
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf

      # Flush any unsynced edits so the server's view matches our cursor
      # position. Without this, a fast burst of edits followed by :LspRename
      # can leave the server's document a few chars behind, and prepareRename
      # at our cursor lands on the wrong node.
      lsp.flush_changes(buf)

      if lsp.rename_prepare_required?(buf)
        return false unless lsp.request_prepare_rename(buf)

        deadline = Time.now + LSP_RENAME_TIMEOUT
        prep = nil
        timed_out = false
        loop do
          lsp.pump
          prep = lsp.last_prepare_rename_result
          break if prep
          break unless lsp.pending_for?('textDocument/prepareRename')
          if Time.now > deadline
            timed_out = true
            break
          end

          sleep 0.02
        end

        if prep.nil?
          pos = "#{@line_index + 1}:#{@byte_pointer + 1}"
          @status_message = if timed_out
                              "LSP: prepareRename timed out at #{pos}"
                            else
                              "LSP: cannot rename at #{pos} (ruby-lsp 0.26 supports class/module names and constant references — not the `FOO = ...` definition site, methods, or local vars)"
                            end
          return true
        end
      end

      return false unless lsp.request_rename(buf, new_name)

      deadline = Time.now + LSP_RENAME_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_rename_result
        break if result
        break unless lsp.pending_for?('textDocument/rename')
        break if Time.now > deadline

        sleep 0.02
      end

      if result.nil?
        @status_message = 'LSP: rename returned no edits'
        return true
      end

      pre_buffer = @buffer_of_lines.map(&:dup)
      files_touched = apply_workspace_edit(result)

      if files_touched.zero?
        @status_message = 'LSP: rename produced no edits'
      else
        # If the current buffer changed, push an undo so `u` reverts it.
        push_undo_redo(true) if pre_buffer != @buffer_of_lines
        @status_message = "LSP: renamed to '#{new_name}' across #{files_touched} file#{files_touched == 1 ? '' : 's'}"
      end
      sync_current_buffer_lines
      true
    end

    # LSP SymbolKind enum (1-indexed). Maps to short labels we display in
    # the outline. Unknown kinds fall through to "symbol".
    SYMBOL_KIND_NAMES = {
      1 => 'file', 2 => 'module', 3 => 'namespace', 4 => 'package',
      5 => 'class', 6 => 'method', 7 => 'property', 8 => 'field',
      9 => 'constructor', 10 => 'enum', 11 => 'interface', 12 => 'function',
      13 => 'variable', 14 => 'constant', 15 => 'string', 16 => 'number',
      17 => 'boolean', 18 => 'array', 19 => 'object', 20 => 'key',
      21 => 'null', 22 => 'enum_member', 23 => 'struct', 24 => 'event',
      25 => 'operator', 26 => 'type_parameter'
    }.freeze

    # Send textDocument/documentSymbol, populate @quickfix with one entry
    # per symbol (indented by hierarchy), and show the outline via
    # show_list. Cursor is NOT moved — users navigate via :cnext/:cc/:cprev
    # or read the popover.
    def lsp_show_document_symbols
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      return false unless lsp.request_document_symbols(buf)

      deadline = Time.now + LSP_SYMBOLS_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_document_symbols_result
        break if result
        break unless lsp.pending_for?('textDocument/documentSymbol')
        break if Time.now > deadline

        sleep 0.02
      end

      symbols = result || []
      if symbols.empty?
        @status_message = 'LSP: no symbols'
        return true
      end

      entries = flatten_symbols(symbols, @filepath || '')
      if entries.empty?
        @status_message = 'LSP: no symbols'
        return true
      end

      @quickfix.set(entries)
      show_list(Rvim::Command.format_quickfix(self))
      true
    end

    # Send workspace/symbol with `query`, populate @quickfix with one
    # entry per matching symbol from anywhere in the project. The
    # response is SymbolInformation[] | WorkspaceSymbol[] — both
    # carry a full `location` so flatten_symbols handles them.
    def lsp_show_workspace_symbols(query)
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      return false unless lsp.request_workspace_symbols(buf, query)

      deadline = Time.now + LSP_WORKSPACE_SYMBOLS_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_workspace_symbols_result
        break if result
        break unless lsp.pending_for?('workspace/symbol')
        break if Time.now > deadline

        sleep 0.02
      end

      symbols = result || []
      if symbols.empty?
        @status_message = "LSP: no symbols match #{query.inspect}"
        return true
      end

      entries = flatten_symbols(symbols, @filepath || '')
      if entries.empty?
        @status_message = "LSP: no symbols match #{query.inspect}"
        return true
      end

      @quickfix.set(entries)
      show_list(Rvim::Command.format_quickfix(self))
      true
    end

    # Recursively walk the response, handling both DocumentSymbol (with
    # `range` / `selectionRange` / `children`) and SymbolInformation
    # (with `location.range` / `containerName`). Returns Quickfix::Entry[].
    private def flatten_symbols(items, file_path, depth: 0)
      items.flat_map do |item|
        if item[:location]
          # SymbolInformation — flat list, no children
          pos = item.dig(:location, :range, :start) || {}
          uri = item.dig(:location, :uri) || ''
          path = uri.sub(/\Afile:\/\//, '')
          path = file_path if path.empty?
          [build_symbol_entry(item, path, pos, depth)]
        else
          # DocumentSymbol — hierarchical
          pos = item.dig(:selectionRange, :start) || item.dig(:range, :start) || {}
          entry = build_symbol_entry(item, file_path, pos, depth)
          children = item[:children] || []
          [entry] + flatten_symbols(children, file_path, depth: depth + 1)
        end
      end
    end

    private def build_symbol_entry(item, file_path, pos, depth)
      kind = SYMBOL_KIND_NAMES[item[:kind]] || 'symbol'
      label = "#{'  ' * depth}#{kind} #{item[:name]}"
      Rvim::Quickfix::Entry.new(
        file: file_path,
        line: pos[:line].to_i + 1,
        col: pos[:character].to_i + 1,
        text: label,
      )
    end


    # Send textDocument/formatting and apply the returned TextEdit[] to
    # the current buffer. Returns true when the LSP path took action,
    # false to allow caller fallback.
    def lsp_format_buffer
      return false unless @settings.get(:lsp_enabled)

      buf = current_buffer
      return false unless buf
      return false unless lsp.request_formatting(buf)

      deadline = Time.now + LSP_FORMAT_TIMEOUT
      result = nil
      loop do
        lsp.pump
        result = lsp.last_formatting_result
        break if result
        break unless lsp.pending_for?('textDocument/formatting')
        break if Time.now > deadline

        sleep 0.02
      end

      edits = result || []
      if edits.empty?
        @status_message = 'LSP: no formatting changes'
        return true
      end

      pre_buffer = @buffer_of_lines.map(&:dup)
      apply_text_edits(edits)
      if pre_buffer == @buffer_of_lines
        @status_message = 'LSP: no formatting changes'
      else
        push_undo_redo(true)
        @modified = true
        @status_message = "LSP: formatted (#{edits.size} edit#{edits.size == 1 ? '' : 's'})"
      end
      sync_current_buffer_lines
      true
    end

    # Apply LSP TextEdit[] to @buffer_of_lines. Per spec, edits must be
    # applied in reverse-sorted order so earlier edits don't shift the
    # offsets of later ones.
    def apply_text_edits(edits)
      sort_text_edits_descending(edits).each { |e| apply_text_edit(e) }
    end

    private def apply_text_edit(edit)
      apply_text_edit_to_lines(@buffer_of_lines, edit)
      # Clamp cursor so it stays within the new buffer
      @line_index = @line_index.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      cur_line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = (@byte_pointer || 0).clamp(0, cur_line.bytesize)
    end

    # Splice a single LSP TextEdit into `lines` in place. Works on any
    # Array<String>, so callers can target the current @buffer_of_lines,
    # another buffer's lines array, or a transient array loaded from
    # disk for a not-currently-open file.
    private def apply_text_edit_to_lines(lines, edit)
      range = edit[:range]
      return unless range

      start_l = range.dig(:start, :line).to_i
      start_c = range.dig(:start, :character).to_i
      end_l = range.dig(:end, :line).to_i
      end_c = range.dig(:end, :character).to_i
      new_text = (edit[:newText] || '').to_s

      # Allow ranges that point one-past-end (`end_l == lines.size`,
      # `end_c == 0`) — ruby-lsp uses this to mean "end of document".
      start_l = start_l.clamp(0, [lines.size, 0].max)
      end_l = end_l.clamp(0, [lines.size, 0].max)

      start_line = lines[start_l] || ''
      end_line = lines[end_l] || ''
      start_c = start_c.clamp(0, start_line.bytesize)
      end_c = end_c.clamp(0, end_line.bytesize)

      prefix = start_line.byteslice(0, start_c) || ''
      suffix = end_line.byteslice(end_c, end_line.bytesize - end_c) || ''
      replacement = (prefix + new_text + suffix).split("\n", -1)
      lines[start_l..end_l] = replacement
    end

    # Apply an LSP WorkspaceEdit across (potentially many) files.
    # Per spec, prefer `documentChanges` if present (versioned form);
    # otherwise fall back to the legacy `changes` map. Returns the
    # number of files touched.
    #
    # For each target URI:
    #   - the CURRENT buffer is edited in-memory (via apply_text_edits)
    #     so undo (`u`) reverts the rename.
    #   - other already-open buffers are mutated in-place and marked
    #     modified; user commits with :w.
    #   - files not currently open are read from disk, edited, and
    #     written back (immediate). Saves the user from having to open
    #     every touched file.
    def apply_workspace_edit(workspace_edit)
      return 0 unless workspace_edit

      per_uri = {}
      if workspace_edit[:documentChanges].is_a?(Array)
        workspace_edit[:documentChanges].each do |dc|
          # Skip file create/rename/delete ops for v1 (kind != "text").
          next unless dc.is_a?(Hash) && dc[:textDocument] && dc[:edits].is_a?(Array)

          uri = dc.dig(:textDocument, :uri).to_s
          per_uri[uri] = (per_uri[uri] || []) + dc[:edits]
        end
      elsif workspace_edit[:changes].is_a?(Hash)
        workspace_edit[:changes].each do |uri, edits|
          uri_s = uri.to_s
          per_uri[uri_s] = (per_uri[uri_s] || []) + Array(edits)
        end
      end

      # Collapse multiple URIs pointing at the same physical file (macOS
      # ruby-lsp returns BOTH `file:///tmp/x.rb` and `file:///private/tmp/x.rb`
      # because /tmp is a symlink). Keep one representative URI per
      # canonical path; merge edit lists. Without this, we'd apply the
      # rename twice.
      by_canonical = {}
      per_uri.each do |uri, edits|
        cpath = canonical_path(uri.sub(/\Afile:\/\//, ''))
        entry = (by_canonical[cpath] ||= { uri: uri, edits: [] })
        entry[:edits].concat(edits)
      end

      by_canonical.count do |cpath, entry|
        apply_workspace_edit_for_uri(entry[:uri], cpath, entry[:edits])
      end
    end

    private def apply_workspace_edit_for_uri(uri, canonical, edits)
      return false if edits.nil? || edits.empty?

      buf = @buffers.values.find do |b|
        b.filepath && canonical_path(b.filepath) == canonical
      end

      if buf && buf == @current_buffer
        apply_text_edits(edits)
        @modified = true
        return true
      end

      if buf
        target_lines = buf.lines
        sort_text_edits_descending(edits).each { |e| apply_text_edit_to_lines(target_lines, e) }
        buf.modified = true
        return true
      end

      return false unless canonical && File.exist?(canonical)

      lines = File.readlines(canonical, chomp: true)
      sort_text_edits_descending(edits).each { |e| apply_text_edit_to_lines(lines, e) }
      trailing_newline = File.read(canonical).end_with?("\n")
      File.write(canonical, lines.join("\n") + (trailing_newline ? "\n" : ''))
      true
    end

    # Resolve symlinks (e.g. macOS /tmp → /private/tmp) and make the
    # path absolute, so two paths pointing at the same physical file
    # compare equal. Falls back to `expand_path` if the file is missing.
    private def canonical_path(path)
      return nil if path.nil? || path.empty?

      File.realpath(path)
    rescue StandardError
      File.expand_path(path)
    end

    private def sort_text_edits_descending(edits)
      edits.sort_by do |e|
        pos = e.dig(:range, :start) || {}
        [-(pos[:line] || 0), -(pos[:character] || 0)]
      end
    end

    # Jump to a Quickfix::Entry: open the target file (if different),
    # push the current position onto the jump list, then place the
    # cursor at the entry's 1-based line/col. Public so callers other
    # than the :cnext / :cprev / :grep family can reuse it (e.g.
    # lsp_find_references).
    def jump_to_quickfix_entry(entry)
      return unless entry

      open(entry.file) if entry.file && entry.file != @filepath
      push_jump
      @line_index = [entry.line - 1, 0].max
      target_line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = (entry.col - 1).clamp(0, target_line.bytesize)
    end

    private def rvim_increment(key, arg: 1)
      modify_number_at_cursor(+arg)
    end

    private def rvim_decrement(key, arg: 1)
      modify_number_at_cursor(-arg)
    end

    private def rvim_fold_prefix(key, arg: nil)
      count = arg
      @waiting_proc = lambda do |k, _sym|
        @waiting_proc = nil
        ch = k.is_a?(Integer) ? k.chr : k.to_s
        case ch
        when 'f' then create_fold_at_cursor(count || 1)
        when 'd' then @folds.remove(@line_index)
        when 'E' then @folds.clear
        when 'o' then @folds.open(@line_index)
        when 'c' then @folds.close(@line_index)
        when 'a' then @folds.toggle(@line_index)
        when 'M' then @folds.close_all
        when 'R' then @folds.open_all
        when 'z' then viewport_scroll_to(:center)
        when 't' then viewport_scroll_to(:top)
        when 'b' then viewport_scroll_to(:bottom)
        when 'j' then jump_to_fold(:next)
        when 'k' then jump_to_fold(:prev)
        when 'n' then @settings.set(:foldenable, false)
        when 'N' then @settings.set(:foldenable, true)
        when 'i' then @settings.set(:foldenable, !@settings.get(:foldenable))
        when '=' then spell_show_suggestions
        when 'g' then spell_add_word_at_cursor(:good)
        when 'w' then spell_add_word_at_cursor(:bad)
        end
      end
    end

    def spell_show_suggestions
      word = word_at_cursor
      return unless word
      return unless Rvim::Spell.misspelled?(word)

      suggestions = Rvim::Spell.suggest(word)
      if suggestions.empty?
        @status_message = "Sorry, no suggestions"
        return
      end

      lines = ["Suggestions for '#{word}':"] + suggestions.each_with_index.map { |s, i| "  #{i + 1}. #{s}" }
      show_list(lines)
    end

    def spell_add_word_at_cursor(kind)
      word = word_at_cursor
      return unless word

      if kind == :good
        Rvim::Spell.add_good(word)
        @status_message = "Added '#{word}' to good spell list"
      else
        Rvim::Spell.add_bad(word)
        @status_message = "Added '#{word}' to bad spell list"
      end
    end

    def jump_to_fold(direction)
      collected = []
      @folds.each { |f| collected << f }
      sorted = collected.sort_by(&:start_line)
      target = if direction == :next
                 sorted.find { |f| f.start_line > @line_index }
               else
                 sorted.reverse.find { |f| f.start_line < @line_index }
               end
      return unless target

      push_jump
      @line_index = target.start_line
      @byte_pointer = 0
    end

    def diff_buffers
      @buffers.values.select { |b| b.diff_active }
    end

    def recompute_diff_status
      bufs = diff_buffers
      bufs.each { |b| b.diff_status = nil }
      return if bufs.size < 2

      a, b = bufs[0], bufs[1]
      a_status, b_status = Rvim::Diff.compute(a.lines, b.lines)
      a.diff_status = a_status
      b.diff_status = b_status
    end

    def diff_jump(direction)
      buf = @current_buffer
      return unless buf && buf.diff_status

      starts = Rvim::Diff.hunk_starts(buf.diff_status)
      return if starts.empty?

      target = if direction == :next
                 starts.find { |s| s > @line_index }
               else
                 starts.reverse.find { |s| s < @line_index }
               end
      return unless target

      push_jump
      @line_index = target
      @byte_pointer = 0
    end

    def rebuild_folds_for_method
      method = @settings.get(:foldmethod).to_s
      case method
      when 'marker'
        @folds.clear
        Rvim::Folds.from_markers(@buffer_of_lines).each do |s, e|
          @folds.add(s, e, closed: true)
        end
      when 'indent'
        @folds.clear
        sw = @settings.get(:shiftwidth).to_i
        sw = 2 if sw <= 0
        Rvim::Folds.from_indent(@buffer_of_lines, sw).each do |s, e|
          @folds.add(s, e, closed: true)
        end
      end
      apply_fold_level
    end

    def apply_fold_level
      level = @settings.get(:foldlevel).to_i
      @folds.each do |f|
        f.closed = (f.level || 1) > level
      end
    end

    def viewport_scroll_to(position)
      win = @current_window
      return unless win

      content_rows = [win.height - 1, 1].max
      cl = @line_index
      win.scroll_top = case position
                       when :center then [cl - (content_rows / 2), 0].max
                       when :top then cl
                       when :bottom then [cl - content_rows + 1, 0].max
                       end
    end

    def create_fold_at_cursor(line_count)
      start_line = @line_index
      end_line = [start_line + line_count - 1, @buffer_of_lines.size - 1].min
      return if end_line < start_line

      @folds.add(start_line, end_line, closed: true)
    end

    def create_fold_over(start_line, end_line)
      lo = [start_line, end_line].min.clamp(0, @buffer_of_lines.size - 1)
      hi = [start_line, end_line].max.clamp(0, @buffer_of_lines.size - 1)
      @folds.add(lo, hi, closed: true)
    end

    private def modify_number_at_cursor(delta)
      line = @buffer_of_lines[@line_index] || ''
      return if line.empty?

      formats = nrformats_list

      # Try hex first (0x...) since '0' would otherwise look decimal.
      if formats.include?('hex')
        if (m = scan_hex_at(line, @byte_pointer))
          replace_number(line, m[:start], m[:end], (m[:value] + delta), :hex)
          return
        end
      end

      if formats.include?('bin')
        if (m = scan_bin_at(line, @byte_pointer))
          replace_number(line, m[:start], m[:end], (m[:value] + delta), :bin)
          return
        end
      end

      start = [@byte_pointer, line.bytesize - 1].min
      # Byte-level walks against /\d/ / /\w/ blow up the moment the
      # cursor is near a multibyte char — byteslice(_, 1) hands the
      # regex engine a continuation byte that isn't a valid UTF-8
      # codepoint on its own. Use the raw byte value instead: digits
      # are 0x30..0x39, "word" bytes are ASCII letters / digits /
      # underscore. Continuation bytes (>= 0x80) read as non-word,
      # which matches the boundary semantics we want anyway.
      digit_byte  = ->(b) { b && b >= 0x30 && b <= 0x39 }
      word_byte   = ->(b) { b && (digit_byte.call(b) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x5F) }

      if !digit_byte.call(line.getbyte(start))
        pos = start + 1
        pos += 1 while pos < line.bytesize && !digit_byte.call(line.getbyte(pos))
        return if pos >= line.bytesize

        start = pos
      else
        start -= 1 while start > 0 && digit_byte.call(line.getbyte(start - 1))
      end

      ending = start
      ending += 1 while ending < line.bytesize && digit_byte.call(line.getbyte(ending))

      has_minus = false
      if start > 0 && line.getbyte(start - 1) == 0x2D # '-'
        has_minus = start == 1 || !word_byte.call(line.getbyte(start - 2))
      end
      num_start = has_minus ? start - 1 : start

      digits = line.byteslice(num_start, ending - num_start)
      new_value = digits.to_i + delta
      new_text = new_value.to_s

      before = line.byteslice(0, num_start)
      after = line.byteslice(ending, line.bytesize - ending)
      @buffer_of_lines[@line_index] = String.new(before + new_text + after, encoding: encoding)
      @byte_pointer = (before + new_text).bytesize - 1
      @modified = true
    end

    private def nrformats_list
      @settings.get(:nrformats).to_s.split(',').map(&:strip)
    end

    # Find a hex literal "0x[0-9a-fA-F]+" containing or after byte_pointer.
    private def scan_hex_at(line, byte_pointer)
      re = /0x[0-9a-fA-F]+/
      pos = [byte_pointer, 0].max
      while (m = re.match(line, pos))
        return nil if m.begin(0) > byte_pointer && byte_pointer > 0 && pos == byte_pointer && line.byteslice(byte_pointer, 1).b =~ /\s/

        if m.begin(0) <= byte_pointer && m.end(0) > byte_pointer
          return { start: m.begin(0), end: m.end(0), value: m[0].to_i(16) }
        elsif m.begin(0) > byte_pointer
          return { start: m.begin(0), end: m.end(0), value: m[0].to_i(16) }
        end
        pos = m.end(0)
      end
      nil
    end

    private def scan_bin_at(line, byte_pointer)
      re = /0b[01]+/
      pos = [byte_pointer, 0].max
      while (m = re.match(line, pos))
        if m.begin(0) <= byte_pointer && m.end(0) > byte_pointer
          return { start: m.begin(0), end: m.end(0), value: m[0][2..].to_i(2) }
        elsif m.begin(0) > byte_pointer
          return { start: m.begin(0), end: m.end(0), value: m[0][2..].to_i(2) }
        end
        pos = m.end(0)
      end
      nil
    end

    private def replace_number(line, start_byte, end_byte, new_value, kind)
      formatted = case kind
                  when :hex
                    width = (end_byte - start_byte) - 2
                    '0x' + new_value.to_s(16).rjust(width, '0')
                  when :bin
                    width = (end_byte - start_byte) - 2
                    '0b' + new_value.to_s(2).rjust(width, '0')
                  end
      before = line.byteslice(0, start_byte)
      after = line.byteslice(end_byte, line.bytesize - end_byte)
      @buffer_of_lines[@line_index] = String.new(before + formatted + after, encoding: encoding)
      @byte_pointer = (before + formatted).bytesize - 1
      @modified = true
    end

    # `$`: the end of the line [count] - 1 lines down.
    private def rvim_end_of_line(key, arg: 1)
      last_line = @buffer_of_lines.size - 1
      return if arg > 1 && @line_index == last_line

      @line_index = [@line_index + arg - 1, last_line].min
      @byte_pointer = current_line.bytesize
    end

    # Space and Backspace: like l and h, but they go on to the next and the
    # previous line. In visual mode they stop on the line break, too.
    private def rvim_char_right(key, arg: 1)
      arg.times do
        size = mbchar_size_forward(current_line, @byte_pointer)
        eol = @visual_mode ? current_line.bytesize : current_line.bytesize - size
        if @byte_pointer < eol
          @byte_pointer += size
        elsif @line_index < @buffer_of_lines.size - 1
          @line_index += 1
          @byte_pointer = 0
        else
          break
        end
      end
      @past_eol_motion = @visual_mode && @byte_pointer >= current_line.bytesize
    end

    private def rvim_char_left(key, arg: 1)
      arg.times do
        if @byte_pointer.positive?
          @byte_pointer -= Reline::Unicode.get_prev_mbchar_size(current_line, @byte_pointer)
        elsif @line_index.positive?
          @line_index -= 1
          @byte_pointer = current_line.bytesize
          @byte_pointer -= last_mbchar_size(current_line) unless @visual_mode || current_line.empty?
        else
          break
        end
      end
      @past_eol_motion = @visual_mode && @byte_pointer >= current_line.bytesize
    end

    # What an operator with Space applies to. Line breaks count as characters.
    # A range that ends with one is linewise if it starts with the line, and
    # leaves the line break out otherwise.
    private def operate_right(op, count)
      from = [@line_index, @byte_pointer]
      forced = take_forced_kind
      count += 1 if forced == :char # inclusive
      line, byte = from
      last = nil
      count.times do
        text = @buffer_of_lines[line]
        break if byte >= text.bytesize && line == @buffer_of_lines.size - 1

        last = [line, byte]
        if byte >= text.bytesize
          line += 1
          byte = 0
        else
          byte += mbchar_size_forward(text, byte)
        end
      end
      return unless last

      if forced == :line
        apply_op_linewise(op, from[0], last[0], column: from[1])
      elsif forced.nil? && last[1] >= @buffer_of_lines[last[0]].bytesize && from[1] <= first_non_whitespace_col(current_line)
        apply_op_linewise(op, from[0], last[0], column: from[1])
      else
        apply_op_to_range(op, from, last, kind: :char, inclusive: true, single_char_ok: true)
      end
    end

    private def operate_left(op, count)
      to = [@line_index, @byte_pointer]
      forced = take_forced_kind
      count_line_breaks = %i[delete change].include?(op)
      count.times do
        if @byte_pointer.positive?
          @byte_pointer -= Reline::Unicode.get_prev_mbchar_size(current_line, @byte_pointer)
        elsif @line_index.positive?
          @line_index -= 1
          @byte_pointer = current_line.bytesize
          @byte_pointer -= last_mbchar_size(current_line) unless count_line_breaks || current_line.empty?
        end
      end
      from = [@line_index, @byte_pointer]
      return if from == to
      return apply_op_linewise(op, from[0], to[0], column: from[1]) if forced == :line
      return run_operator_on_selection(op, Rvim::Selection.from(:char, from, to, @buffer_of_lines)) if forced == :char

      at_line_start = to[1].zero?
      if at_line_start && !count_line_breaks && from[1] <= first_non_whitespace_col(current_line)
        return apply_op_linewise(op, from[0], to[0] - 1, column: from[1])
      end

      last = at_line_start ? [to[0] - 1, @buffer_of_lines[to[0] - 1].bytesize] : predecessor_position(to)
      run_operator_on_selection(op, Rvim::Selection.from(:char, from, last, @buffer_of_lines, line_break: at_line_start && count_line_breaks))
    end

    # Arrow keys. In insert mode the cursor can sit PAST the last
    # char (vim's "between columns" semantic); in command mode it
    # must be ON a char, so we clamp to line.bytesize - 1.
    private def rvim_arrow_left(key, arg: 1)
      arg.times { move_cursor_horizontal(-1) }
    end

    private def rvim_arrow_right(key, arg: 1)
      arg.times { move_cursor_horizontal(+1) }
    end

    private def rvim_arrow_up(key, arg: 1)
      ed_prev_history(key, arg: arg)
    end

    private def rvim_arrow_down(key, arg: 1)
      ed_next_history(key, arg: arg)
    end

    private def move_cursor_horizontal(delta)
      line = @buffer_of_lines[@line_index] || ''
      if delta.negative?
        return if @byte_pointer.zero?

        # Snap to the previous UTF-8 char boundary.
        b = @byte_pointer - 1
        b -= 1 while b > 0 && (line.getbyte(b) || 0).between?(0x80, 0xbf)
        @byte_pointer = b
      else
        # Insert: cursor can sit one past the last byte. Command: it
        # must sit ON a char start, so the rightmost valid position
        # is the start byte of the last char (NOT bytesize - 1,
        # which lands inside a multibyte char's continuation bytes).
        max = if insert_mode_cursor?
                line.bytesize
              else
                last_char_start_byte(line)
              end
        return if @byte_pointer >= max

        cb = line.getbyte(@byte_pointer) || 0
        char_bytes = if cb < 0x80 then 1
                     elsif cb < 0xc0 then 1
                     elsif cb < 0xe0 then 2
                     elsif cb < 0xf0 then 3
                     else 4
                     end
        @byte_pointer = [@byte_pointer + char_bytes, max].min
      end
    end

    # Byte index of the last UTF-8 character's leading byte in
    # `line`. Returns 0 for empty lines (and is the right answer for
    # any line whose only char is at byte 0).
    private def last_char_start_byte(line)
      return 0 if line.bytesize <= 1

      b = line.bytesize - 1
      b -= 1 while b > 0 && (line.getbyte(b) || 0).between?(0x80, 0xbf)
      b
    end

    private def insert_mode_cursor?
      editing_mode_label == :vi_insert
    end

    # Vim H/M/L: jump to the top / middle / bottom of the visible
    # window, then to the first non-blank column on that line.
    # `count` (for H and L only) offsets from the edge by that many
    # rows — `2H` goes two rows below scroll_top, `3L` three above
    # the bottom. M ignores count.
    private def rvim_window_top(key, arg: 1)
      jump_to_window_line(:top, arg)
    end

    private def rvim_window_middle(key, arg: 1)
      jump_to_window_line(:middle, 1)
    end

    private def rvim_window_bottom(key, arg: 1)
      jump_to_window_line(:bottom, arg)
    end

    private def jump_to_window_line(where, count)
      win = @current_window
      return unless win

      content_rows = [win.height - 1, 1].max
      top = win.scroll_top || 0
      last = [top + content_rows - 1, @buffer_of_lines.size - 1].min
      target = case where
               when :top    then top + (count - 1)
               when :middle then top + (last - top) / 2
               when :bottom then last - (count - 1)
               end
      target = target.clamp(top, last)
      return if target == @line_index

      push_jump
      @line_index = target
      target_line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = first_non_whitespace_col(target_line).clamp(0, target_line.bytesize)
    end

    private def page_jump(direction, count)
      win = @current_window
      return unless win

      content_rows = [win.height - 1, 1].max # status row at bottom of window
      page = [content_rows - 2, 1].max # leave 2 rows of context like vim
      delta = page * count * direction
      target = (@line_index + delta).clamp(0, [@buffer_of_lines.size - 1, 0].max)
      return if target == @line_index

      push_jump
      @line_index = target
      target_line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = first_non_whitespace_col(target_line).clamp(0, target_line.bytesize)

      # Position the destination line per vim convention:
      # - Ctrl-F (forward): new cursor line is at the TOP of the new page
      # - Ctrl-B (backward): new cursor line is at the BOTTOM of the new page
      if direction.positive?
        win.scroll_top = target
      else
        win.scroll_top = [target - content_rows + 1, 0].max
      end
    end

    def focus_window(direction)
      return if @windows.size < 2

      idx = @windows.index(@current_window) || 0
      target_idx = case direction
                   when :down, :right then idx + 1
                   when :up, :left    then idx - 1
                   end
      return if target_idx.nil? || target_idx < 0 || target_idx >= @windows.size

      activate_window(@windows[target_idx])
    end

    def focus_next_window
      return if @windows.size < 2

      idx = @windows.index(@current_window) || 0
      activate_window(@windows[(idx + 1) % @windows.size])
    end

    def close_current_window
      return if @windows.size < 2

      victim = @current_window
      idx = @windows.index(victim)
      @windows.delete(victim)
      @current_window = @windows[idx] || @windows.last
      @split_orientation = nil if @windows.size == 1
      activate_window(@current_window) if @current_window
      equalize_windows if @settings.get(:equalalways)
    end

    private def activate_window(win)
      return unless win

      save_current_buffer if @current_buffer
      @current_window = win
      buf = win.buffer
      @current_buffer = buf
      @filepath = buf.filepath
      @buffer_of_lines = buf.lines
      @line_index = buf.line_index
      @byte_pointer = buf.byte_pointer
      @modified = buf.modified
      @marks = buf.marks
      @last_visual = buf.last_visual
      @undo_redo_history = buf.undo_redo_history
      @undo_redo_index = buf.undo_redo_index
      @folds = buf.folds
    end

    private def save_current_buffer
      cap_undo_history
      @current_buffer.lines = @buffer_of_lines
      @current_buffer.line_index = @line_index
      @current_buffer.byte_pointer = @byte_pointer
      @current_buffer.modified = @modified
      @current_buffer.marks = @marks
      @current_buffer.last_visual = @last_visual
      @current_buffer.undo_redo_history = @undo_redo_history
      @current_buffer.undo_redo_index = @undo_redo_index
      @current_buffer.filepath = @filepath
      @current_buffer.folds = @folds
    end

    private def cap_undo_history
      cap = @settings.get(:undolevels).to_i
      return if cap <= 0
      return unless @undo_redo_history.is_a?(Array)
      return if @undo_redo_history.size <= cap

      drop = @undo_redo_history.size - cap
      @undo_redo_history = @undo_redo_history.last(cap)
      @undo_redo_index = [@undo_redo_index - drop, 0].max
    end

    attr_reader :buffers, :current_buffer, :buffer_order

    def next_buffer
      cycle_buffer(+1)
    end

    def prev_buffer
      cycle_buffer(-1)
    end

    def cycle_buffer(direction)
      return if @buffer_order.size <= 1

      if @modified && !@settings.get(:hidden) && !@settings.get(:autowrite)
        @status_message = 'E37: No write since last change (add ! to override)'
        return
      end
      autowrite_if_modified

      idx = @buffer_order.index(@current_buffer.id) || 0
      target_id = @buffer_order[(idx + direction) % @buffer_order.size]
      swap_to_buffer(@buffers[target_id])
    end

    def autowrite_if_modified
      return unless @settings.get(:autowrite)
      return unless @current_buffer && @modified
      return unless @filepath

      save
    end

    def delete_current_buffer(force: false)
      return unless @current_buffer

      save_current_buffer
      if @current_buffer.modified && !force
        @status_message = 'E89: No write since last change (add ! to override)'
        return
      end

      victim_id = @current_buffer.id
      idx = @buffer_order.index(victim_id)
      @buffer_order.delete(victim_id)
      @buffers.delete(victim_id)

      if @buffer_order.empty?
        # Open an empty scratch buffer so we always have something to display.
        @current_buffer = nil
        scratch = Rvim::Buffer.new(@next_buffer_id, nil, encoding: encoding)
        @next_buffer_id += 1
        @buffers[scratch.id] = scratch
        @buffer_order << scratch.id
        swap_to_buffer(scratch)
      else
        fallback_id = @buffer_order[idx - 1] || @buffer_order.first
        @current_buffer = nil
        swap_to_buffer(@buffers[fallback_id])
      end
    end

    def switch_buffer_by(arg)
      target = if arg =~ /\A\d+\z/
                 @buffers[arg.to_i]
               else
                 @buffers.values.find { |b| b.display_name.include?(arg) }
               end
      if target
        swap_to_buffer(target)
      else
        @status_message = "E94: No matching buffer for #{arg}"
      end
    end

    def replace_line_range(start_line, end_line, new_lines)
      return if @buffer_of_lines.empty?

      lo = start_line.clamp(0, @buffer_of_lines.size - 1)
      hi = end_line.clamp(0, @buffer_of_lines.size - 1)
      replacement = new_lines.map { |l| String.new(l, encoding: encoding) }
      @buffer_of_lines[lo..hi] = replacement
      @line_index = lo.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      @byte_pointer = 0
      @modified = true
      @folds&.shift_after(lo, replacement.size - (hi - lo + 1))
    end

    def insert_lines_after(line_index, new_lines)
      return if new_lines.empty?

      idx = line_index.clamp(-1, @buffer_of_lines.size - 1)
      additions = new_lines.map { |l| String.new(l, encoding: encoding) }
      @buffer_of_lines.insert(idx + 1, *additions)
      @line_index = idx + 1
      @byte_pointer = 0
      @modified = true
      @folds&.shift_after(idx, additions.size)
    end

    def backup_path(target)
      ext = @settings.get(:backupext).to_s
      ext = '~' if ext.empty?
      dir = @settings.get(:backupdir).to_s
      dir = '.' if dir.empty?

      basename = File.basename(target.to_s) + ext
      if dir == '.'
        # Vim's '.' means alongside the file
        File.join(File.dirname(target.to_s), basename)
      else
        FileUtils.mkdir_p(File.expand_path(dir))
        File.join(File.expand_path(dir), basename)
      end
    end

    def save(path = nil)
      target = path || @filepath
      raise 'no file path' unless target

      @autocommands&.fire(:bufwritepre, target.to_s, self)
      keep_backup = @settings.get(:backup)
      writebackup = @settings.get(:writebackup)
      backup = nil
      if (keep_backup || writebackup) && File.exist?(target)
        backup = backup_path(target)
        FileUtils.cp(target, backup)
      end
      ff = @current_buffer&.fileformat || @settings.get(:fileformat) || 'unix'
      sep = case ff
            when 'dos' then "\r\n"
            when 'mac' then "\r"
            else "\n"
            end
      enc = @settings.get(:fileencoding).to_s
      enc = 'utf-8' if enc.empty?
      # fixendofline forces a trailing separator regardless of endofline.
      add_eol = @settings.get(:fixendofline) || @settings.get(:endofline)
      content = @buffer_of_lines.join(sep)
      content += sep if add_eol
      content = content.encode(enc, invalid: :replace, undef: :replace) if enc.downcase != 'utf-8'
      File.binwrite(target, content)
      @filepath = target
      @modified = false
      # Re-baseline the on-disk timestamp; otherwise every later write
      # (and autoread) would think the file changed behind our back.
      if @current_buffer
        @current_buffer.filepath = target
        @current_buffer.mtime = File.mtime(target)
      end
      # New baseline — subsequent undos that land back here should
      # keep @modified false rather than flip it true.
      @current_buffer.clean_snapshot = @buffer_of_lines.map(&:dup) if @current_buffer
      # Successful write: remove the transient writebackup if backup setting
      # didn't ask us to keep it.
      if backup && !keep_backup
        File.delete(backup) if File.exist?(backup)
      end
      Rvim::UndoFile.write(target, @undo_redo_history, @undo_redo_index) if @settings.get(:undofile)
      @autocommands&.fire(:bufwritepost, target.to_s, self)
    end

    # Write +lines+ (default: the whole buffer) to +target+ without
    # adopting it as the buffer's file: :w {other}, :[range]w {file} and
    # :w >> {file}. Honors fileformat / fileencoding / endofline like
    # #save, but leaves 'modified' alone, as vim does.
    def write_to(target, lines: @buffer_of_lines, append: false)
      ff = @current_buffer&.fileformat || @settings.get(:fileformat) || 'unix'
      sep = { 'dos' => "\r\n", 'mac' => "\r" }.fetch(ff, "\n")
      enc = @settings.get(:fileencoding).to_s
      enc = 'utf-8' if enc.empty?
      content = lines.join(sep)
      content += sep if @settings.get(:fixendofline) || @settings.get(:endofline)
      content = content.encode(enc, invalid: :replace, undef: :replace) if enc.downcase != 'utf-8'
      File.open(target, append ? 'ab' : 'wb') { |f| f.write(content) }
    end

    def quit?
      @quit
    end

    def quit!(exit_code: 0)
      @quit = true
      @exit_code = exit_code
    end

    # Reline declares finalize as a no-op; rvim uses it for our own
    # teardown: send SIGTERM to any Lua-spawned jobs still running so
    # the editor doesn't leak processes when the user :q's mid-build.
    def finalize
      @jobs.shutdown if @jobs
      @fs_events.shutdown if @fs_events
      super if defined?(super)
    end

    # Ctrl-C in vim is a cancel, not a quit. Clear whatever input
    # state we were accumulating and return to resting normal mode.
    #
    # Matches NeoVim's UX: silent exit when we were in insert /
    # visual / command-line / pending-op state; the "Type :q to
    # quit" hint only fires from a freshly-resting normal mode,
    # where there's nothing to cancel.
    def handle_ctrl_c_interrupt
      # Only insert / visual / command-line are "modes we were in";
      # everything else (pending op, popups, completion session…)
      # is still normal-mode state. Per NeoVim, those still print
      # the "Type :q to quit" hint after being cleared.
      was_insert = editing_mode_label == :vi_insert
      was_visual = !@visual_mode.nil?
      was_prompt = !@prompt_mode.nil?

      cancel_completion if @completion_active
      @hover_popup = nil
      @signature_popup = nil
      @diagnostic_popup = nil
      @digraph_pending = false
      @digraph_chars = +''
      @completion_chain_pending = false
      @rvim_pending_op = nil
      @rvim_pending_op_count = 1
      @rvim_text_object_pending = nil
      @waiting_proc = nil
      @counted_insert = nil
      exit_visual if @visual_mode
      if @prompt_mode
        @prompt_mode = nil
        @prompt_buffer = +''
      end
      if was_insert
        @config.editing_mode = :vi_command
        drop_untouched_auto_indent
        # In insert mode the cursor sits BETWEEN chars; in command
        # mode it sits ON a char. When leaving insert past the end
        # of the line (cursor at line.bytesize), clamp back to the
        # last-char column so the box cursor doesn't render out of
        # bounds. Matches what Esc does.
        line = @buffer_of_lines[@line_index] || ''
        max = [line.bytesize - 1, 0].max
        @byte_pointer = max if @byte_pointer > max
      end

      mode_change = was_insert || was_visual || was_prompt
      @status_message = mode_change ? nil : 'Type :q to quit'
    end

    def exit_code
      @exit_code || 0
    end

    def buffer_of_lines
      @buffer_of_lines
    end

    def line_index
      @line_index
    end

    def byte_pointer
      @byte_pointer
    end

    def editing_mode_label
      @config.instance_variable_get(:@editing_mode_label)
    end

    def screen=(screen)
      @screen = screen
    end

    # Reline sets @resized on SIGWINCH and, after a suspension, on SIGCONT.
    def redraw_if_resized
      return unless @resized

      @resized = false
      @screen&.invalidate
    end

    # Ctrl-L
    private def ed_clear_screen(_key = nil)
      @screen&.invalidate
    end

    def render
      return if @settings.get(:lazyredraw) && @replaying

      @screen&.render
    end

    # Reline::LineEditor#update follows every key with scroll_into_view
    # and update_dialogs, which re-wrap and escape EVERY buffer line to
    # place Reline's own cursor and dialogs. rvim draws its own screen
    # (Rvim::Screen) and uses neither, and on a 100k-line file that
    # bookkeeping cost ~0.7s per edit keystroke. Skip it.
    def scroll_into_view; end

    def update_dialogs(_key = nil); end

    def update(key)
      register_before = @pending_register
      # Hover popup intercepts a few scroll / dismiss keys so long
      # docs are actually readable; anything else dismisses and falls
      # through to normal key handling.
      if @hover_popup
        return if consume_hover_popup_key(key)

        @hover_popup = nil
      end

      if @prompt_mode == :listing
        process_listing_key(key)
        return
      end

      if @confirm_question
        handle_confirm_key(key)
        if @confirm_undo_base && !@confirm_question
          record_undo_step_since(@confirm_undo_base)
          @confirm_undo_base = nil
        end
        return
      end

      if mouse_event?(key)
        handle_mouse_event(key)
        return
      end

      if @digraph_pending
        capture_digraph_key(key)
        return
      end

      if @completion_chain_pending
        @completion_chain_pending = false
        case key.char
        when "\x06" then start_completion_with_source(:filenames, +1)
        when "\x0B" then start_completion_with_source(:dictionary, +1)
        when "\x0C" then start_completion_with_source(:lines, +1)
        else
          @status_message = 'unknown completion source'
        end
        return
      end

      if @completion_active && !completion_key?(key)
        cancel_completion
      end

      if @rvim_pending_op
        # The second key of an operator (the `d` in `dd`, the `w` in
        # `dw`) is part of the change too. Record it BEFORE applying
        # so `.` can replay the full sequence.
        op_pre_buffer = Rvim::BufferSnapshot.new(@buffer_of_lines)
        op_pre_mode = editing_mode_label
        op_undo_base = undo_base
        record_change_key(key, false) unless @replaying || dot_replay_key?(key)
        record_macro_key(key) unless @replaying

        action = preprocess_pending_op_key(key)
        case action
        when :handled
          sync_current_buffer_lines
          capture_special_marks(op_pre_buffer, op_pre_mode, op_undo_base)
          freeze_change_if_settled(op_pre_buffer) unless @replaying || dot_replay_key?(key)
          return
        when :handed_off, :kind_forced then return
        when :digit_count
          # Accumulate count for the motion (e.g. d3w). Forward the digit to
          # Reline's argument accumulator without consuming the pending op.
          super
          return
        when :dispatch_motion
          op = @rvim_pending_op
          @rvim_pending_op = nil
          run_operator_motion(op, key)
          # We bypass Reline's input_key, so push undo manually when the
          # operator mutated the buffer. Yank doesn't change the buffer
          # but the snapshot still gets compared, so this is uniform.
          if op_pre_buffer.changed?(@buffer_of_lines)
            push_undo_redo(true)
          end
          sync_current_buffer_lines
          capture_special_marks(op_pre_buffer, op_pre_mode, op_undo_base)
          freeze_change_if_settled(op_pre_buffer) unless @replaying || dot_replay_key?(key)
          return
        end
      end

      if @rvim_pending_format_op
        # 'gqq' = current line; otherwise capture motion.
        ch = key.char
        if ch == 'q'
          @rvim_pending_format_op = false
          apply_format_to_lines(@line_index, @line_index)
          return
        end

        pre = [@line_index, @byte_pointer]
        @rvim_pending_format_op = false
        super
        post = [@line_index, @byte_pointer]
        start_line, end_line = [pre[0], post[0]].minmax
        apply_format_to_lines(start_line, end_line)
        return
      end

      if @rvim_pending_filter_op
        # Part of the change for `.` and of a macro, like the keys after it.
        record_change_key(key, false) unless @replaying
        record_macro_key(key) unless @replaying
        continue_filter_op(key) { super }
        return
      end

      if @rvim_pending_equal_op
        ch = key.char
        if ch == '='
          @rvim_pending_equal_op = false
          apply_equal_to_lines(@line_index, @line_index)
          return
        end

        pre = [@line_index, @byte_pointer]
        @rvim_pending_equal_op = false
        super
        post = [@line_index, @byte_pointer]
        start_line, end_line = [pre[0], post[0]].minmax
        apply_equal_to_lines(start_line, end_line)
        return
      end

      if mapping_eligible?
        decision = route_through_mappings(key)
        return if decision == :consumed
      end

      apply_count_before_register(key)

      # A count or register typed so far belongs to the change being recorded.
      prefixed = (@vi_arg || @pending_register) && @change_buffer_snapshot
      pre_idle = idle_for_recording? && !prefixed
      pre_buffer = Rvim::BufferSnapshot.new(@buffer_of_lines)
      pre_mode = editing_mode_label
      pre_count = @vi_arg
      pre_undo_base = undo_base
      # `.` itself isn't a change — it just replays the last one. If
      # we recorded it, the next `.` would replay [`.`] which would
      # recurse into rvim_dot indefinitely.
      # Nor are undo and redo, which `.` doesn't repeat.
      unrecorded = @replaying || dot_replay_key?(key) || (idle_for_recording? && %i[undo redo].include?(key.method_symbol))
      record_change_key(key, pre_idle, pre_buffer) unless unrecorded
      record_macro_key(key) unless @replaying

      if @prompt_mode
        process_prompt_key(key)
      elsif @visual_mode
        # A pending prefix (`"`, `f`, ...) gets its character first, so the
        # `a` in `"ap` or the `d` in `fd` isn't run as a visual command.
        visual_size = selection_size
        visual_end = [@line_index, @byte_pointer]
        @change_cursor = visual_start
        if @waiting_proc.nil? && intercept_visual_key(key)
          @vi_arg = nil if @visual_mode.nil? # not for the next command
          # Operators move the cursor before they leave visual mode.
          @last_visual[:last_end] = visual_end if @visual_mode.nil? && @last_visual
          if @visual_mode.nil? && !VISUAL_END_KEYS.include?(charify(key.char))
            @last_visual_size = visual_size
            text_object = @change_keys[1..].to_a.any? { |k| %w[i a].include?(charify(k.char)) }
            @change_visual_lines = text_object ? nil : visual_size[:lines] unless @replaying
          end
          if @visual_mode.nil? && editing_mode_label == :vi_command && @byte_pointer >= current_line.bytesize
            Rvim::Operations.keep_cursor_on_line(self, @line_index, @byte_pointer)
          end
          # Reline's input_key was bypassed, so push undo manually.
          push_undo_redo(true) if pre_buffer.changed?(@buffer_of_lines)
        else
          typed = @waiting_proc.nil?
          super
          @modified = true if pre_buffer.changed?(@buffer_of_lines)
          extend_visual_cursor_past_eol_if(key)
          note_wanted_column(key, pre_count) if typed
        end
        @change_cursor = nil
      elsif @rvim_text_object_pending
        consume_text_object_key(key)
      elsif operator_pending? && text_object_prefix?(key)
        @rvim_text_object_pending = key.char == 'a' ? :around : :inner
        @text_object_count = 1
      elsif @replace_mode && @waiting_proc.nil? && editing_mode_label == :vi_insert && replace_mode_self_insert?(key)
        ch = key.char.is_a?(Integer) ? key.char.chr : key.char.to_s
        if ch == "\b" || ch == "\x7F" # Backspace / DEL
          replace_undo_at_cursor
        else
          replace_overwrite_at_cursor(ch)
        end
      else
        @status_message = nil
        typed = @waiting_proc.nil? # and not e.g. the name of a register
        maybe_expand_insert_abbreviation(key) if typed && pre_mode == :vi_insert
        pre_cursor = [@line_index, @byte_pointer]
        @reselected = false
        super
        # Reline moves the cursor back from the end of the line.
        move_cursor_to(*@last_visual[:last_end]) if @reselected && @visual_mode
        @modified = true if pre_buffer.changed?(@buffer_of_lines)
        align_closing_brace(key) if typed && pre_mode == :vi_insert
        track_insert_start(pre_cursor, pre_buffer) if pre_mode == :vi_insert
        note_wanted_column(key, pre_count) if typed && pre_mode == :vi_command && @vi_waiting_operator.nil?
        forget_wanted_column if pre_mode == :vi_insert && editing_mode_label == :vi_command
      end

      sync_current_buffer_lines
      reconcile_prompt_prefix
      capture_special_marks(pre_buffer, pre_mode, pre_undo_base)
      start_counted_insert(key, pre_count) if pre_mode == :vi_command && editing_mode_label == :vi_insert
      # Same skip as above: a bare `.` keystroke shouldn't update
      # last_change_keys — that would clobber the actual last change
      # we're trying to replay.
      freeze_change_if_settled(pre_buffer) unless unrecorded
      reconcile_modified_with_snapshot
      update_signature_popup(key, pre_mode)
      maybe_auto_complete_on_trigger(key)
    ensure
      expire_pending_register(register_before)
    end

    # A register prefix applies to a single command. Most commands consume
    # it, but Reline's own (`x`, `D`, motions) and cancelled operators don't,
    # and a leftover `"_` would silently discard the next yank.
    private def expire_pending_register(before)
      return if before.nil? || !@pending_register.equal?(before)
      return if @rvim_pending_op || @vi_arg || !@map_pending_keys.empty?
      return unless idle_for_recording?

      consume_pending_register
    end

    # After every update tick: if we've drifted back to the on-disk
    # view (typically via undo), drop @modified so `:q` doesn't warn.
    # Cheap: skip the full compare when @modified is already false.
    private def reconcile_modified_with_snapshot
      return unless @modified
      return unless @current_buffer&.matches_clean_snapshot?

      @modified = false
      @current_buffer.modified = false
    end

    # Auto-trigger signatureHelp on `(` and `,`; dismiss on `)` or any
    # mode change away from vi_insert. Runs AFTER super so the char
    # has already been inserted (cursor sits past the char), giving the
    # server the right position to compute the active parameter.
    private def update_signature_popup(key, _pre_mode)
      ch = key.char
      ch_str = ch.is_a?(Integer) ? ch.chr : ch.to_s

      if @signature_popup && editing_mode_label != :vi_insert
        @signature_popup = nil
        return
      end

      if @signature_popup && ch_str == ')'
        @signature_popup = nil
        return
      end

      if editing_mode_label == :vi_insert && (ch_str == '(' || ch_str == ',')
        lsp_show_signature_help(position_offset: -1)
      end
    rescue StandardError
      # Insert-mode auto-trigger must never crash the editor — swallow
      # any unexpected LSP / parse failure and keep typing usable.
      @signature_popup = nil
    end

    # Pop the completion menu automatically when the user types one
    # of the server's advertised trigger characters (e.g. `.`, `:`,
    # `@`) in insert mode. Skips when completion is already active
    # (so a popup doesn't re-trigger on every typed char) and uses
    # auto_insert: false so we don't surprise-insert a method name
    # onto a freshly typed `.`.
    private def maybe_auto_complete_on_trigger(key)
      return unless @settings.get(:lsp_enabled)
      return unless editing_mode_label == :vi_insert
      return if @completion_active

      buf = current_buffer
      return unless buf
      return unless lsp.respond_to?(:completion_trigger_characters)

      ch = key.char
      ch_str = ch.is_a?(Integer) ? ch.chr(Encoding::ASCII_8BIT) : ch.to_s
      return unless lsp.completion_trigger_characters(buf).include?(ch_str)

      start_completion(+1, auto_insert: false)
    rescue StandardError
      # Same insert-loop safety as update_signature_popup — never
      # let an LSP misbehavior take the editor down.
      cancel_completion
    end

    # Reline's move_undo_redo replaces @buffer_of_lines with a new array
    # reference. Our current_buffer.lines may still point to the old (now
    # mutated) array. Re-bind so the screen renders the same content the
    # editor logic sees.
    private def sync_current_buffer_lines
      return unless @current_buffer

      if @current_buffer.lines.object_id != @buffer_of_lines.object_id
        @current_buffer.lines = @buffer_of_lines
      end
    end

    # Telescope-style prompt buffers store the prefix (e.g. "> ") as
    # the leading bytes of line 0; real NeoVim's prompt-buffer type
    # treats those bytes as immutable. Reline doesn't know about that
    # contract — backspace at col 0..prefix.bytesize, or text inserted
    # before the prefix, would otherwise corrupt the picker's
    # _get_prompt() output. After every keystroke, restore the prefix
    # at the start of line 0 and snap byte_pointer past it.
    private def reconcile_prompt_prefix
      return unless @current_buffer

      prefix = @current_buffer.vars && @current_buffer.vars['_rvim_prompt_prefix']
      return if prefix.nil? || prefix.empty?

      line0 = (@buffer_of_lines[0] || '').to_s
      unless line0.start_with?(prefix)
        # Find how many leading chars of line0 already match a leading
        # substring of `prefix` — the user may have only backspaced
        # partway through the prefix. Drop those incomplete-prefix
        # chars and prepend the full prefix; everything past the
        # match point is treated as user text.
        match = 0
        match += 1 while match < line0.length && match < prefix.length && line0[match] == prefix[match]
        tail = line0[match..] || ''
        @buffer_of_lines[0] = String.new(prefix + tail, encoding: encoding)
        @current_buffer.lines = @buffer_of_lines
      end
      @byte_pointer = prefix.bytesize if @byte_pointer < prefix.bytesize && @line_index.zero?
    end

    MAXMAPDEPTH = 1000

    private def mapping_eligible?
      return false if @map_noremap_active
      return false if @replaying
      return false if @list_view
      return false if @waiting_proc
      return false if @rvim_text_object_pending
      return false if @rvim_visual_textobj_pending
      return false if @prompt_mode == :listing

      true
    end

    private def route_through_mappings(key)
      ch = key.char
      # Reline delivers ASCII keys as Integer codes (Reline::Key#char)
      # for the raw single-byte case and as String for multibyte input.
      # Mapping LHS strings are always Strings; coerce so an integer-
      # delivered "U" still consults the buffer-local keymap (lazy.nvim
      # / telescope register dozens of capital-letter buffer mappings).
      ch = ch.chr(Encoding::UTF_8) rescue ch.chr if ch.is_a?(Integer) && ch >= 0
      return :fall_through unless ch.is_a?(String) && ch.bytesize >= 1

      mode = current_mapping_mode
      return :fall_through if mode.nil?

      candidate = @map_pending_keys + ch
      result, mapping = chained_keymap_lookup(mode, candidate)

      case result
      when :exact
        @map_pending_keys = +''
        expand_mapping(mapping)
        :consumed
      when :prefix
        @map_pending_keys = candidate
        :consumed
      else
        if @map_pending_keys.empty?
          :fall_through
        else
          flush_pending_with(ch)
          :consumed
        end
      end
    end

    # Try the current buffer's local keymap before the global one.
    # An :exact in the buffer-local table wins over a possibly-still
    # :prefix global; conversely if local says :none we fall back to
    # global verbatim. When neither has an exact match but at least
    # one says :prefix, we keep collecting keys.
    private def chained_keymap_lookup(mode, candidate)
      local = @current_buffer&.keymap? ? @current_buffer.keymap : nil
      if local
        l_result, l_mapping = local.lookup(mode, candidate)
        return [l_result, l_mapping] if l_result == :exact
      end
      g_result, g_mapping = @keymap.lookup(mode, candidate)
      return [g_result, g_mapping] if g_result == :exact
      # Standalone ESC in insert mode is not a chord-prefix even though
      # \e[A / \e[B / \e[5~ etc. live in the table — Reline already
      # bundles escape sequences into a single multi-byte Key, so by
      # the time a standalone "\e" reaches us we know no more bytes
      # are coming. Treating it as :prefix and waiting (until the
      # next keystroke triggers flush_pending_with with map_noremap
      # active) defeats telescope-style <esc> mappings: Reline's
      # vi_command_mode transition fires but the buffer-local
      # callback never gets routed. Promote standalone \e to :none
      # so it falls through to Reline (insert → normal), and the
      # next ESC keystroke routes via :normal mode.
      if candidate == "\e" && mode == :insert
        return [:none, nil]
      end
      return [:prefix, nil] if g_result == :prefix
      return [:prefix, nil] if local && l_result == :prefix

      [:none, nil]
    end

    private def current_mapping_mode
      return :cmdline if @prompt_mode == :ex || @prompt_mode == :search_forward || @prompt_mode == :search_backward
      return :visual if @visual_mode
      return :op_pending if operator_pending?
      return :insert if editing_mode_label == :vi_insert

      :normal
    end

    private def flush_pending_with(current_char)
      sequence = @map_pending_keys + current_char
      @map_pending_keys = +''
      @map_noremap_active = true
      begin
        sequence.each_char do |c|
          dispatch_synthesized_key(c)
        end
      ensure
        @map_noremap_active = false
      end
    end

    private def expand_mapping(mapping)
      @map_recursion_depth += 1
      if @map_recursion_depth > MAXMAPDEPTH
        @status_message = 'E223: recursive mapping'
        @map_recursion_depth = 0
        @map_pending_keys = +''
        return
      end

      saved_status = @status_message if mapping.silent
      begin
        if mapping.callback
          command_undo_step { mapping.callback.call }
        elsif mapping.recursive
          Rvim::Keymap.each_key(mapping.rhs) { |k| dispatch_synthesized_key(k) }
        else
          @map_noremap_active = true
          begin
            Rvim::Keymap.each_key(mapping.rhs) { |k| dispatch_synthesized_key(k) }
          ensure
            @map_noremap_active = false
          end
        end
      ensure
        @map_recursion_depth -= 1
        @status_message = saved_status if mapping.silent
      end
    end

    private def dispatch_synthesized_key(ch)
      key = synthesize_key(ch)
      update(key) if key.method_symbol # or a special key that does nothing
    end

    # Feed one typed character as if it came from the terminal, resolving
    # its Reline binding for the current mode. A Key with a nil method
    # symbol is silently dropped (or raises) inside Reline, so anything
    # that replays keys (:normal, nvim_feedkeys) must go through here.
    def feed_key(ch)
      dispatch_synthesized_key(ch)
    end

    private def synthesize_key(ch)
      sym = nil
      bytes = ch.bytes
      if bytes.size == 1 || ch.match?(/\A#{Rvim::Keymap::SPECIAL_KEY}\z/o)
        result = @config.key_bindings.get(bytes)
        sym = case result
              when Symbol then result
              when Array then result.first
              end
      end
      # Mirror Reline::KeyStroke#expand: a single character with no
      # binding arrives as :ed_insert. A nil symbol instead makes Reline
      # raise TypeError from respond_to?(nil).
      sym ||= :ed_insert if ch.length == 1
      Reline::Key.new(ch, sym, false)
    end

    private def capture_special_marks(pre_buffer, pre_mode, pre_undo_base = nil)
      changed = pre_buffer.is_a?(Rvim::BufferSnapshot) ? pre_buffer.changed?(@buffer_of_lines) : pre_buffer != @buffer_of_lines
      if changed
        @last_change_pos = [@line_index, @byte_pointer]
        # Notify buffer listeners (nvim_buf_attach's on_lines). The
        # range covered is a coarse "everything from line 0 to the
        # new buffer size" — fine for the refilter-on-keystroke
        # pattern telescope-class plugins use.
        @current_buffer&.fire_lines_event(0, pre_buffer.size, @buffer_of_lines.size)
      end
      cur_mode = editing_mode_label
      if pre_mode == :vi_insert && cur_mode == :vi_command
        @change_ran = true
        @last_insert_pos = [@line_index, @byte_pointer]
        finalize_block_insert
        drop_untouched_auto_indent
        finish_counted_insert
        @replace_mode = false
        @replace_originals = nil
        collapse_undo_since(@insert_undo_base)
        @insert_undo_base = nil
        @autocommands&.fire(:insertleave, @filepath.to_s, self)
      elsif pre_mode == :vi_command && cur_mode == :vi_insert
        # Remember the undo history from before the command that started
        # the insert, so that on insert-leave its own change (`o`, `cw`)
        # and every keystroke collapse into a single undo step. Matches
        # vim/NeoVim's "one undo per insert session" UX.
        @insert_undo_base = pre_undo_base
        @insert_start = [@line_index, @byte_pointer]
        @autocommands&.fire(:insertenter, @filepath.to_s, self)
      end
    end

    INSERT_COMMANDS = %i[vi_insert vi_add vi_insert_at_bol vi_add_at_eol].freeze
    OPEN_LINE_COMMANDS = %i[rvim_open_below rvim_open_above].freeze

    # `3ihi<Esc>` inserts "hi" three times. Remember what surrounds the
    # cursor as the insert starts, so that the inserted text can be told
    # apart, and repeated, when it ends.
    private def start_counted_insert(key, count)
      @counted_insert = nil
      g_insert_count = @g_insert_count # gI: the count came before the `g`
      @g_insert_count = nil
      count = g_insert_count if g_insert_count
      return unless count && count > 1

      open_line = OPEN_LINE_COMMANDS.include?(key.method_symbol)
      return unless g_insert_count || open_line || @replace_mode || INSERT_COMMANDS.include?(key.method_symbol)

      # An opened line is repeated whole, including its indent.
      head, tail = split_line_at(@line_index, open_line ? 0 : @byte_pointer)
      tail = '' if open_line
      @counted_insert = {
        count: count,
        open_line: open_line,
        line: @line_index,
        head: head,
        tail: tail,
        lines_below: @buffer_of_lines.size - @line_index - 1,
      }
    end

    private def finish_counted_insert
      state = @counted_insert
      @counted_insert = nil
      return unless state
      return finish_counted_replace(state) if @replace_mode

      last_line = @buffer_of_lines.size - state[:lines_below] - 1
      return if last_line < state[:line]

      text = @buffer_of_lines[state[:line]..last_line].join("\n")
      return unless text.bytesize >= state[:head].bytesize + state[:tail].bytesize
      return unless text.start_with?(state[:head]) && text.end_with?(state[:tail])

      text = text.byteslice(state[:head].bytesize, text.bytesize - state[:head].bytesize - state[:tail].bytesize)
      stop = @buffer_of_lines[last_line].bytesize - state[:tail].bytesize
      # Esc has moved the cursor back by one. Anywhere else, the cursor was
      # moved during the insert, which drops the count.
      col = stop.positive? ? stop - Reline::Unicode.get_prev_mbchar_size(@buffer_of_lines[last_line], stop) : 0
      return unless [@line_index, @byte_pointer] == [last_line, col]

      text = "\n#{text}" if state[:open_line]
      return if text.empty?

      @byte_pointer = stop
      repeat_insert { insert_multiline_text(text * (state[:count] - 1)) }
    end

    # `3RX<Esc>` replaces three characters.
    private def finish_counted_replace(state)
      line = @buffer_of_lines[@line_index]
      return if @line_index < state[:line] || line.empty?

      # Esc has moved the cursor back onto the last typed character.
      stop = @byte_pointer + mbchar_size_forward(line, @byte_pointer)
      typed = @buffer_of_lines[state[:line]...@line_index].push(line.byteslice(0, stop)).join("\n")
      return unless typed.start_with?(state[:head])

      chars = typed.byteslice(state[:head].bytesize..).chars
      # They differ when the cursor was moved, which drops the count.
      return if chars.empty? || chars.count { |ch| ch != "\n" } != @replace_originals.size

      @byte_pointer = stop
      repeat_insert do
        (state[:count] - 1).times do
          chars.each { |ch| ch == "\n" ? insert_multiline_text(ch) : replace_overwrite_at_cursor(ch) }
        end
      end
    end

    private def repeat_insert
      size = @buffer_of_lines.size
      yield
      ed_prev_char(nil)
      @modified = true
      push_undo_redo(true)
      @current_buffer&.fire_lines_event(0, size, @buffer_of_lines.size)
    end

    # The undo history up to the current state. Kept as a copy, not an
    # index, because Reline drops the oldest entries of a long history.
    private def undo_base
      {
        buffer: @current_buffer,
        entries: @undo_redo_history[0..@undo_redo_index],
        newest: @undo_redo_history.last,
        cursor: @visual_mode ? visual_start : [@line_index, @byte_pointer],
      }
    end

    # Reline pushes an undo entry on every key that mutates the
    # buffer. Replace the entries pushed since `base` with just the
    # current state, so that undo jumps straight back to the state at
    # `base` and redo straight to this one.
    private def collapse_undo_since(base)
      return unless base && base[:buffer].equal?(@current_buffer)

      entries = base[:entries]
      return if @undo_redo_index < entries.size - 1 # went back past the base

      if @buffer_of_lines == entries.last.first
        return if @undo_redo_index == entries.size - 1

        @undo_redo_history = entries
      else
        @undo_redo_history = entries + [[@buffer_of_lines.dup, @byte_pointer, @line_index, base[:cursor]]]
        @undo_timestamps = (@undo_timestamps || []).first(entries.size)
        @undo_timestamps[entries.size] = Time.now
        @undo_redo_history.shift if @undo_redo_history.size > MAX_UNDO_REDO_HISTORY_SIZE
      end
      @undo_redo_index = @undo_redo_history.size - 1
    end

    # Run a block that replays keys through `update` from within a key
    # handler.
    private def as_one_undo_step
      base = undo_base
      yield
      collapse_undo_since(base)
      # The replayed keys have been recorded. Keep Reline from recording
      # them again for the key that started the replay, which would leave
      # an undo step that changes nothing.
      @restoring = true
    end

    # Record what a `:` command or a Lua mapping changes as one undo step.
    # Reline does that only for the keys it handles itself.
    private def command_undo_step
      base = undo_base
      yield
    ensure
      if @confirm_question
        @confirm_undo_base ||= base # :s///c goes on until the last answer
      else
        record_undo_step_since(base)
      end
    end

    private def record_undo_step_since(base)
      # :undo and :redo ask for the current key not to be recorded.
      @restoring = false
      return unless base[:buffer].equal?(@current_buffer)

      if !@undo_redo_history.last.equal?(base[:newest])
        collapse_undo_since(base) # steps recorded by e.g. :normal
      elsif @undo_redo_history[@undo_redo_index].first != @buffer_of_lines
        push_undo_redo(true)
      end
    end

    # Expand the abbreviation in front of the cursor when key ends it, before
    # the key itself is handled. Esc and Enter end it too.
    private def maybe_expand_insert_abbreviation(key)
      return if @abbreviations.nil? || @abbreviations.empty?(:insert)

      ch = charify(key.char)
      return unless word_terminator?(ch)
      return if ["\x7F", "\b"].include?(ch) || (ch == "\t" && @settings.get(:expandtab))

      # Only text that was typed now counts, not what was there before.
      line = current_line
      from = @insert_start&.first == @line_index ? [@insert_start.last, @byte_pointer].min : 0
      typed = line.byteslice(from, line.bytesize - from)
      word_start, word_end, entry = @abbreviations.find(typed, @byte_pointer - from, :insert, symbols: ["\e", "\r"].include?(ch))
      return unless entry

      word_start += from
      word_end += from
      rest = line.byteslice(word_end, line.bytesize - word_end)
      text = entry.rhs
      text = '' if text.match?(/[\x00-\x1F\x7F]/) # keys such as <CR>: typed below
      @buffer_of_lines[@line_index] = String.new(line.byteslice(0, word_start) + text + rest, encoding: encoding)
      @byte_pointer = word_start + text.bytesize
      @modified = true
      type_abbreviation(entry) if text != entry.rhs
    end

    private def type_abbreviation(entry)
      replaying = @replaying
      @replaying = true # only the keys that the user typed are recorded
      expand_mapping(Rvim::Keymap::Mapping.new(rhs: entry.rhs, recursive: false))
    ensure
      @replaying = replaying
    end

    # Where the text typed in this insert begins: at the cursor, once it is
    # moved or goes back beyond the beginning.
    private def track_insert_start(before, pre_buffer)
      cursor = [@line_index, @byte_pointer]
      moved = cursor != before && !pre_buffer.changed?(@buffer_of_lines)
      @insert_start = cursor if @insert_start.nil? || moved || (cursor <=> @insert_start).negative?
    end

    private def word_terminator?(ch_str)
      return false if ch_str.empty?

      %i[space punct].include?(word_class(ch_str, false))
    end

    def expand_abbreviation_in_buffer(buf, mode)
      return buf if @abbreviations.nil? || @abbreviations.empty?(mode)

      detection = @abbreviations.detect(buf, buf.bytesize, mode)
      return buf unless detection

      word_start, word_end, entry = detection
      head = buf.byteslice(0, word_start) || +''
      tail = buf.byteslice(word_end, buf.bytesize - word_end) || +''
      head + entry.rhs + tail
    end

    private def replace_mode_self_insert?(key)
      ch = key.char
      return false if ch.nil?

      ch_str = ch.is_a?(Integer) ? ch.chr : ch.to_s
      return true if ch_str == "\b" || ch_str == "\x7F"

      # Single printable char (not Esc, not control except handled bsp).
      ch_str.bytes.size >= 1 && (ch_str.bytes.first >= 0x20 && ch_str.bytes.first != 0x7F)
    end

    attr_reader :replace_mode

    private def idle_for_recording?
      @prompt_mode.nil? &&
        @visual_mode.nil? &&
        @vi_waiting_operator.nil? &&
        @rvim_text_object_pending.nil? &&
        @waiting_proc.nil? &&
        editing_mode_label == :vi_command
    end

    private def dot_replay_key?(key)
      # After a prefix such as `f` or `r`, the `.` is just a character.
      key && key.method_symbol == :rvim_dot && @waiting_proc.nil? && editing_mode_label == :vi_command
    end

    private def record_change_key(key, was_idle, snapshot = nil)
      if was_idle
        @change_keys = [key]
        @change_visual_lines = nil
        @change_ran = false
        @change_buffer_snapshot = snapshot || Rvim::BufferSnapshot.new(@buffer_of_lines)
      else
        @change_keys << key
      end
    end

    private def freeze_change_if_settled(_pre_buffer)
      return unless idle_for_recording?
      return if @change_buffer_snapshot.nil?
      # `rb` on a "b" can be repeated, too.
      return unless @change_ran || @change_buffer_snapshot.changed?(@buffer_of_lines)

      @last_change_keys = @change_keys.dup
      @last_change_visual_lines = @change_visual_lines
      @change_keys = []
      @change_buffer_snapshot = nil
    end

    # `.` doesn't repeat `:` commands, but the last change before them.
    private def forget_change_being_recorded
      @change_buffer_snapshot = nil
    end

    private def record_macro_key(key)
      return unless @recording_macro
      return if key.char == 'q' # the terminator stops recording rather than being captured

      @macro_keys << key
    end

    attr_reader :last_change_keys, :recording_macro

    private def rvim_register_prefix(key, arg: nil)
      @waiting_proc = lambda do |reg_key, _sym|
        @waiting_proc = nil
        ch = reg_key.is_a?(Integer) ? reg_key.chr : reg_key.to_s
        if ch =~ /\A[a-zA-Z0-9"+*%_:-]\z/
          @pending_register = ch
          @count_before_register = arg
        end
      end
    end

    # In `2"ap` the count is for the `p`. In `2"a3x` the two multiply.
    private def apply_count_before_register(key)
      return unless @count_before_register && @waiting_proc.nil?
      return if charify(key.char).match?(@vi_arg ? /\A\d\z/ : /\A[1-9]\z/)

      @vi_arg = @count_before_register * [@vi_arg.to_i, 1].max unless key.char == "\e"
      @count_before_register = nil
    end

    private def rvim_mark_prefix(key)
      @waiting_proc = lambda do |reg_key, _sym|
        @waiting_proc = nil
        ch = charify(reg_key)
        if ch =~ /\A[A-Z]\z/
          @global_marks.set(ch, @current_buffer&.id, @line_index, @byte_pointer)
        else
          @marks.set(ch, @line_index, @byte_pointer)
        end
      end
    end

    def global_mark(name)
      entry = @global_marks.get(name)
      return nil unless entry

      buffer_id, line, col = entry
      [buffer_id, line, col]
    end

    private def rvim_mark_jump_line(key)
      @waiting_proc = lambda do |reg_key, _sym|
        @waiting_proc = nil
        jump_to_mark(charify(reg_key), line_only: true)
      end
    end

    private def rvim_mark_jump_exact(key)
      @waiting_proc = lambda do |reg_key, _sym|
        @waiting_proc = nil
        jump_to_mark(charify(reg_key), line_only: false)
      end
    end

    private def jump_to_mark(name, line_only:)
      pos = @marks.get(name, self)
      return unless pos

      line, col, target_buffer = if pos.size == 3
                                   bid, l, c = pos
                                   [l, c, @buffers[bid]]
                                 else
                                   [pos[0], pos[1], nil]
                                 end

      push_jump
      if target_buffer && target_buffer != @current_buffer
        swap_to_buffer(target_buffer)
      end

      if line_only
        line_text = @buffer_of_lines[line] || ''
        col = first_non_whitespace_col(line_text)
      end
      move_cursor_to(line, col)
    end

    private def charify(key)
      key.is_a?(Integer) ? key.chr : key.to_s
    end

    private def first_non_whitespace_col(line)
      i = 0
      i += 1 while i < line.bytesize && (line.byteslice(i, 1) == ' ' || line.byteslice(i, 1) == "\t")
      i
    end

    # Go to the first non-blank of a line or, without 'startofline', keep the
    # screen column, by default the one where the operator was started.
    def move_cursor_to_line(line_index, column = @operator_column || 0)
      @line_index = line_index.clamp(0, @buffer_of_lines.size - 1)
      if @settings.get(:startofline)
        move_to_first_nonblank
        forget_wanted_column
      else
        calculate_nearest_cursor(column)
        keep_wanted_column(column)
      end
    end

    private def sol_byte_for(line_index)
      return 0 unless @settings.get(:startofline)

      line = @buffer_of_lines[line_index] || ''
      first_non_whitespace_col(line)
    end

    private def rvim_jump_back(key, arg: 1)
      arg.times do
        if @jump_index == @jump_list.size
          # First Ctrl-O from the tip: record current position so Ctrl-I can return.
          @jump_list << [@line_index, @byte_pointer]
        end
        break if @jump_index <= 0

        @jump_index -= 1
        line, col = @jump_list[@jump_index]
        @line_index = line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
        target = @buffer_of_lines[@line_index] || ''
        @byte_pointer = col.clamp(0, target.bytesize)
      end
    end

    private def rvim_jump_forward(key, arg: 1)
      arg.times do
        break if @jump_index >= @jump_list.size - 1

        @jump_index += 1
        line, col = @jump_list[@jump_index]
        @line_index = line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
        target = @buffer_of_lines[@line_index] || ''
        @byte_pointer = col.clamp(0, target.bytesize)
      end
    end

    JUMP_LIST_LIMIT = 100

    def push_jump(line = @line_index, col = @byte_pointer)
      @jump_list = @jump_list.first(@jump_index) if @jump_index < @jump_list.size
      @jump_list << [line, col]
      @jump_list.shift if @jump_list.size > JUMP_LIST_LIMIT
      @jump_index = @jump_list.size
    end

    attr_reader :jump_list, :jump_index

    # Special-mark hooks (Stage 5 fills these in).
    def previous_jump_position
      return nil if @jump_index <= 0

      @jump_list[@jump_index - 1]
    end

    attr_reader :last_change_pos, :last_insert_pos

    def last_yank_range_start
      @last_yank_range&.dig(:start)
    end

    def last_yank_range_end
      @last_yank_range&.dig(:end)
    end

    def visual_position(name)
      return nil unless @last_visual

      name == '<' ? @last_visual[:anchor] : @last_visual[:last_end]
    end

    private def rvim_q_prefix(key)
      if @recording_macro
        name = @recording_macro
        @macros[name] = @macro_keys.dup
        @recording_macro = nil
        @macro_keys = []
        @status_message = "Recorded into @#{name}"
      else
        @waiting_proc = lambda do |reg_key, _sym|
          @waiting_proc = nil
          ch = reg_key.is_a?(Integer) ? reg_key.chr : reg_key.to_s
          if ch =~ /\A[a-z]\z/
            @recording_macro = ch
            @macro_keys = []
            @status_message = "Recording @#{ch}"
          end
        end
      end
    end

    private def rvim_at_prefix(key, arg: 1)
      count = arg
      @waiting_proc = lambda do |reg_key, _sym|
        @waiting_proc = nil
        ch = reg_key.is_a?(Integer) ? reg_key.chr : reg_key.to_s
        target = ch == '@' ? @last_macro_register : ch
        if target == ':'
          @last_macro_register = target
          repeat_ex_command(count) unless @repeating_ex_command # as in `:normal @:`
          next
        end
        keys = @macros[target]
        next unless keys && !keys.empty?

        @last_macro_register = target
        @replaying = true
        saved_arg = @vi_arg
        @vi_arg = nil
        as_one_undo_step { count.times { keys.each { |k| update(k) } } }
        @vi_arg = saved_arg
        @replaying = false
      end
    end

    # @: runs the last `:` command again.
    private def repeat_ex_command(count)
      parsed = Rvim::Command.parse(@ex_history.last) if @ex_history.last
      unless parsed
        @status_message = 'E30: No previous command line'
        return
      end

      @vi_arg = nil
      @repeating_ex_command = true
      command_undo_step do
        count.times do
          Rvim::Command.execute(self, parsed)
          break if @confirm_question
        end
      end
      @restoring = true # already recorded, see as_one_undo_step
      forget_change_being_recorded
    ensure
      @repeating_ex_command = false
    end

    private def rvim_dot(key, arg: 1)
      return if @last_change_keys.empty?
      count = arg
      keys = @last_change_keys.dup
      if @vi_arg && replace_recorded_count(keys, count)
        @last_change_keys = keys.dup
        count = 1
      end
      return @vi_arg = nil unless enough_lines_to_repeat?(keys)

      @replaying = true
      @vi_arg = nil # don't double-apply the count to each replayed key
      as_one_undo_step { count.times { keys.each { |k| update(k) } } }
    ensure
      @replaying = false
    end

    # A change of selected lines needs as many lines again. With a count, as
    # in `2Vd`, that is a multiple of the last selection.
    private def enough_lines_to_repeat?(keys)
      return true unless @last_change_visual_lines

      count = keys.map { |k| charify(k.char) }.take_while { |ch| ch.match?(/\d/) }.join.to_i
      size = @last_visual_size
      within_line = size[:mode] == :char && size[:lines] == 1 # so the count is one of characters
      lines = count.zero? || within_line ? @last_change_visual_lines : size[:lines] * count
      @line_index + lines <= @buffer_of_lines.size
    end

    # Commands that take a count themselves, so `3.` can run them once with
    # that count. Others are replayed 3 times.
    COUNTED_CHANGES = %w[x X D C p P J ~ r s S d c < > ! i a I A o O R gI gJ gu gU g~ g? v V].push("\x16").freeze

    OPERATOR_KEYS = %w[d c < > ! gu gU g~ g?].freeze

    # A count given to `.` replaces the recorded one: turn `"a3x` into `"a2x`.
    # Returns false, leaving keys alone, when the change takes no count.
    private def replace_recorded_count(keys, count)
      command = 0
      registers = []
      while keys[command] && (prefix = charify(keys[command].char)).match?(/\A["\d]\z/)
        registers.concat(keys[command, 2]) if prefix == '"'
        command += prefix == '"' ? 2 : 1
      end
      return false unless keys[command]

      name = charify(keys[command].char)
      name += charify(keys[command + 1].char) if name == 'g' && keys[command + 1]
      return false unless COUNTED_CHANGES.include?(name)

      # The new count also replaces one given to the motion, as in `d2w`.
      motion = command + name.size
      if OPERATOR_KEYS.include?(name) && keys[motion] && charify(keys[motion].char).match?(/\A[1-9]\z/)
        keys.delete_at(motion) while keys[motion] && charify(keys[motion].char).match?(/\A\d\z/)
      end
      keys[0...command] = registers + count.to_s.chars.map { |digit| synthesize_key(digit) }
      true
    end

    private def operator_pending?
      !@vi_waiting_operator.nil?
    end

    private def text_object_prefix?(key)
      key.char == 'i' || key.char == 'a'
    end

    private def consume_visual_text_object_key(key)
      inclusive = @rvim_visual_textobj_pending == :around
      @rvim_visual_textobj_pending = nil
      count = @text_object_count
      return if key.char == "\e"

      cursor = [@line_index, @byte_pointer]
      extending = (@visual_anchor <=> cursor).negative?
      return if extending && extend_visual_by_text_object(key, inclusive, count)

      range = Rvim::TextObject.find(key.char, self, inclusive: inclusive, count: count)
      # A block that is selected already: take the one around it.
      if extending && range && [range.start_line, range.start_col] == @visual_anchor && [range.end_line, range.end_col] == cursor
        range = Rvim::TextObject.find(key.char, self, inclusive: inclusive, count: count + 1)
      end
      return unless range

      @visual_anchor = [range.start_line, range.start_col]
      move_cursor_to(range.end_line, range.end_col)
      @visual_mode = range.linewise? ? :line : :char
    end

    # Words, or paragraphs, after several characters, or lines, are selected
    # already: add the ones that follow.
    private def extend_visual_by_text_object(key, inclusive, count)
      cursor = [@line_index, @byte_pointer]
      case charify(key.char)
      when 'w', 'W'
        return false unless @visual_mode == :char

        following = move_by_characters(cursor, 1)
      when 'p'
        return false unless @visual_mode == :line && @visual_anchor[0] < @line_index

        following = [[@line_index + 1, @buffer_of_lines.size - 1].min, 0]
      else
        return false
      end
      return true if following == cursor || following[0] == cursor[0] && @visual_mode == :line

      move_cursor_to(*following)
      range = Rvim::TextObject.find(key.char, self, inclusive: inclusive, count: count)
      move_cursor_to(*(range ? [range.end_line, range.end_col] : cursor))
      true
    end

    private def consume_text_object_key(key)
      inclusive = @rvim_text_object_pending == :around
      @rvim_text_object_pending = nil

      if key.char == "\e"
        # Cancel the operator silently.
        @vi_waiting_operator = nil
        @vi_waiting_operator_arg = nil
        return
      end

      range = Rvim::TextObject.find(key.char, self, inclusive: inclusive, count: @text_object_count)
      range = force_kind(range) if range
      if range.nil? && current_line.empty? && @vi_waiting_operator == :vi_change_meta_confirm && %w[w W].include?(key.char)
        @config.editing_mode = :vi_insert # ciw on an empty line
      elsif range
        before = @buffer_of_lines.map(&:dup)
        apply_pending_operator_to_range(range)
        if @buffer_of_lines != before
          @modified = true
          push_undo_redo(true) # Reline's input_key was bypassed
        end
      end

      @vi_waiting_operator = nil
      @vi_waiting_operator_arg = nil
    end

    private def apply_pending_operator_to_range(sel)
      if @vi_waiting_operator == :vi_delete_meta_confirm && sel.charwise?
        ends = [[sel.start_line, sel.start_col], [sel.end_line, sel.end_col]]
        sel = Rvim::Selection.from(:line, *ends, @buffer_of_lines) if all_text_of_lines?(*ends)
      end
      case @vi_waiting_operator
      when :vi_delete_meta_confirm
        Rvim::Operations.delete(self, sel)
      when :vi_change_meta_confirm
        Rvim::Operations.change(self, sel)
      when :vi_yank_confirm
        Rvim::Operations.yank(self, sel)
      when :vi_comment_confirm
        Rvim::Operations.toggle_comment(self, sel)
        @modified = true
      when :rvim_shift_right_confirm, :rvim_shift_left_confirm
        Rvim::Operations.shift_range(self, sel.start_line, sel.end_line, @vi_waiting_operator == :rvim_shift_right_confirm ? 1 : -1)
        @modified = true
      when *CASE_OPERATORS.keys
        apply_case_to_range(@vi_waiting_operator, sel)
      end
    end

    def selection
      return nil unless @visual_mode

      Rvim::Selection.from(
        @visual_mode,
        @visual_anchor,
        [@line_index, @byte_pointer],
        @buffer_of_lines,
        tabstop: tab_columns,
        to_eol: @visual_to_eol,
        line_break: true,
      )
    end

    # Where undo puts the cursor after a change to the selection.
    private def visual_start
      sel = selection
      return [sel.start_line, sel.start_col] if sel.blockwise?

      [@visual_anchor, [@line_index, @byte_pointer]].min
    end

    def tab_columns
      ts = @settings.get(:tabstop).to_i
      ts.positive? ? ts : 8
    end

    # What fills the screen columns from...to: tabs as far as possible or,
    # with 'expandtab', only spaces.
    def blanks_between(from, to, tabstop = tab_columns)
      first_stop = (from / tabstop + 1) * tabstop
      return ' ' * (to - from) if @settings.get(:expandtab) || to < first_stop

      tabs, spaces = (to - first_stop).divmod(tabstop)
      "\t" * (tabs + 1) + ' ' * spaces
    end

    # Insert text at a screen column. A tab there is split into spaces, a
    # wide character is moved to the right. Short lines are extended.
    private def insert_at_column(line, vcol, text)
      cells = Rvim::Selection.cells(line, tab_columns)
      split = cells.find { |c| c.vcol < vcol && vcol <= c.end_vcol }
      if split
        rest = line.byteslice(split.byte, line.bytesize - split.byte)
        rest = ' ' * (split.end_vcol + 1 - vcol) + rest[1..] if split.text == "\t"
        head = line.byteslice(0, split.byte) + ' ' * (vcol - split.vcol)
      else
        at = cells.find { |c| c.vcol >= vcol }&.byte || line.bytesize
        head = line.byteslice(0, at) + ' ' * [vcol - cells.sum(&:width), 0].max
        rest = line.byteslice(at, line.bytesize - at)
      end
      String.new(head + text + rest, encoding: encoding)
    end

    # Returns true if the key was fully handled and update should not call super.
    # NeoVim allows the cursor to sit one past the last char of the line in
    # visual character mode (so $ extends the selection through the newline
    # position). Reline's vi-mode dispatch unconditionally clamps the cursor
    # back onto the last byte after every command. Undo that clamp for the
    # specific commands where vim's visual mode keeps the cursor at EOL.
    private def extend_visual_cursor_past_eol_if(key)
      return unless @visual_mode == :char || @visual_mode == :block

      dollar = charify(key.char) == '$'
      # After `$` the selection reaches to the end of any line that the
      # cursor is moved to, or of every line of a block, until the cursor is
      # moved horizontally.
      @visual_to_eol = dollar || (@visual_to_eol && (@vi_arg || vertical_motion?(key) || stays_at_eol?(key)))
      past_eol = past_short_line?(key)
      past_eol ||= @past_eol_motion
      @past_eol_motion = false
      return unless dollar || @visual_to_eol || past_eol

      line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = line.bytesize
      keep_wanted_column(@want_column) if past_eol
    end

    # `l` can't move further, and `"a` doesn't move.
    private def stays_at_eol?(key)
      @visual_mode == :char && (%w[l "].include?(charify(key.char)) || @pending_register)
    end

    # j or k went to a line that ends before the column they are keeping.
    # Staying on its last character would widen a block to the left, and leave
    # the line break out of a charwise selection.
    private def past_short_line?(key)
      return false unless @want_column && Rvim::Selection.width(current_line, tab_columns) <= @want_column
      return true if @last_vertical_pos == [@line_index, @byte_pointer]

      # Already there, and the key was a digit or a motion that can't move
      # further. Reline puts the cursor back on the last character.
      stays = @vi_arg || charify(key.char) == 'l' || vertical_motion?(key)
      stays && @last_vertical_pos == [@line_index, current_line.bytesize]
    end

    private def vertical_motion?(key)
      %w[j k G].include?(charify(key.char)) || %i[ed_next_history ed_prev_history rvim_next_line rvim_prev_line].include?(key.method_symbol)
    end

    # The count typed before a command in visual mode.
    private def visual_count
      count = [@vi_arg.to_i, 1].max
      @vi_arg = nil
      count
    end

    # Commands that apply to whole lines, and what they do with them.
    VISUAL_LINE_COMMANDS = { 'D' => 'd', 'X' => 'd', 'Y' => 'y', 'C' => 'c', 'S' => 'c', 'R' => 'c' }.freeze

    # A block stays one, except for S and R. D and C extend it to the end of
    # its lines.
    private def run_visual_line_command(key)
      mode = @visual_mode
      if mode == :block && !%w[S R].include?(key.char)
        @visual_to_eol = true if %w[D C].include?(key.char)
      else
        @visual_mode = :line
      end
      intercept_visual_key(Reline::Key.new(VISUAL_LINE_COMMANDS[key.char], key.method_symbol, false))
      @last_visual[:mode] = mode # for gv
      true
    end

    private def intercept_visual_key(key)
      @operator_column = wanted_column
      ch = key.char
      sym = key.method_symbol
      if ch == "\e"
        exit_visual
        return true
      end
      case sym
      when :rvim_visual_char then switch_visual_mode(:char); return true
      when :rvim_visual_line then switch_visual_mode(:line); return true
      when :rvim_visual_block then switch_visual_mode(:block); return true
      end
      if @rvim_visual_textobj_pending
        consume_visual_text_object_key(key)
        return true
      end

      if @rvim_visual_g_pending
        @rvim_visual_g_pending = false
        case ch
        when 'c'
          sel = selection
          if sel
            Rvim::Operations.toggle_comment(self, sel)
            @modified = true
          end
          exit_visual
          return true
        when 'j', 'k'
          # gj / gk in visual mode: rvim doesn't track display lines
          # vs buffer lines (no soft-wrap motion model yet), so collapse
          # to the buffer-line equivalent and let super extend the
          # selection through Reline's normal j/k handler.
          return false
        when 'v'
          # gv — reselect last visual region. Already implemented for
          # normal mode; in visual we re-use it (matches vim).
          reselect_last_visual
          return true
        when 'J'
          join_visual_selection(spaces: false)
          return true
        when 'g'
          # gg in visual: jump to top, extend selection.
          push_jump
          move_cursor_to_line(0, wanted_column)
          return true
        when '_', 'e', 'E', '0', '^', 'm', '$'
          rvim_g_prefix(key, arg: visual_count)
          @waiting_proc.call(ch, nil)
          return true
        when *CASE_OPERATORS.values
          apply_case_to_range(CASE_OPERATORS.key(ch), selection)
          exit_visual
          return true
        end
        # Unknown g{x} sequence: don't swallow the second key. Let
        # the regular visual dispatch see it so e.g. `gG` falls
        # through to whatever's bound.
        return false
      end

      return run_visual_line_command(key) if VISUAL_LINE_COMMANDS.key?(ch)

      case ch
      when 'g'
        @rvim_visual_g_pending = true
        return true
      when ':'
        exit_visual
        @prompt_mode = :ex
        @prompt_buffer = +"'<,'>"
        @status_message = nil
        return true
      when 'i', 'a'
        @rvim_visual_textobj_pending = (ch == 'a' ? :around : :inner)
        @text_object_count = visual_count
        return true
      when 'o'
        if @visual_anchor
          new_anchor = [@line_index, @byte_pointer]
          al, ac = @visual_anchor
          move_cursor_to(al, ac)
          @visual_anchor = new_anchor
          @visual_to_eol = false
        end
        return true
      when 'y'
        cursor = [@line_index, @byte_pointer]
        sel = selection
        Rvim::Operations.yank(self, sel) if sel
        # Lines that were selected upwards: the cursor is at their start.
        move_cursor_to(*cursor) if @visual_mode == :line && cursor[0] < @visual_anchor[0]
        exit_visual
        return true
      when 'd', 'x'
        sel = selection
        if sel
          Rvim::Operations.delete(self, sel)
          @modified = true
        end
        exit_visual
        return true
      when 'p', 'P'
        paste_over_selection(keep_register: ch == 'P')
        return true
      when 'r'
        @vi_arg = nil # visual `r` takes no count
        @waiting_proc = lambda do |k, _sym|
          @waiting_proc = nil
          replace_selection(charify(k)) unless charify(k) == "\e"
        end
        return true
      when 'c', 's'
        sel = selection
        if sel
          Rvim::Operations.change(self, sel)
          repeat_insert_on_block(sel, vcol: sel.start_vcol) if sel.blockwise?
          @modified = true
        end
        exit_visual
        return true
      when 'J'
        join_visual_selection(spaces: true)
        return true
      when 'I', 'A'
        sel = selection
        return true unless sel

        if @visual_mode == :block
          start_block_insert(sel, append: ch == 'A')
        else
          start_line = sel.start_line
          col = ch == 'I' ? sol_byte_for(start_line) : (@buffer_of_lines[start_line] || '').bytesize
          exit_visual
          @line_index = start_line
          @byte_pointer = col
          @config.editing_mode = :vi_insert
        end
        return true
      when '>'
        sel = selection
        if sel
          Rvim::Operations.shift_right(self, sel, count: visual_count)
          @modified = true
        end
        exit_visual
        return true
      when '<'
        sel = selection
        if sel
          Rvim::Operations.shift_left(self, sel, count: visual_count)
          @modified = true
        end
        exit_visual
        return true
      when '~'
        sel = selection
        if sel
          Rvim::Operations.toggle_case(self, sel)
          @modified = true
        end
        exit_visual
        return true
      when 'u'
        sel = selection
        if sel
          Rvim::Operations.lowercase(self, sel)
          @modified = true
        end
        exit_visual
        return true
      when 'U'
        sel = selection
        if sel
          Rvim::Operations.uppercase(self, sel)
          @modified = true
        end
        exit_visual
        return true
      when 'z'
        sel = selection
        exit_visual
        if sel
          start_line = sel.start_line
          end_line = sel.end_line
          @waiting_proc = lambda do |k, _sym|
            @waiting_proc = nil
            ch2 = k.is_a?(Integer) ? k.chr : k.to_s
            create_fold_over(start_line, end_line) if ch2 == 'f'
          end
        end
        return true
      when '!'
        sel = selection
        exit_visual
        if sel
          start_filter_prompt(sel.start_line, sel.end_line)
        end
        return true
      end
      false
    end

    def config
      @config
    end

    # "% and ": can only be read. Commands that would write to them fail.
    def register_writable?
      return true unless %w[% :].include?(@pending_register)

      @status_message = "E354: Invalid register name: #{@pending_register}"
      consume_pending_register
      false
    end

    def write_register(text, kind, register: nil)
      name = register || '"'
      return if name == '_' # black hole

      if name == '+' || name == '*'
        write_system_clipboard(text, kind)
      end
      if name == '%' || name == ':' # read-only
        @status_message = "E354: Invalid register name: #{name}"
        return
      end
      @registers.write(name, text, kind)
      # When 'clipboard' includes 'unnamedplus', mirror unnamed yanks to the
      # system clipboard register too.
      if register.nil? && @settings.get(:clipboard).to_s.split(',').include?('unnamedplus')
        write_system_clipboard(text, kind)
      end
    end

    # The system clipboard holds plain text only. Remember what we put
    # there, to know whether it was a block, lines or characters.
    private def write_system_clipboard(text, kind)
      plain = clipboard_text_for(text, kind)
      @clipboard_entry = { plain: plain, entry: Rvim::RegisterEntry.new(text, kind) }
      Rvim::SystemClipboard.write(plain)
    end

    private def read_system_clipboard
      text = Rvim::SystemClipboard.read.to_s
      return @clipboard_entry[:entry].dup if @clipboard_entry && @clipboard_entry[:plain] == text

      # Copied by another program.
      Rvim::RegisterEntry.new(text.chomp, text.end_with?("\n") ? :line : :char)
    end

    # Linewise yanks (yy / Y / dd / cc / etc.) carry the line break
    # in the system clipboard so an external paste lands on its own
    # line — matches NeoVim. Internal registers still store the
    # plain text (no trailing newline) since our paste_lines_* code
    # treats split("\n", -1) terminators as extra blank lines.
    private def clipboard_text_for(text, kind)
      str = text.is_a?(Array) ? text.join("\n") : text.to_s
      str += "\n" if kind == :line && !str.end_with?("\n")
      str
    end

    def read_register(name = nil)
      n = name || '"'
      if n == '+' || n == '*' || (name.nil? && clipboard_aliases_unnamed?)
        # Vim's `clipboard=unnamedplus` aliases the unnamed register (`"`)
        # to the system clipboard for both write AND read, so `p` pastes
        # whatever was last copied externally.
        return read_system_clipboard
      end
      if n == '%'
        return Rvim::RegisterEntry.new(@filepath.to_s, :char)
      end
      if n == ':' # the last `:` command
        return Rvim::RegisterEntry.new(@ex_history.last.to_s, :char)
      end
      @registers.read(n)
    end

    private def clipboard_aliases_unnamed?
      cb = @settings.get(:clipboard).to_s.split(',')
      cb.include?('unnamedplus') || cb.include?('unnamed')
    end

    # Used by every operator (yank/delete/change) to record captured text.
    # Routes to @pending_register if set, else to the unnamed register, and
    # updates numbered registers ("0 on yank, "1-"9 ring on delete/change).
    # Also records the last yank/change region for the '[' and ']' marks.
    def set_clipboard(content, kind, op: :yank)
      forget_wanted_column
      write_register(content, kind, register: @pending_register)
      case (op unless @pending_register == '_')
      when :yank
        @registers.write_yank_history(content, kind)
      when :delete, :change
        record_deleted_text(content, kind)
      end
      # Record region: cursor at this point is the start of the affected area
      # (operators move the cursor to the start). We approximate end with the
      # same point — refined when we have explicit region tracking.
      @last_yank_range = {
        start: [@line_index, @byte_pointer],
        end: [@line_index, @byte_pointer],
      }
      consume_pending_register
    end

    # Deletes that these motions made go to "1 even if they are small.
    BIG_DELETE_MOTIONS = %w[% ( ) ` / ? n N { }].freeze

    private def record_deleted_text(text, kind)
      several_lines = kind == :line || (text.is_a?(Array) ? text.size > 1 : text.include?("\n"))
      if several_lines || BIG_DELETE_MOTIONS.include?(@delete_motion)
        @registers.write_delete_history(text, kind)
      end
      return if several_lines || @pending_register

      @registers.write_small_delete(Array(text).join)
    end

    def move_cursor_to(line, byte)
      @line_index = line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      target = @buffer_of_lines[@line_index] || ''
      @byte_pointer = byte.clamp(0, target.bytesize)
    end

    private def switch_visual_mode(mode)
      if @visual_mode == mode
        exit_visual
      else
        @visual_mode = mode
        @visual_to_eol = false
        @visual_anchor ||= [@line_index, @byte_pointer]
      end
    end

    private def enter_visual(mode)
      @visual_mode = mode
      @visual_to_eol = mode == :block && wanted_column == Float::INFINITY # `$` was typed before
      @visual_anchor = [@line_index, @byte_pointer]
    end

    private def exit_visual
      forget_wanted_column
      if @visual_mode && @visual_anchor
        @last_visual = {
          mode: @visual_mode,
          anchor: @visual_anchor.dup,
          last_end: [@line_index, @byte_pointer],
          to_eol: @visual_to_eol,
        }
      end
      @visual_to_eol = false
      @visual_mode = nil
      @visual_anchor = nil
    end

    # Keys that leave visual mode without operating on the selection.
    VISUAL_END_KEYS = ["\e", 'v', 'V', "\x16"].freeze

    private def selection_size
      sel = selection
      if sel.blockwise?
        return { mode: :block, lines: sel.end_line - sel.start_line + 1, to_eol: @visual_to_eol,
                 width: @visual_to_eol ? 1 : sel.end_vcol - sel.start_vcol + 1 }
      end

      last = @buffer_of_lines[sel.end_line] || ''
      # The width is in characters: from the start of the selection or, when
      # it is charwise and spans lines, from the start of its last line.
      from = sel.charwise? && sel.start_line != sel.end_line ? 0 : sel.start_col
      {
        mode: sel.mode,
        lines: sel.end_line - sel.start_line + 1,
        width: last.byteslice(from, [sel.end_col - from, 0].max).to_s.length + 1,
        to_eol: !current_line.empty? && @byte_pointer >= current_line.bytesize,
      }
    end

    # `[count]v`: select [count] times the area of the last visual
    # operation or, when there was none, [count] characters or lines.
    private def enter_counted_visual(mode)
      count = @vi_arg
      return enter_visual(mode) unless count

      size = @last_visual_size || { mode: mode, lines: 1, width: 1 }
      enter_visual(size[:mode])
      return extend_block(size, count) if size[:mode] == :block

      several_lines = size[:lines] > 1 && size[:mode] == :char
      lines = size[:mode] == :char && !several_lines ? 1 : size[:lines] * count
      width = several_lines ? size[:width] : size[:width] * count
      from = several_lines ? 0 : @byte_pointer
      @line_index = [@line_index + lines - 1, @buffer_of_lines.size - 1].min
      return if size[:mode] == :line

      line = @buffer_of_lines[@line_index]
      from = [from, line.bytesize].min
      chars = line.byteslice(from..).chars.first(width)
      @byte_pointer = size[:to_eol] ? line.bytesize : from + (chars[0...-1] || []).sum(&:bytesize)
    end

    private def extend_block(size, count)
      left = Rvim::Selection.cells(current_line, tab_columns).find { |c| c.byte >= @byte_pointer }&.vcol.to_i
      @line_index = [@line_index + size[:lines] * count - 1, @buffer_of_lines.size - 1].min
      @visual_to_eol = size[:to_eol]
      right = left + size[:width] * count - 1
      cell = Rvim::Selection.cells(current_line, tab_columns).reverse.find { |c| c.vcol <= right }
      @byte_pointer = @visual_to_eol ? current_line.bytesize : cell&.byte.to_i
    end

    private def rvim_visual_char(key)
      enter_counted_visual(:char)
    end

    private def rvim_visual_line(key)
      enter_counted_visual(:line)
    end

    private def rvim_visual_block(key)
      enter_counted_visual(:block)
    end

    private def start_block_insert(sel, append:)
      line = @buffer_of_lines[sel.start_line]
      row = sel.block_row(line)
      if !append
        vcol = sel.start_vcol
        col = row.first
      elsif @visual_to_eol
        col = line.bytesize
      else
        vcol = sel.end_vcol + 1
        missing = vcol - Rvim::Selection.width(line, tab_columns)
        @buffer_of_lines[sel.start_line] = String.new(line + ' ' * missing, encoding: encoding) if missing.positive?
        col = missing.positive? ? line.bytesize + missing : row.last
      end

      exit_visual
      move_cursor_to(sel.start_line, col)
      @config.editing_mode = :vi_insert
      repeat_insert_on_block(sel, vcol: vcol, extend_lines: append)
      @block_insert_state[:cursor] = [sel.start_line, sel.start_col]
    end

    # When the insert that starts at the cursor ends, repeat it on the other
    # lines of the block: at screen column `vcol` or, if nil, at their end.
    private def repeat_insert_on_block(sel, vcol:, extend_lines: false)
      @block_insert_state = {
        start_line: sel.start_line,
        end_line: sel.end_line,
        vcol: vcol,
        extend_lines: extend_lines,
        col: @byte_pointer,
        original_size: current_line.bytesize,
      }
    end

    private def finalize_block_insert
      state = @block_insert_state
      return unless state

      @block_insert_state = nil
      first_line = @buffer_of_lines[state[:start_line]] || ''
      size = first_line.bytesize - state[:original_size]
      return if size <= 0

      inserted = first_line.byteslice(state[:col], size)
      return if inserted.nil? || inserted.empty? || !inserted.valid_encoding?

      ((state[:start_line] + 1)..state[:end_line]).each do |li|
        line = @buffer_of_lines[li] || +''
        width = Rvim::Selection.width(line, tab_columns)
        vcol = state[:vcol] || width
        next if width < vcol && !state[:extend_lines] # doesn't reach the block

        @buffer_of_lines[li] = insert_at_column(line, vcol, inserted)
      end
      move_cursor_to(*state[:cursor]) if state[:cursor]
      sync_current_buffer_lines
      @modified = true
    end

    private def process_listing_key(key)
      ch = key.char
      case ch
      when ' ', "\r", "\n", 'f', "\x06"
        if @list_view.more?(list_rows)
          @list_view.advance!(list_rows)
        else
          dismiss_list
        end
      when 'q', "\e", "\x03"
        dismiss_list
      else
        # Any other key dismisses the list and re-dispatches to normal handling.
        dismiss_list
        update(key)
      end
    end

    private def process_prompt_key(key)
      ch = key.char
      if ch.nil?
        cancel_prompt
        return
      end
      # Reline can deliver a single byte as either a 1-char String
      # ("\e") or an Integer (27); normalize so the case branches below
      # match either shape. Without this, a bare Esc from the terminal
      # appended literal "27" to the prompt buffer instead of cancelling.
      ch = ch.chr if ch.is_a?(Integer) && ch >= 0 && ch <= 255

      if @prompt_register_pending
        insert_register_in_prompt(ch.to_s)
        return
      end

      # If we entered a CSI-consume state during a paste burst, keep
      # eating bytes until the sequence terminator — even after the
      # paste has technically ended. The terminator byte of the closing
      # bracketed-paste marker (\e[201~) arrives AFTER in_pasting?
      # flips to false, so this check has to live outside the paste
      # branch below.
      if @cmdline_paste_consuming_csi && ch.is_a?(String)
        clear_cmdline_completion
        @cmdline_paste_consuming_csi = false if ch =~ /\A[A-Za-z~]\z/
        clear_history_cursor
        return
      end

      # Mid-paste keys arrive as part of a contiguous burst that Reline's
      # IOGate flags as `in_pasting?`. Treat newlines / esc / tab as
      # literal so a multi-line clipboard paste lands in the cmdline as
      # a single line without prematurely executing or cancelling, and
      # drop control chars / escape sequences entirely so they don't
      # leave invisible bytes in the prompt buffer (which would push
      # the cursor past the visible text).
      if pasting_prompt_key? && ch.is_a?(String)
        clear_cmdline_completion
        if ch == "\e"
          # Start of a multi-byte escape sequence whose remaining bytes
          # will arrive as separate keys — enter consume mode.
          @cmdline_paste_consuming_csi = true
        elsif printable_paste_char?(ch)
          @prompt_buffer << ch
        end
        clear_history_cursor
        return
      end

      if ch.is_a?(String) && ch.bytesize > 1 && ch.start_with?("\e")
        handle_prompt_escape_sequence(key)
        return
      end

      if ch == "\t" && @prompt_mode == :ex
        cmdline_complete(+1)
        return
      end

      # Ctrl-P / Ctrl-N: pull from command history. Mirrors vim's
      # default cmdline mappings and matches what arrow up/down
      # already do (which arrive as the :ed_prev_history /
      # :ed_next_history method symbols).
      if @prompt_mode == :ex && (ch == "\x10" || ch == "\x0E")
        clear_cmdline_completion
        history_recall(ch == "\x10" ? -1 : +1)
        return
      end

      if ch == "\x19" && @prompt_mode == :ex
        # Ctrl-Y on some terminals: skip; reserved
      end

      case ch
      when "\x12" # Ctrl-R
        clear_cmdline_completion
        @prompt_register_pending = true
        return
      when "\x15" # Ctrl-U
        clear_cmdline_completion
        @prompt_buffer = +''
        clear_history_cursor
      when "\x17" # Ctrl-W
        clear_cmdline_completion
        @prompt_buffer = +@prompt_buffer.sub(/(?:#{Rvim::WordClass::WORD}|[[:punct:]]+|[^[:space:]]?)[[:space:]]*\z/, '')
        clear_history_cursor
      when "\r", "\n"
        clear_cmdline_completion
        maybe_expand_cmdline_abbreviation(ch) if @prompt_mode == :ex
        execute_prompt
        return
      when "\e"
        clear_cmdline_completion
        cancel_prompt
        return
      when "\x7f", "\b" # backspace / DEL
        clear_cmdline_completion
        if @prompt_buffer.empty?
          cancel_prompt
          return
        else
          @prompt_buffer.chop!
        end
        clear_history_cursor
      else
        clear_cmdline_completion
        maybe_expand_cmdline_abbreviation(ch.to_s) if @prompt_mode == :ex
        @prompt_buffer << ch.to_s
        clear_history_cursor
      end
      refresh_incremental_search
    end

    # Ctrl-R {register}, or Ctrl-W for the word and Ctrl-A for the WORD under
    # the cursor.
    private def insert_register_in_prompt(name)
      return if ["\x12", "\x0F"].include?(name) # as in insert mode, and the same here

      @prompt_register_pending = false
      text =
        case name
        when "\x17" then word_and_start_at_cursor(or_next: true)&.first
        when "\x01" then current_line.byteslice(0, @byte_pointer)[/\S*\z/] + current_line.byteslice(@byte_pointer..)[/\A\S*/]
        when /\A[a-zA-Z0-9"+*%:-]\z/
          entry = read_register(name == '*' ? '+' : name)
          entry && register_text(entry).chomp.gsub("\n", "\r")
        end
      @prompt_buffer << text.to_s
      clear_history_cursor
      refresh_incremental_search
    end

    # True when the editor's main loop has flagged a paste burst on the
    # current key. @in_pasting is set by Reline::LineEditor#set_pasting_state,
    # which the run loop calls each iteration with Reline::IOGate.in_pasting?.
    # We read the ivar directly rather than re-querying IOGate so unit
    # tests (which don't go through the run loop) see the default false.
    private def pasting_prompt_key?
      @in_pasting ? true : false
    end

    # Filter for chars that may be appended to the prompt buffer during
    # a paste burst. Drops CR/LF (would prematurely execute), all C0
    # control chars (most notably ESC), and any multi-byte escape
    # sequence (bracketed-paste markers, arrow keys embedded in pasted
    # terminal output, etc.). Single-byte printable chars and printable
    # multi-byte UTF-8 chars pass through.
    private def printable_paste_char?(ch)
      return false if ch.empty?
      return false if ch.start_with?("\e")
      if ch.bytesize == 1
        b = ch.getbyte(0)
        # Allow tab so pasted indentation survives; drop everything
        # else below space (0x20) and DEL (0x7f).
        return false if b < 0x20 && b != 0x09
        return false if b == 0x7f
      end
      true
    end

    # Expand the abbreviation that ch, not added to the command line yet, ends.
    private def maybe_expand_cmdline_abbreviation(ch)
      return if @abbreviations.nil? || @abbreviations.empty?(:cmdline)
      return unless word_terminator?(ch)

      word_start, _, entry = @abbreviations.find(@prompt_buffer, @prompt_buffer.bytesize, :cmdline, symbols: ch == "\r")
      @prompt_buffer = +(@prompt_buffer.byteslice(0, word_start) + entry.rhs) if entry
    end

    private def cmdline_complete(direction)
      return unless @prompt_mode == :ex

      if @cmdline_popup && !@cmdline_popup.empty?
        new_idx = (@cmdline_popup.pointer + direction) % @cmdline_popup.size
        @cmdline_popup.pointer = new_idx
        apply_cmdline_completion
        return
      end

      ctx = Rvim::CmdlineCompletion.analyze(@prompt_buffer)
      candidates = Rvim::CmdlineCompletion.candidates(ctx, self)
      return if candidates.empty?

      @cmdline_completion_context = ctx
      @cmdline_popup = Rvim::CompletionPopup.new(contents: candidates, pointer: direction < 0 ? candidates.size - 1 : 0, max_height: configured_pum_height)
      apply_cmdline_completion
    end

    private def apply_cmdline_completion
      ctx = @cmdline_completion_context
      return unless ctx

      candidate = @cmdline_popup.contents[@cmdline_popup.pointer].to_s
      @prompt_buffer = +"#{ctx.prefix}#{candidate}"
    end

    private def clear_cmdline_completion
      @cmdline_popup = nil
      @cmdline_completion_context = nil
    end

    attr_reader :cmdline_popup

    private def handle_prompt_escape_sequence(key)
      return unless @prompt_mode == :ex

      case key.method_symbol
      when :ed_prev_history
        history_recall(-1)
      when :ed_next_history
        history_recall(+1)
      end
    end

    private def history_recall(direction)
      return if @ex_history.empty?

      if @history_cursor.nil?
        @history_pending = @prompt_buffer.dup
        @history_cursor = direction < 0 ? @ex_history.size - 1 : 0
      else
        @history_cursor += direction
      end

      if @history_cursor < 0
        @history_cursor = 0
      elsif @history_cursor >= @ex_history.size
        # Stepped past newest — restore the in-progress draft
        @history_cursor = nil
        @prompt_buffer = (@history_pending || +'').dup
        @history_pending = nil
        return
      end

      @prompt_buffer = @ex_history[@history_cursor].dup
    end

    private def clear_history_cursor
      @history_cursor = nil
      @history_pending = nil
    end

    private def push_ex_history(line)
      return if line.nil? || line.strip.empty?
      return if @ex_history.last == line

      @ex_history << line
      max = @settings.get(:history).to_i
      max = EX_HISTORY_MAX if max <= 0
      @ex_history.shift while @ex_history.size > max
    end

    private def refresh_incremental_search
      return unless @prompt_mode == :search_forward || @prompt_mode == :search_backward
      return unless @settings.get(:incsearch)

      direction = @prompt_mode == :search_forward ? :forward : :backward
      @search_matches = scan_pattern(Rvim::Search.parse(@prompt_buffer, direction).pattern)
    end

    private def scan_pattern(pattern_str)
      Rvim::Search.scan(@buffer_of_lines, pattern_str, ignorecase: ignorecase_for(pattern_str))
    end

    private def ignorecase_for(pattern_str)
      Rvim::Search.effective_ignorecase(
        pattern_str,
        ignorecase: @settings.get(:ignorecase),
        smartcase: @settings.get(:smartcase),
      )
    end

    private def execute_prompt
      case @prompt_mode
      when :ex
        push_ex_history(@prompt_buffer.dup)
        clear_history_cursor
        parsed = Rvim::Command.parse(@prompt_buffer)
        @prompt_mode = nil
        @prompt_buffer = +''
        repeatable = @filter_prompt
        @filter_prompt = false
        command_undo_step { Rvim::Command.execute(self, parsed) } if parsed
        forget_change_being_recorded unless repeatable
      when :search_forward, :search_backward
        commit_search
      when :ex_input
        # Each Enter in :ex_input mode appends a line to the collector.
        # A single '.' on its own line ends input.
        if @prompt_buffer == '.'
          @prompt_buffer = +''
          command_undo_step { commit_ex_input }
          forget_change_being_recorded
        else
          append_ex_input_line(@prompt_buffer)
          @prompt_buffer = +''
        end
      else
        reset_prompt
      end
    end

    private def cancel_prompt
      was_search = @prompt_mode == :search_forward || @prompt_mode == :search_backward
      reset_prompt
      clear_history_cursor
      @status_message = nil
      # Clear the incremental highlight if we cancel mid-search; preserve any
      # previously committed @search_pattern by re-scanning for it.
      if was_search
        @search_matches = @search_pattern ? scan_pattern(@search_pattern) : []
      end
    end

    private def reset_prompt
      @prompt_register_pending = false
      @filter_prompt = false
      @search_operator = nil
      @prompt_mode = nil
      @prompt_buffer = +''
    end

    private def rvim_enter_command_mode(key)
      @prompt_mode = :ex
      @prompt_buffer = +''
      @status_message = nil
      clear_history_cursor
    end

    private def rvim_enter_search_forward(key, arg: 1)
      @search_count = arg
      @prompt_mode = :search_forward
      @prompt_buffer = +''
      @status_message = nil
    end

    private def rvim_enter_search_backward(key, arg: 1)
      @search_count = arg
      @prompt_mode = :search_backward
      @prompt_buffer = +''
      @status_message = nil
    end

    private def rvim_search_next(key, arg: 1)
      jump_to_search(@search_direction, arg)
    end

    private def rvim_search_prev(key, arg: 1)
      reverse = @search_direction == :forward ? :backward : :forward
      jump_to_search(reverse, arg)
    end

    private def rvim_search_word_forward(key)
      search_word_under_cursor(:forward)
    end

    private def rvim_search_word_backward(key)
      search_word_under_cursor(:backward)
    end

    private def search_word_under_cursor(direction)
      word, start = word_and_start_at_cursor(or_next: true)
      return unless word

      pattern = Rvim::WordClass.pattern_for(word)
      matches = scan_pattern(pattern)
      if matches.empty?
        @status_message = "E486: Pattern not found: #{word}"
        return
      end
      @search_pattern = pattern
      @search_direction = direction
      @search_offset = nil
      @search_matches = matches
      target = Rvim::Search.next_match(matches, @line_index, start, direction, wrapscan: @settings.get(:wrapscan))
      if target
        push_jump
        move_cursor_to(target[0], target[1])
      else
        @status_message = "E385: Search hit BOTTOM without match for: #{word}"
      end
    end

    private def word_at_cursor
      word, = word_and_start_at_cursor
      word
    end

    # The word under the cursor or, on something else and with or_next, the
    # next one on the line. And the byte it starts at.
    private def word_and_start_at_cursor(or_next: false)
      line = @buffer_of_lines[@line_index] || ''
      from = 0
      line.each_char.chunk_while { |a, b| word_class(a, false) == word_class(b, false) }.each do |chars|
        word = chars.join
        from += word.bytesize
        next if from <= @byte_pointer && from < line.bytesize
        return [word, from - word.bytesize] unless %i[space punct].include?(word_class(chars.first, false))
        break unless or_next
      end
      nil
    end

    # Where the count-th match from the cursor is, with the search offset.
    private def search_target(matches, direction, count)
      offset = @search_offset
      chars = offset && !offset.line? ? offset.count : 0
      found = move_by_characters([@line_index, @byte_pointer], -chars, outside: true)
      if offset&.end?
        matches = matches.map { |li, _, last| [li, Rvim::Selection.start_of_char_at(@buffer_of_lines[li], last), last] }
      end
      count.times do
        found = Rvim::Search.next_match(matches, found[0], found[1], direction, wrapscan: @settings.get(:wrapscan))
        return unless found
      end
      return move_by_characters(found[0, 2], chars) unless offset&.line?

      [(found[0] + offset.count).clamp(0, @buffer_of_lines.size - 1), 0]
    end

    # The position count characters after pos, or before it. Stops at the ends
    # of the buffer or, with outside: true, goes beyond them.
    private def move_by_characters(pos, count, outside: false)
      li, byte = pos
      count.abs.times do
        line = @buffer_of_lines[li]
        if count.positive?
          following = byte + mbchar_size_forward(line, byte)
          if following < line.bytesize then byte = following
          elsif li + 1 < @buffer_of_lines.size then li, byte = li + 1, 0
          else return outside ? [@buffer_of_lines.size, 0] : [li, byte]
          end
        elsif byte.positive?
          byte -= mbchar_size_backward(line, byte)
        elsif li.positive?
          li -= 1
          byte = [@buffer_of_lines[li].bytesize - last_mbchar_size(@buffer_of_lines[li]), 0].max
        else
          return outside ? [-1, 0] : [li, byte]
        end
      end
      [li, byte]
    end

    private def jump_to_search(direction, count = 1)
      return unless @search_pattern

      # The buffer may have changed since the last search.
      @search_matches = scan_pattern(@search_pattern)
      target = search_target(@search_matches, direction, count)
      if target
        push_jump
        move_cursor_to(target[0], target[1])
      elsif @settings.get(:wrapscan)
        @status_message = "E486: Pattern not found: #{@search_pattern}"
      else
        @status_message = direction == :forward ? "E385: Search hit BOTTOM without match for: #{@search_pattern}" : "E384: Search hit TOP without match for: #{@search_pattern}"
      end
    end

    private def commit_search
      text = @prompt_buffer.dup
      direction = @prompt_mode == :search_forward ? :forward : :backward
      operator = @search_operator
      count = operator ? @rvim_last_op_count : @search_count || 1
      reset_prompt
      from = [@line_index, @byte_pointer]

      while text
        query = Rvim::Search.parse(text, direction)
        unless search_for(query, direction, count, keep_offset: text.empty?)
          move_cursor_to(*from)
          return
        end
        text = query.next_text # after a `;`
        direction = query.next_direction
        count = 1
      end

      push_jump(*from)
      finish_search_operator(operator) if operator
    end

    # Move to the match. An empty pattern is the last one again.
    private def search_for(query, direction, count, keep_offset:)
      pattern = query.pattern.empty? ? @search_pattern.to_s : query.pattern
      return false if pattern.empty?

      matches = scan_pattern(pattern)
      if matches.empty?
        @status_message = "E486: Pattern not found: #{pattern}"
        return false
      end

      @search_pattern = pattern
      @search_direction = direction
      @search_matches = matches
      @search_offset = query.offset unless keep_offset
      target = search_target(matches, direction, count)
      move_cursor_to(*target) if target
      !target.nil?
    end

    # The rest of an operator with / or ?, once the cursor has moved.
    private def finish_search_operator(operator)
      before = Rvim::BufferSnapshot.new(@buffer_of_lines)
      apply_search_operator(operator[:op], operator[:from], operator[:kind], operator[:motion])
      push_undo_redo(true) if before.changed?(@buffer_of_lines) # Reline's input_key was bypassed
    end

    # A search is exclusive, but inclusive with an offset from the end of the
    # match, and linewise with a line offset.
    private def apply_search_operator(op, from, kind, motion)
      motion = nil if @search_offset&.end? || @search_offset&.line?
      apply_op_to_range(op, from, [@line_index, @byte_pointer], motion: motion,
                        kind: @search_offset&.line? ? :line : kind, inclusive: !!@search_offset&.end?)
    end

    # Backcompat readers used by Screen for the prompt-mode rendering.
    def command_mode
      @prompt_mode == :ex
    end

    def command_buffer
      @prompt_buffer
    end

    # The screen column of the cursor. Reline counts every tab as 2 columns.
    def current_byte_pointer_cursor
      before = current_line.byteslice(0, @byte_pointer)
      return Rvim::Selection.width("#{before}\t", tab_columns) - 1 if cursor_at_end_of_tab?

      Rvim::Selection.width(before, tab_columns)
    end

    # In normal mode the cursor is on the last column of a tab, unless 'list'
    # shows what the tab is made of. In visual mode it isn't when it is in
    # front of where the selection was started.
    def cursor_at_end_of_tab?
      current_line.getbyte(@byte_pointer) == 9 && editing_mode_label == :vi_command && !@settings.get(:list) &&
        (@visual_anchor.nil? || !([@line_index, @byte_pointer] <=> @visual_anchor).negative?)
    end

    # Put the cursor on the character at a screen column or, when the line
    # is shorter, at its end.
    private def calculate_nearest_cursor(column)
      cells = Rvim::Selection.cells(current_line, tab_columns)
      cell = cells.reverse.find { |c| c.vcol <= column }
      past_end = !@config.editing_mode_is?(:vi_command) && cell && column > cell.end_vcol
      @byte_pointer = past_end ? cell.end_byte : cell&.byte.to_i
    end

    private def ed_prev_history(key, arg: 1)
      arg.times do
        break if @line_index <= 0

        step_line(:up)
      end
    end

    private def ed_next_history(key, arg: 1)
      arg.times do
        break if @line_index >= @buffer_of_lines.size - 1

        step_line(:down)
      end
    end

    private def step_line(direction)
      column = wanted_column
      @line_index += direction == :down ? 1 : -1
      skip_into_fold(direction)
      calculate_nearest_cursor(column)
      keep_wanted_column(column)
    end

    # The screen column that vertical motions go to.
    private def wanted_column
      wanted_column_kept? ? @want_column : current_byte_pointer_cursor
    end

    private def wanted_column_kept?
      !@want_column.nil? && @last_vertical_pos == [@line_index, @byte_pointer] && @want_line == current_line
    end

    private def keep_wanted_column(column)
      @want_column = column
      @last_vertical_pos = [@line_index, @byte_pointer]
      @want_line = current_line.dup
    end

    private def forget_wanted_column
      @want_column = nil
    end

    # Motions to a column, even if the cursor is there already.
    private def note_wanted_column(key, count)
      case charify(key.char)
      when '$' then keep_wanted_column(Float::INFINITY)
      when '|' then keep_wanted_column([count.to_i, 1].max - 1)
      when '0', '^', '_' then forget_wanted_column if @vi_arg.nil?
      end
    end

    private def vi_to_history_line(key, arg: nil)
      push_jump
      target = arg.is_a?(Integer) && arg > 0 ? arg - 1 : @buffer_of_lines.size - 1
      column = wanted_column
      @line_index = target.clamp(0, @buffer_of_lines.size - 1)
      snap_to_visible
      move_cursor_to_line(@line_index, column)
    end

    private def skip_into_fold(direction)
      f = @folds.at_line(@line_index)
      return unless f && f.closed && @line_index != f.start_line

      if direction == :down
        @line_index = [f.end_line + 1, @buffer_of_lines.size - 1].min
        # If end_line+1 itself lands in another closed fold, snap to that fold's start
        snap_to_visible
      else
        @line_index = f.start_line
      end
    end

    private def snap_to_visible
      f = @folds.at_line(@line_index)
      return unless f && f.closed && @line_index != f.start_line

      @line_index = f.start_line
    end

    private def vi_next_word(key, arg: 1)
      arg.times { advance_word_start(big: false) || break }
    end

    private def vi_next_big_word(key, arg: 1)
      arg.times { advance_word_start(big: true) || break }
    end

    private def vi_prev_word(key, arg: 1)
      arg.times { retreat_word_start(big: false) || break }
    end

    private def vi_prev_big_word(key, arg: 1)
      arg.times { retreat_word_start(big: true) || break }
    end

    private def vi_end_word(key, arg: 1, inclusive: false)
      arg.times { advance_word_end(big: false) || break }
    end

    private def vi_end_big_word(key, arg: 1, inclusive: false)
      arg.times { advance_word_end(big: true) || break }
    end

    private def word_class(mbchar, big)
      Rvim::WordClass.of(mbchar, big)
    end

    private def mbchar_at(line, pos)
      return nil if pos >= line.bytesize

      size = Reline::Unicode.get_next_mbchar_size(line, pos)
      size = 1 if size <= 0
      line.byteslice(pos, size)
    end

    private def mbchar_size_forward(line, pos)
      return 1 if pos >= line.bytesize

      size = Reline::Unicode.get_next_mbchar_size(line, pos)
      size > 0 ? size : 1
    end

    private def prev_mbchar_at(line, pos)
      return nil if pos <= 0

      size = Reline::Unicode.get_prev_mbchar_size(line, pos)
      size = 1 if size <= 0
      line.byteslice(pos - size, size)
    end

    private def mbchar_size_backward(line, pos)
      return 1 if pos <= 0

      size = Reline::Unicode.get_prev_mbchar_size(line, pos)
      size > 0 ? size : 1
    end

    private def advance_word_start(big:)
      line = @buffer_of_lines[@line_index] || ''
      # Step over the current run (same character class).
      cur_class = word_class(mbchar_at(line, @byte_pointer), big)
      while @byte_pointer < line.bytesize &&
            word_class(mbchar_at(line, @byte_pointer), big) == cur_class && cur_class != :space
        @byte_pointer += mbchar_size_forward(line, @byte_pointer)
      end
      # Now skip whitespace (including line breaks) until we find a non-space.
      loop do
        line = @buffer_of_lines[@line_index] || ''
        while @byte_pointer < line.bytesize && word_class(mbchar_at(line, @byte_pointer), big) == :space
          @byte_pointer += mbchar_size_forward(line, @byte_pointer)
        end
        return true if @byte_pointer < line.bytesize

        if @line_index + 1 < @buffer_of_lines.size
          @line_index += 1
          @byte_pointer = 0
          return true if (@buffer_of_lines[@line_index] || '').empty?
        else
          # Vim's "last word" special case: when used as a motion under
          # an operator, `dw` on the last word of the last line should
          # delete through end-of-line. Mark the fall-back so the op
          # dispatch can upgrade the motion to inclusive-to-EOL.
          last = @buffer_of_lines[@line_index] || ''
          @byte_pointer = [last.bytesize - last_mbchar_size(last), 0].max
          @rvim_word_motion_eol = true
          return false
        end
      end
    end

    private def retreat_word_start(big:)
      if @byte_pointer.zero?
        return false if @line_index.zero?

        @line_index -= 1
        prev = @buffer_of_lines[@line_index] || ''
        @byte_pointer = prev.bytesize
      end
      line = @buffer_of_lines[@line_index] || ''
      while @byte_pointer > 0 && word_class(prev_mbchar_at(line, @byte_pointer), big) == :space
        @byte_pointer -= mbchar_size_backward(line, @byte_pointer)
      end
      return retreat_word_start(big: big) if @byte_pointer.zero?

      cls = word_class(prev_mbchar_at(line, @byte_pointer), big)
      while @byte_pointer > 0 && word_class(prev_mbchar_at(line, @byte_pointer), big) == cls
        @byte_pointer -= mbchar_size_backward(line, @byte_pointer)
      end
      true
    end

    private def advance_word_end(big:)
      line = @buffer_of_lines[@line_index] || ''
      # Step forward one mbchar to escape the current word-end.
      step = mbchar_size_forward(line, @byte_pointer)
      if @byte_pointer + step < line.bytesize
        @byte_pointer += step
      elsif @line_index + 1 < @buffer_of_lines.size
        @line_index += 1
        @byte_pointer = 0
        line = @buffer_of_lines[@line_index] || ''
      else
        return false
      end
      # Skip whitespace (possibly across lines).
      loop do
        line = @buffer_of_lines[@line_index] || ''
        while @byte_pointer < line.bytesize && word_class(mbchar_at(line, @byte_pointer), big) == :space
          @byte_pointer += mbchar_size_forward(line, @byte_pointer)
        end
        break if @byte_pointer < line.bytesize
        return false if @line_index + 1 >= @buffer_of_lines.size

        @line_index += 1
        @byte_pointer = 0
      end
      # Advance through the current run; stop on the LAST char (not past it).
      cls = word_class(mbchar_at(line, @byte_pointer), big)
      loop do
        next_step = mbchar_size_forward(line, @byte_pointer)
        next_pos = @byte_pointer + next_step
        break if next_pos >= line.bytesize
        break if word_class(mbchar_at(line, next_pos), big) != cls

        @byte_pointer = next_pos
      end
      true
    end

    private def rvim_g_prefix(key, arg: nil)
      saved_arg = arg
      @waiting_proc = lambda do |key_for_proc, _sym|
        @waiting_proc = nil
        case key_for_proc
        when 'g', 'g'.ord
          # [count]gg jumps to line [count] (1-based; default first line).
          target = saved_arg.is_a?(Integer) && saved_arg > 0 ? saved_arg - 1 : 0
          target = target.clamp(0, [@buffer_of_lines.size - 1, 0].max)
          push_jump
          move_cursor_to_line(target, wanted_column)
        when 'v', 'v'.ord
          reselect_last_visual
        when 't', 't'.ord
          tab_advance(saved_arg)
        when 'T', 'T'.ord
          tab_retreat(saved_arg)
        when 'n', 'n'.ord
          select_next_search_match(:forward)
        when 'N', 'N'.ord
          select_next_search_match(:backward)
        when 'u', 'u'.ord
          enter_pending_op(:lowercase, saved_arg)
        when 'U', 'U'.ord
          enter_pending_op(:uppercase, saved_arg)
        when '~', '~'.ord
          enter_pending_op(:toggle, saved_arg)
        when 'd', 'd'.ord
          goto_definition
        when 'r', 'r'.ord
          lsp_find_references
        when 'j', 'j'.ord
          display_line_motion(:down)
        when 'k', 'k'.ord
          display_line_motion(:up)
        when 'q', 'q'.ord
          start_format_op
        when 'c', 'c'.ord
          # gc<motion> toggles comments over the motion's range; gcc
          # is the linewise shortcut (handled via pending_op_doubled_key?).
          enter_pending_op(:comment, saved_arg)
        when 'e', 'e'.ord then word_end_backward(saved_arg, big: false)
        when 'E', 'E'.ord then word_end_backward(saved_arg, big: true)
        when '_', '_'.ord then last_nonblank_motion(saved_arg)
        when '0', '0'.ord then move_in_display_row(:start)
        when '^', '^'.ord then move_in_display_row(:first_nonblank)
        when 'm', 'm'.ord then move_in_display_row(:middle)
        when '$', '$'.ord then move_in_display_row(:end)
        when 'J', 'J'.ord then join_lines_at_cursor(saved_arg, spaces: false)
        when 'I', 'I'.ord
          @byte_pointer = 0
          @g_insert_count = saved_arg
          @config.editing_mode = :vi_insert
        when '?', '?'.ord
          enter_pending_op(:rot13, saved_arg)
        end
      end
    end

    private def start_format_op
      @rvim_pending_format_op = true
    end

    private def rvim_filter_operator(key, arg: 1)
      @rvim_pending_filter_op = { count: arg, from: nil, motion: nil, text_object: nil }
    end

    # A key after `!`: a count, `!` for the line itself, a text object or a
    # motion, which may take several keys. Yields to have Reline handle it.
    # Then prompt for the command to filter the lines through.
    private def continue_filter_op(key)
      op = @rvim_pending_filter_op
      ch = charify(key.char)

      if @prompt_mode # the pattern of a search
        process_prompt_key(key)
      elsif @waiting_proc
        yield
      elsif op[:text_object]
        range = Rvim::TextObject.find(ch, self, inclusive: op[:text_object] == :around, count: op[:count])
        @rvim_pending_filter_op = false
        start_filter_prompt(range.start_line, range.end_line) if range
        return
      elsif ch == "\e"
        @rvim_pending_filter_op = false
        @vi_arg = nil
        return
      elsif ch.match?(/\A[1-9]\z/) || (ch == '0' && @vi_arg)
        yield
        return
      elsif ch == 'i' || ch == 'a'
        op[:count] *= [@vi_arg.to_i, 1].max
        @vi_arg = nil
        op[:text_object] = ch == 'a' ? :around : :inner
        return
      elsif ch == '!'
        count = op[:count] * [@vi_arg.to_i, 1].max
        @vi_arg = nil
        @rvim_pending_filter_op = false
        start_filter_prompt(@line_index, [@line_index + count - 1, @buffer_of_lines.size - 1].min)
        return
      else
        op[:from] = [@line_index, @byte_pointer]
        op[:motion] = key
        @vi_arg = op[:count] * [@vi_arg.to_i, 1].max if @vi_arg || op[:count] > 1
        yield
      end
      return if @prompt_mode || @waiting_proc # the motion isn't complete yet

      @rvim_pending_filter_op = false
      finish_filter_motion(op)
    end

    private def finish_filter_motion(op)
      to = [@line_index, @byte_pointer]
      motion = charify(op[:motion].char)
      return if to == op[:from] && !%w[0 ^ $ _].include?(motion) # it failed

      first, last = [op[:from], to].minmax
      last_line = last[0]
      # An exclusive motion to the beginning of a line leaves out that line.
      linewise = LINEWISE_MOTION_CHARS.include?(motion) || ["g", "'"].include?(motion)
      linewise ||= %w[/ ? n N].include?(motion) && (@search_offset&.line? || @search_offset&.end?)
      exclusive = !linewise && !inclusive_motion_key?(op[:motion])
      last_line -= 1 if exclusive && last[1].zero? && last_line > first[0]
      start_filter_prompt(first[0], last_line)
    end

    private def rvim_equal_operator(key, arg: 1)
      @rvim_pending_equal_op = true
    end

    def apply_equal_to_lines(start_line, end_line)
      lo = start_line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      hi = end_line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      lines = @buffer_of_lines[lo..hi].map(&:to_s)
      prg = @settings.get(:equalprg).to_s
      return if prg.empty?

      result = Rvim::Filter.filter_lines(prg, lines, shell: @settings.get(:shell), shellcmdflag: @settings.get(:shellcmdflag))
      if result.success?
        replace_line_range(lo, hi, Rvim::Filter.output_lines(result))
      else
        @status_message = "equalprg: #{result.stderr.lines.first&.chomp || 'failed'}"
      end
    end

    attr_reader :confirm_question, :confirm_options

    def confirm_prompt(question, options, &block)
      @confirm_question = question.to_s
      @confirm_options = Array(options).map { |o| o.to_s.downcase }
      @confirm_callback = block
    end

    private def handle_confirm_key(key)
      ch = key.char.to_s
      if ch == "\e" || ch == "\x03"
        cancel_confirm_prompt
        return
      end

      norm = ch.downcase
      return unless @confirm_options&.include?(norm)

      cb = @confirm_callback
      cancel_confirm_prompt
      cb&.call(norm)
    end

    def cancel_confirm_prompt
      @confirm_question = nil
      @confirm_options = nil
      @confirm_callback = nil
    end

    MOUSE_SGR_RE = /\A\e\[<(\d+);(\d+);(\d+)([Mm])\z/

    private def mouse_event?(key)
      return false if @settings.get(:mouse).to_s.empty?
      return false unless key.char.is_a?(String)

      key.char.match?(MOUSE_SGR_RE)
    end

    private def handle_mouse_event(key)
      m = MOUSE_SGR_RE.match(key.char)
      return unless m

      button = m[1].to_i
      col = m[2].to_i
      row = m[3].to_i
      press = m[4] == 'M'

      case button
      when 0
        mouse_left_click(col, row) if press
      when 64
        scroll_via_mouse(-3)
      when 65
        scroll_via_mouse(+3)
      end
    end

    private def mouse_left_click(col, row)
      win = window_at(row, col)
      return unless win

      activate_window(win) if win != @current_window

      buffer_line = win.scroll_top + (row - win.row - 1)
      buffer_line = buffer_line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      @line_index = buffer_line

      gw = @screen ? @screen.gutter_width_for(win.buffer) : 0
      target_byte = col - win.col - gw - 1
      line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = target_byte.clamp(0, [line.bytesize - 1, 0].max)
    end

    private def window_at(row, col)
      @windows.find do |w|
        row > w.row && row <= w.row + w.height &&
          col > w.col && col <= w.col + w.width
      end
    end

    private def scroll_via_mouse(delta)
      return unless @current_window

      content_rows = [@current_window.height - 1, 1].max
      step = delta.abs.clamp(1, content_rows)
      direction = delta.positive? ? +1 : -1
      target = (@line_index + step * direction).clamp(0, [@buffer_of_lines.size - 1, 0].max)
      return if target == @line_index

      @line_index = target
      target_line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = @byte_pointer.clamp(0, [target_line.bytesize - 1, 0].max)
    end

    private def rvim_tilde(key, arg: 1)
      if @settings.get(:tildeop)
        enter_pending_op(:toggle, arg)
      else
        toggle_case_at_cursor(arg)
      end
    end

    # `[count]~`: toggle the case of [count] characters (Unicode-aware,
    # whole characters — slicing one byte of a multibyte char used to
    # raise) and move past them.
    private def toggle_case_at_cursor(count = 1)
      line = @buffer_of_lines[@line_index] || ""
      return if line.empty?

      bp = [@byte_pointer, line.bytesize - 1].min
      head = line.byteslice(0, bp)
      chars = line.byteslice(bp..).to_s.chars
      n = [[count.to_i, 1].max, chars.size].min
      toggled = chars[0, n].map { |c| (u = c.upcase) == c ? c.downcase : u }.join
      new_line = String.new(head + toggled + chars[n..].join, encoding: encoding)
      @buffer_of_lines[@line_index] = new_line
      pos = head.bytesize + toggled.bytesize
      @byte_pointer = pos < new_line.bytesize ? pos : new_line.bytesize - Reline::Unicode.get_prev_mbchar_size(new_line, new_line.bytesize)
      @modified = true
    end

    private def rvim_keyword_lookup(key, arg: 1)
      # Prefer LSP textDocument/hover when an LSP client is available;
      # falls through to the external keywordprg (default `man <word>`)
      # otherwise.
      return if lsp_show_hover

      word = word_at_cursor
      unless word
        @status_message = 'E348: No string under cursor'
        return
      end

      prg = @settings.get(:keywordprg).to_s
      prg = 'man' if prg.empty?
      result = Rvim::Filter.run("#{prg} #{word}", shell: @settings.get(:shell), shellcmdflag: @settings.get(:shellcmdflag))
      if result.success?
        lines = result.stdout.lines.map(&:chomp)
        lines = ['(no output)'] if lines.empty?
        show_list(lines)
      else
        msg = result.stderr.lines.first&.chomp || "exit #{result.status.exitstatus}"
        @status_message = "K: #{msg}"
      end
    end

    def apply_format_to_lines(start_line, end_line)
      width = @settings.get(:textwidth).to_i
      width = 78 if width <= 0

      lo = start_line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      hi = end_line.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      lines = @buffer_of_lines[lo..hi].map(&:to_s)

      formatprg = @settings.get(:formatprg).to_s
      reformatted = if formatprg.empty?
                      Rvim::Reformat.wrap(lines, width)
                    else
                      result = Rvim::Filter.filter_lines(formatprg, lines, shell: @settings.get(:shell), shellcmdflag: @settings.get(:shellcmdflag))
                      if result.success?
                        Rvim::Filter.output_lines(result)
                      else
                        @status_message = "formatprg: #{result.stderr.lines.first&.chomp || 'failed'}"
                        return
                      end
                    end
      replace_line_range(lo, hi, reformatted)
    end

    # Ex-mode line input: :a / :i / :c. Each one switches to a new prompt
    # that captures lines until the user types a single '.' on a line by
    # itself (vim convention). Then:
    #   :append (a)  — insert collected lines AFTER the target line
    #   :insert (i)  — insert collected lines BEFORE the target line
    #   :change (c)  — replace the target range with the collected lines
    def start_ex_input(kind, range: nil, line_number: nil)
      target_start, target_end = resolve_ex_input_range(range, line_number)
      @ex_input_state = {
        kind: kind,
        start_line: target_start,
        end_line: target_end,
        lines: [],
      }
      @prompt_mode = :ex_input
      @prompt_buffer = +''
      @status_message = "-- #{kind.to_s.upcase} -- (end with a single '.')"
    end

    private def resolve_ex_input_range(range, line_number)
      if line_number
        idx = line_number - 1
        return [idx, idx]
      end
      if range
        first, last = ex_range_to_indices(range)
        return [first, last]
      end
      [@line_index, @line_index]
    end

    private def ex_range_to_indices(range)
      buf_size = @buffer_of_lines.size
      case range
      when :whole then [0, buf_size - 1]
      when :current then [@line_index, @line_index]
      when :visual
        if @last_visual
          a = @last_visual[:anchor].first
          b = @last_visual[:last_end].first
          [[a, b].min, [a, b].max]
        else
          [@line_index, @line_index]
        end
      when Array then [range[0] - 1, range[1] - 1].minmax
      when Rvim::ExRange then range.resolve(self)
      when Hash
        first = ex_addr_to_index(range[:start]) || @line_index
        last = ex_addr_to_index(range[:end]) || first
        [first, last]
      when Integer then [range - 1, range - 1]
      else [@line_index, @line_index]
      end
    end

    private def ex_addr_to_index(addr)
      case addr
      when nil then nil
      when '$' then @buffer_of_lines.size - 1
      when '.' then @line_index
      when /\A\d+\z/ then addr.to_i - 1
      when Integer then addr - 1
      end
    end

    def commit_ex_input
      state = @ex_input_state
      return reset_prompt unless state

      lines = state[:lines]
      target_start = state[:start_line]
      target_end = state[:end_line]

      case state[:kind]
      when :append
        @buffer_of_lines.insert(target_start + 1, *lines)
        @line_index = target_start + lines.size
      when :insert
        @buffer_of_lines.insert(target_start, *lines)
        @line_index = target_start + lines.size - 1
        @line_index = target_start if lines.empty?
      when :change
        @buffer_of_lines[target_start..target_end] = lines.empty? ? [String.new('', encoding: encoding)] : lines
        @line_index = target_start + [lines.size - 1, 0].max
      end
      @line_index = [@line_index, @buffer_of_lines.size - 1].min
      @line_index = 0 if @line_index.negative?
      @byte_pointer = 0
      @modified = true unless lines.empty? && state[:kind] == :append
      @ex_input_state = nil
      @prompt_mode = nil
      @prompt_buffer = +''
      @status_message = nil
      sync_current_buffer_lines
    end

    def append_ex_input_line(text)
      state = @ex_input_state
      return unless state

      state[:lines] << String.new(text.to_s, encoding: encoding)
    end

    attr_reader :ex_input_state

    def start_filter_prompt(start_line, end_line)
      lo = start_line + 1
      hi = end_line + 1
      @prompt_mode = :ex
      @filter_prompt = true # the `!` operator, which `.` does repeat
      @prompt_buffer = +"#{lo},#{hi}!"
      @status_message = nil
      clear_history_cursor
    end

    def display_line_motion(direction)
      unless @settings.get(:wrap) && @screen && @current_window
        plain_line_step(direction)
        return
      end

      width = @screen.content_width_for(@current_window)
      column = wanted_column
      column_in_row = column - display_row_start(width)
      target = Rvim::DisplayMotion.next_position(
        @screen.rendered_lines(@buffer_of_lines),
        @line_index,
        @screen.rendered_offset(current_line, @byte_pointer),
        width,
        direction,
        splitter: ->(line, w) { @screen.split_segments_public(line, w) },
        want: column,
      )
      if target
        @line_index, rendered_byte = target
        calculate_nearest_cursor(@screen.rendered_column(current_line, rendered_byte))
        keep_wanted_column(display_row_start(width) + column_in_row)
      else
        plain_line_step(direction)
      end
    end

    # g0, g^, gm and g$: within the row of a wrapped line that the cursor is on.
    private def move_in_display_row(place)
      width = @screen.content_width_for(@current_window) if @settings.get(:wrap) && @screen && @current_window
      start = width ? display_row_start(width) : 0
      cells = Rvim::Selection.cells(current_line, tab_columns).select { |c| c.vcol >= start && (width.nil? || c.vcol < start + width) }
      cell = case place
             when :start then cells.first
             when :first_nonblank then cells.find { |c| !c.text.match?(/\s/) } || cells.last
             when :middle then cells.reverse.find { |c| c.vcol <= start + (width || 80) / 2 }
             when :end then cells.last
             end
      @byte_pointer = cell.byte if cell
      forget_wanted_column
    end

    # The screen column where the cursor's row of a wrapped line starts.
    private def display_row_start(width)
      line = @screen.rendered_lines(@buffer_of_lines)[@line_index]
      rows = @screen.split_segments_public(line, width)
      row = Rvim::DisplayMotion.locate_segment(rows, @screen.rendered_offset(current_line, @byte_pointer))
      rows.empty? ? 0 : @screen.rendered_column(current_line, rows[row][0])
    end

    private def plain_line_step(direction)
      direction == :down ? ed_next_history(nil) : ed_prev_history(nil)
    end

    INCLUSIVE_MOTION_CHARS = %w[$ e E f t %].freeze

    private def inclusive_motion_key?(key)
      return true if INCLUSIVE_MOTION_CHARS.include?(key.char)

      if (key.char == ';' || key.char == ',') && @rvim_last_char_search
        fwd = @rvim_last_char_search[:forward]
        return key.char == ';' ? fwd : !fwd
      end
      false
    end

    LINEWISE_MOTION_CHARS = %W[j k G H M L + - _ 
].freeze
    LINEWISE_CTRL_BYTES = [0x04, 0x15].freeze # Ctrl-D, Ctrl-U

    private def linewise_motion?(key)
      ch = key.char
      return false if ch.nil?

      str = ch.is_a?(Integer) ? ch.chr : ch.to_s
      return true if LINEWISE_MOTION_CHARS.include?(str)
      return true if str.bytesize == 1 && LINEWISE_CTRL_BYTES.include?(str.bytes.first)

      # gg, gj, gk, ]] / [[ all dispatch through prefixes; we infer
      # linewise post-dispatch by comparing line indices.
      false
    end

    # :help forced-motion
    FORCED_KINDS = { 'v' => :char, 'V' => :line, "\x16" => :block }.freeze

    private def take_forced_kind
      kind = @forced_kind
      @forced_kind = nil
      kind
    end

    # The characters before end_pos, including the line break in front of it
    # when that is at the start of a line.
    private def exclusive_selection(start_pos, end_pos)
      return if (start_pos <=> end_pos) >= 0
      return Rvim::Selection.from(:char, start_pos, predecessor_position(end_pos), @buffer_of_lines) if end_pos[1].positive?

      line = end_pos[0] - 1
      Rvim::Selection.from(:char, start_pos, [line, @buffer_of_lines[line].bytesize], @buffer_of_lines, line_break: true)
    end

    # The range of a text object after `dv`, `dV` or `d<C-v>`.
    private def force_kind(range)
      from = [range.start_line, range.start_col]
      to = [range.end_line, range.end_col]
      case take_forced_kind
      when :line then Rvim::Selection.from(:line, from, to, @buffer_of_lines)
      when :block then Rvim::Selection.from(:block, from, to, @buffer_of_lines, tabstop: tab_columns)
      when :char
        exclusive_selection(from, range.charwise? ? to : [to[0], 0])
      else range
      end
    end

    # Returns one of :handled (op applied or canceled, do nothing more),
    # :handed_off (text-object path will finish), :dispatch_motion (caller
    # in update should call super, then apply_op_to_range).
    private def preprocess_pending_op_key(key)
      ch = key.char
      ch_str = ch.is_a?(Integer) ? ch.chr : ch.to_s

      if ch_str == "\e"
        @rvim_pending_op = nil
        return :handled
      end

      if (kind = FORCED_KINDS[ch_str])
        @forced_kind = kind
        return :kind_forced
      end

      if pending_op_doubled_key?(ch_str)
        op = @rvim_pending_op
        count = take_operator_count
        @rvim_pending_op = nil
        return :handled if count > 1 && @line_index == @buffer_of_lines.size - 1 # can't go down

        pre_buffer = @buffer_of_lines.map(&:dup)
        apply_op_linewise(op, @line_index, @line_index + count - 1, column: @byte_pointer)
        push_undo_redo(true) if pre_buffer != @buffer_of_lines
        sync_current_buffer_lines
        return :handled
      end

      if ch_str == 'a' || ch_str == 'i'
        @vi_waiting_operator = case @rvim_pending_op
                               when :delete then :vi_delete_meta_confirm
                               when :change then :vi_change_meta_confirm
                               when :yank then :vi_yank_confirm
                               when :comment then :vi_comment_confirm
                               when :shift_right then :rvim_shift_right_confirm
                               when :shift_left then :rvim_shift_left_confirm
                               else @rvim_pending_op
                               end
        @rvim_text_object_pending = ch_str == 'a' ? :around : :inner
        @text_object_count = take_operator_count
        @rvim_pending_op = nil
        return :handed_off
      end

      # Count accumulator (d3w, c2j). Don't consume the pending op; let
      # Reline's argument-digit machinery accumulate via super.
      if ch_str =~ /\A[1-9]\z/ || (ch_str == '0' && @vi_arg && @vi_arg > 0)
        return :digit_count
      end

      :dispatch_motion
    end

    # Dispatch a motion key directly via its bound method symbol so we
    # can capture byte_pointer without Reline's vi-command tail clamp
    # rolling it back when the motion lands at EOL. Counts come from
    # @vi_arg or our pending-op count.
    private def dispatch_motion_for_op(key)
      sym = key.method_symbol || synthesize_key(key.char.is_a?(Integer) ? key.char.chr : key.char.to_s).method_symbol
      # An unbound key (:ed_insert) isn't a motion: cancel the operator
      # like vim does instead of feeding the Key to ed_insert (crash).
      return false if sym.nil? || sym == :ed_insert || !respond_to?(sym, true)

      count = take_operator_count
      args_method = method(sym)
      if args_method.arity == 1 || args_method.parameters.none? { |p| p[0] == :key }
        send(sym, key)
      else
        send(sym, key, arg: count)
      end
      true
    rescue ArgumentError
      send(sym, key) # fallback for methods that take only key
      true
    end

    # The counts before the operator and before the motion multiply:
    # `2d3w` deletes six words.
    private def take_operator_count
      count = @rvim_pending_op_count * [@vi_arg.to_i, 1].max
      @vi_arg = nil
      @rvim_last_op_count = count
    end

    private def pending_op_doubled_key?(ch_str)
      case @rvim_pending_op
      when :delete then ch_str == 'd'
      when :change then ch_str == 'c'
      when :yank then ch_str == 'y'
      when :comment then ch_str == 'c'
      when :shift_right then ch_str == '>'
      when :shift_left then ch_str == '<'
      else ch_str == CASE_OPERATORS[@rvim_pending_op]
      end
    end

    # gu, gU, g~ and g?
    CASE_OPERATORS = { lowercase: 'u', uppercase: 'U', toggle: '~', rot13: '?' }.freeze

    # Operators that always act on whole lines, whatever the motion.
    LINEWISE_OPERATORS = %i[shift_right shift_left].freeze
    VERTICAL_MOTION_CHARS = %W[j k + - \r].freeze
    # Exclusive motions subject to vim's "exclusive-linewise" rule.
    PARAGRAPH_MOTION_CHARS = %w[{ } ( )].freeze
    SEARCH_MOTION_CHARS = %w[/ ? n N * #].freeze

    # Apply pending operator +op+ over the motion in +key+.
    private def run_operator_motion(op, key)
      ch = key.char.is_a?(Integer) ? key.char.chr : key.char.to_s
      return if op == :change && (ch == 'w' || ch == 'W') && @forced_kind.nil? && change_word(ch == 'W')

      return operate_right(op, take_operator_count) if key.method_symbol == :rvim_char_right
      return operate_left(op, take_operator_count) if key.method_symbol == :rvim_char_left

      pre = [@line_index, @byte_pointer]
      inclusive = inclusive_motion_key?(key)
      linewise = linewise_motion?(key) || LINEWISE_OPERATORS.include?(op)
      @rvim_word_motion_eol = false
      waiting_before = @waiting_proc
      return unless dispatch_motion_for_op(key)

      if @waiting_proc && !@waiting_proc.equal?(waiting_before)
        # f/t/F/T, '/`, g… need one more key. Finish the operator once
        # that key has moved the cursor instead of applying it now to a
        # cursor that hasn't moved (which made dt) / df, / dgg no-ops).
        defer_operator(op, pre, ch, linewise)
        return
      end
      if @prompt_mode # d/pattern: finished by commit_search
        @search_operator = { op: op, from: pre, motion: ch, kind: linewise ? :line : :char }
        return
      end

      post = [@line_index, @byte_pointer]
      # A vertical motion that couldn't move (j on the last line, k on
      # the first) fails, and so does the operator: vim deletes nothing.
      return if VERTICAL_MOTION_CHARS.include?(ch) && post[0] == pre[0]

      if %w[n N].include?(ch)
        apply_search_operator(op, pre, linewise ? :line : :char, ch) unless post == pre
        return
      end

      post, inclusive, whole_lines = operator_word_end(pre, post, inclusive) if %w[w W].include?(ch)
      @rvim_word_motion_eol = false
      # On the last character of a line the range is only that character.
      single_char_ok = inclusive && %w[w W e E].include?(ch) && !@buffer_of_lines[pre[0]].empty?

      apply_op_to_range(op, pre, post, kind: linewise || whole_lines ? :line : :char,
                                       inclusive: inclusive, motion: ch, single_char_ok: single_char_ok)
    end

    # Where an operator with w or W ends. When the motion went on to another
    # line, that is the end of the line with the last word, and not the
    # first word of the next line. Returns the position, whether it is
    # included, and whether the operator applies to whole lines.
    private def operator_word_end(pre, post, inclusive)
      return [post, true, false] if @rvim_word_motion_eol # end of the buffer

      before = @buffer_of_lines[post[0]].byteslice(0, post[1])
      return [post, inclusive, false] if post[0] <= pre[0] || !before.match?(/\A\s*\z/)

      li = post[0] - 1
      li -= 1 while li > pre[0] && @buffer_of_lines[li].match?(/\A\s+\z/)
      line = @buffer_of_lines[li]
      return [[li, 0], true, li == pre[0]] if line.empty?

      [[li, line.bytesize - last_mbchar_size(line)], true, false]
    end

    private def defer_operator(op, pre, first_ch, linewise)
      inner = @waiting_proc
      @waiting_proc = lambda do |k, sym|
        @waiting_proc = nil
        second = k.is_a?(Integer) ? k.chr : k.to_s
        if first_ch == 'g' && second == CASE_OPERATORS[op] # gUgU is gUU
          apply_op_linewise(op, @line_index, @line_index + @rvim_last_op_count - 1, column: @byte_pointer)
          next
        end

        inner.arity == 1 ? inner.call(k) : inner.call(k, sym)
        if @waiting_proc
          # Another prefix level (rare) — chain again.
          defer_operator(op, pre, first_ch, linewise)
          next
        end
        post = [@line_index, @byte_pointer]
        inclusive = false
        case first_ch
        when 'f', 't' then inclusive = true
        when "'" then linewise = true
        when 'g'
          case second
          when 'g', 'j', 'k' then linewise = true
          when 'e', 'E', '_', '$' then inclusive = true
          end
        end
        # A motion that found nothing (fx with no x) cancels the operator.
        # `t` also stays put when the target is the very next character.
        adjacent = first_ch == 't' && @rvim_last_op_count == 1 && next_char_is?(second)
        next if post == pre && !adjacent && !(first_ch == 'g' && second == 'g')

        apply_op_to_range(op, pre, post, kind: linewise ? :line : :char, inclusive: inclusive, single_char_ok: adjacent,
                                     motion: (first_ch if first_ch == '`'))
      end
    end

    private def next_char_is?(char)
      line = current_line
      following = @byte_pointer + mbchar_size_forward(line, @byte_pointer)
      line.byteslice(following..).to_s.start_with?(char)
    end

    # vim's "cw" / "cW" special case: on a non-blank, change to the end
    # of the word (like "ce") rather than through the following blanks.
    # Returns false when the special case doesn't apply.
    private def change_word(big)
      line = current_line
      chars = line.byteslice(@byte_pointer..).to_s.each_char.first(2)
      return false if chars.empty? || word_class(chars[0], big) == :space

      count = take_operator_count
      pre = [@line_index, @byte_pointer]
      at_word_end = word_class(chars[0], big) != word_class(chars[1], big)
      remaining = at_word_end ? count - 1 : count
      if remaining.positive?
        sym = big ? :vi_end_big_word : :vi_end_word
        send(sym, Reline::Key.new(big ? 'E' : 'e', sym, false), arg: remaining)
      end
      apply_op_to_range(:change, pre, [@line_index, @byte_pointer], kind: :char, inclusive: true, single_char_ok: true)
      true
    end

    private def apply_op_to_range(op, pre, post, kind:, inclusive: false, motion: nil, single_char_ok: false)
      case (forced = take_forced_kind)
      when :line
        kind = :line
      when :block
        sel = Rvim::Selection.from(:block, pre, post, @buffer_of_lines, tabstop: tab_columns)
        run_operator_on_selection(op, sel)
        repeat_insert_on_block(sel, vcol: sel.start_vcol) if op == :change
        return
      when :char
        start_pos, end_pos = [pre, post].sort
        line = @buffer_of_lines[end_pos[0]]
        if kind == :line || inclusive
          end_pos = [end_pos[0], line.bytesize - last_mbchar_size(line)] if inclusive && end_pos[1] >= line.bytesize && !line.empty?
          sel = exclusive_selection(start_pos, end_pos)
          run_operator_on_selection(op, sel) if sel
          return
        end
        inclusive = true
        single_char_ok = !%w[b B ( ) { }].include?(motion) # these fail when they don't move
      end
      motion = nil if forced

      if pre == post && kind == :char && !single_char_ok
        # No motion happened (e.g. `dl` at end of line) — nothing to do.
        return
      end

      forward = (pre <=> post) <= 0
      start_pos, end_pos = forward ? [pre, post] : [post, pre]

      if PARAGRAPH_MOTION_CHARS.include?(motion) || SEARCH_MOTION_CHARS.include?(motion) || %w[b B].include?(motion)
        end_line_text = @buffer_of_lines[end_pos[0]].to_s
        if PARAGRAPH_MOTION_CHARS.include?(motion) && forward && end_pos[0] == @buffer_of_lines.size - 1 && !end_line_text.strip.empty? &&
           !(motion == ')' && Rvim::TextMotion.sentence_start?(@buffer_of_lines, *end_pos))
          # } or ) ran into the end of the buffer: include the last char.
          inclusive = true
        elsif end_pos[1].zero? && end_pos[0] > start_pos[0]
          # :help exclusive-linewise — an exclusive motion ending in
          # column 0 stops at the end of the previous line, and becomes
          # linewise when it started at or before the first non-blank.
          first_nonblank = @buffer_of_lines[start_pos[0]].to_s[/\A\s*/].bytesize
          if start_pos[1] <= first_nonblank
            apply_op_linewise(op, start_pos[0], end_pos[0] - 1, column: start_pos[1])
            return
          end
          prev = @buffer_of_lines[end_pos[0] - 1].to_s
          end_pos = [end_pos[0] - 1, prev.empty? ? 0 : prev.bytesize - last_mbchar_size(prev)]
          inclusive = true
        end
      end

      if kind == :line
        apply_op_linewise(op, start_pos[0], end_pos[0], column: (pre[0] == post[0] ? pre : start_pos)[1])
        return
      end

      # Charwise motions are exclusive of their far end unless the motion
      # is inclusive (e E $ f t % ge). For a backward motion the far end
      # is the cursor itself, so `dh` / `db` / `d0` / `dF` leave the
      # character under the cursor alone.
      end_pos = predecessor_position(end_pos) unless inclusive
      return if end_pos.nil? || (start_pos <=> end_pos) > 0

      if op == :delete && motion != '%' && forced.nil? && all_text_of_lines?(start_pos, end_pos)
        return apply_op_linewise(op, start_pos[0], end_pos[0])
      end

      sel = Rvim::Selection.from(:char, start_pos, end_pos, @buffer_of_lines)
      return unless sel

      run_operator_on_selection(op, sel, motion: motion)
    end

    # Deleting that is linewise, :help d-special.
    private def all_text_of_lines?(start_pos, end_pos)
      return false unless start_pos[0] < end_pos[0]

      last_line = @buffer_of_lines[end_pos[0]]
      before = @buffer_of_lines[start_pos[0]].byteslice(0, start_pos[1])
      after = last_line.byteslice(Rvim::Selection.end_of_char_at(last_line, end_pos[1])..).to_s
      "#{before}#{after}".match?(/\A\s*\z/)
    end

    # A yank leaves the cursor in the column (in bytes) where the range starts.
    private def apply_op_linewise(op, start_line, end_line, column: 0)
      start_line = [start_line, 0].max
      end_line = [end_line, @buffer_of_lines.size - 1].min
      return if start_line > end_line

      sel = Rvim::Selection.from(:line, [start_line, 0], [end_line, 0], @buffer_of_lines)
      run_operator_on_selection(op, sel)
      move_cursor_to(start_line, column) if op == :yank
    end

    private def run_operator_on_selection(op, sel, motion: nil)
      @delete_motion = motion
      @change_ran = true unless op == :yank
      case op
      when :shift_right, :shift_left
        Rvim::Operations.shift_range(self, sel.start_line, sel.end_line, op == :shift_right ? 1 : -1)
        @modified = true
      when :delete
        Rvim::Operations.delete(self, sel)
        @modified = true
      when :change
        Rvim::Operations.change(self, sel)
        @modified = true
      when :yank
        Rvim::Operations.yank(self, sel)
      when :comment
        Rvim::Operations.toggle_comment(self, sel)
        @modified = true
      when *CASE_OPERATORS.keys
        apply_case_to_range(op, sel)
      end
    ensure
      @delete_motion = nil
    end

    private def predecessor_position(pos)
      li, bp = pos
      if bp > 0
        line = @buffer_of_lines[li].to_s
        size = Reline::Unicode.get_prev_mbchar_size(line, [bp, line.bytesize].min)
        [li, bp - (size.positive? ? size : 1)]
      elsif li > 0
        prev_len = (@buffer_of_lines[li - 1] || '').bytesize
        [li - 1, [prev_len - 1, 0].max]
      else
        nil
      end
    end

    private def apply_case_to_range(kind, sel)
      return unless sel

      case kind
      when :lowercase then Rvim::Operations.lowercase(self, sel)
      when :uppercase then Rvim::Operations.uppercase(self, sel)
      when :toggle then Rvim::Operations.toggle_case(self, sel)
      when :rot13 then Rvim::Operations.rot13(self, sel)
      end
      @modified = true
    end

    def select_next_search_match(direction)
      return unless @search_pattern && !@search_matches.empty?

      target = Rvim::Search.next_match(@search_matches, @line_index, @byte_pointer, direction, wrapscan: @settings.get(:wrapscan))
      return unless target

      line, byte_start, byte_end = target

      if operator_pending?
        sel = Rvim::Selection.from(:char, [line, byte_start], [line, byte_end], @buffer_of_lines)
        before = @buffer_of_lines.map(&:dup)
        apply_pending_operator_to_range(sel)
        @modified = true if @buffer_of_lines != before
        @vi_waiting_operator = nil
        @vi_waiting_operator_arg = nil
        return
      end

      push_jump
      @visual_mode = :char
      @visual_anchor = [line, byte_start]
      move_cursor_to(line, byte_end)
    end

    def tab_new(path = nil)
      buf = if path && !path.empty?
              find_or_create_buffer(path)
            else
              create_empty_buffer
            end
      win = Rvim::Window.new(buf)
      tab = Rvim::Tab.new(win)

      save_current_tab_state
      @tabs.insert(@current_tab_index + 1, tab)
      @current_tab_index += 1
      @windows = tab.windows
      @current_window = win
      @split_orientation = nil
      activate_window(win)
    end

    private def create_empty_buffer
      buf = Rvim::Buffer.new(@next_buffer_id, nil, encoding: encoding)
      @next_buffer_id += 1
      @buffers[buf.id] = buf
      @buffer_order << buf.id
      buf
    end

    def tab_move(target)
      return if @tabs.size <= 1

      src = @current_tab_index
      dst = target.clamp(0, @tabs.size - 1)
      return if src == dst

      save_current_tab_state
      tab = @tabs.delete_at(src)
      @tabs.insert(dst, tab)
      @current_tab_index = dst
      load_current_tab_state
    end

    def tab_close
      if @tabs.size <= 1
        @status_message = 'E784: Cannot close last tab page'
        return
      end

      save_current_tab_state
      @tabs.delete_at(@current_tab_index)
      @current_tab_index = [@current_tab_index, @tabs.size - 1].min.clamp(0, @tabs.size - 1)
      load_current_tab_state
    end

    def tab_only
      return if @tabs.size <= 1

      save_current_tab_state
      keeper = @tabs[@current_tab_index]
      @tabs = [keeper]
      @current_tab_index = 0
      load_current_tab_state
    end

    def tab_advance(arg = nil)
      return if @tabs.size < 2

      target = if arg.is_a?(Integer) && arg > 0
                 (arg - 1).clamp(0, @tabs.size - 1)
               else
                 (@current_tab_index + 1) % @tabs.size
               end
      swap_to_tab(target)
    end

    def tab_retreat(arg = nil)
      return if @tabs.size < 2

      target = if arg.is_a?(Integer) && arg > 0
                 (@current_tab_index - arg) % @tabs.size
               else
                 (@current_tab_index - 1) % @tabs.size
               end
      swap_to_tab(target)
    end

    private def reselect_last_visual
      return unless @last_visual

      @visual_mode = @last_visual[:mode]
      @visual_anchor = @last_visual[:anchor].dup
      @visual_to_eol = @last_visual[:to_eol]
      move_cursor_to(*@last_visual[:last_end])
      @reselected = true
    end

    private def rvim_open_below(key)
      line = @buffer_of_lines[@line_index] || ''
      indent = auto_indent_of(line)
      indent += smart_indent_step if smart_indent? && line.rstrip.end_with?('{')
      open_line_at(@line_index + 1, indent)
    end

    private def rvim_open_above(key)
      line = @buffer_of_lines[@line_index] || ''
      indent = auto_indent_of(line)
      indent += smart_indent_step if smart_indent? && line.lstrip.start_with?('}')
      open_line_at(@line_index, indent)
    end

    private def open_line_at(index, indent)
      @buffer_of_lines.insert(index, String.new(indent, encoding: encoding))
      @line_index = index
      @byte_pointer = indent.bytesize
      remember_auto_indent
      @config.editing_mode = :vi_insert
    end

    # ---- line-oriented motions -------------------------------------------

    private def explicit_count(arg)
      return @vi_arg if @vi_arg.is_a?(Integer) && @vi_arg.positive?
      return arg if arg.is_a?(Integer) && arg > 1

      nil
    end

    private def goto_line_first_nonblank(target)
      @line_index = target.clamp(0, [@buffer_of_lines.size - 1, 0].max)
      @byte_pointer = first_non_whitespace_col(@buffer_of_lines[@line_index].to_s)
    end

    # `+` / <CR>: [count] lines down, on the first non-blank.
    private def rvim_next_line_first_nonblank(key, arg: 1)
      return if @line_index >= @buffer_of_lines.size - 1

      goto_line_first_nonblank(@line_index + (arg || 1))
    end

    # `-`: [count] lines up, on the first non-blank.
    private def rvim_prev_line_first_nonblank(key, arg: 1)
      return if @line_index.zero?

      goto_line_first_nonblank(@line_index - (arg || 1))
    end

    # `_`: [count]-1 lines down, on the first non-blank (linewise).
    private def rvim_underscore_motion(key, arg: 1)
      goto_line_first_nonblank(@line_index + (arg || 1) - 1)
    end

    # `g_`: last non-blank character, [count]-1 lines down.
    private def last_nonblank_motion(count)
      n = count.is_a?(Integer) && count.positive? ? count : 1
      @line_index = (@line_index + n - 1).clamp(0, [@buffer_of_lines.size - 1, 0].max)
      line = @buffer_of_lines[@line_index].to_s
      stripped = line.rstrip
      @byte_pointer = stripped.empty? ? 0 : stripped.bytesize - Reline::Unicode.get_prev_mbchar_size(stripped, stripped.bytesize)
    end

    # `ge` / `gE`: back to the end of the previous word.
    private def word_end_backward(count, big:)
      n = count.is_a?(Integer) && count.positive? ? count : 1
      n.times do
        li = @line_index
        chars = @buffer_of_lines[li].to_s.byteslice(0, @byte_pointer).to_s.chars
        cls = ->(c) { word_class(c, big) }
        here = @buffer_of_lines[li].to_s.byteslice(@byte_pointer..).to_s[0]
        start_class = cls.call(here)
        # Skip the rest of the word we're on, then blanks (crossing
        # lines; an empty line counts as a word end), then land.
        chars.pop while chars.any? && start_class != :space && cls.call(chars.last) == start_class
        loop do
          chars.pop while chars.any? && cls.call(chars.last) == :space
          break if chars.any?
          break if li.zero?

          li -= 1
          chars = @buffer_of_lines[li].to_s.chars
          break if chars.empty? # empty line
        end
        @line_index = li
        @byte_pointer = chars.empty? ? 0 : chars[0..-2].join.bytesize
      end
    end

    # ---- f/t repetition (; and ,) ----------------------------------------

    private def search_next_char(key, arg, need_prev_char: false, inclusive: false)
      @rvim_last_char_search = { char: key, forward: true, till: need_prev_char }
      super
    end

    private def search_prev_char(key, arg, need_next_char = false)
      @rvim_last_char_search = { char: key, forward: false, till: need_next_char }
      super
    end

    private def rvim_repeat_char_search(key, arg: 1)
      repeat_char_search(arg, reverse: false)
    end

    private def rvim_repeat_char_search_reverse(key, arg: 1)
      repeat_char_search(arg, reverse: true)
    end

    private def repeat_char_search(arg, reverse:)
      last = @rvim_last_char_search or return
      forward = reverse ? !last[:forward] : last[:forward]
      ch = last[:char]
      target_ch = ch.is_a?(Integer) ? ch.chr : ch.to_s
      saved = [@byte_pointer, last]
      line = current_line
      # nvim (cpo without ';'): a repeated t/T must not stick on the
      # character it is already next to — step over it first.
      if last[:till]
        if forward
          nxt = line.byteslice(@byte_pointer..).to_s.chars[1]
          @byte_pointer += line.byteslice(@byte_pointer..).to_s.chars[0].to_s.bytesize if nxt == target_ch
        elsif @byte_pointer.positive?
          prev = line.byteslice(0, @byte_pointer).to_s.chars.last
          @byte_pointer -= prev.bytesize if prev == target_ch
        end
      end
      before = @byte_pointer
      if forward
        search_next_char(ch, arg || 1, need_prev_char: last[:till])
      else
        search_prev_char(ch, arg || 1, last[:till])
      end
      @byte_pointer = saved[0] if @byte_pointer == before # not found: don't move
      @rvim_last_char_search = saved[1] # repeating doesn't change direction
      @rvim_repeat_forward = forward
    end

    # {Visual}J / {Visual}gJ: join the selected lines (at least two).
    private def join_visual_selection(spaces:)
      sel = selection
      exit_visual
      return unless sel

      first = sel.start_line
      last = [[sel.end_line, first + 1].max, @buffer_of_lines.size - 1].min
      return if last <= first

      @byte_pointer = join_lines(first, last, spaces: spaces)
      @modified = true
    end

    # ---- Y, I, J ----------------------------------------------------------

    # `Y` is `y$` (NeoVim's default mapping).
    private def rvim_yank_to_eol(key, arg: 1)
      return operate_to_eol(:yank, arg) if arg > 1

      line = current_line
      return if line.empty?

      last = line.bytesize - Reline::Unicode.get_prev_mbchar_size(line, line.bytesize)
      start = [@byte_pointer, last].min
      sel = Rvim::Selection.from(:char, [@line_index, start], [@line_index, last], @buffer_of_lines)
      saved = @byte_pointer
      Rvim::Operations.yank(self, sel) if sel
      @byte_pointer = saved
    end

    # `I`: insert before the first non-blank (`gI` inserts in column 0).
    private def vi_insert_at_bol(key)
      @byte_pointer = first_non_whitespace_col(current_line)
      @config.editing_mode = :vi_insert
    end

    # `[count]J`: join [count] lines (at least two) with vim's spacing
    # rules. Reline's version joined [count] EXTRA lines and always
    # inserted a space.
    private def vi_join_lines(key, arg: 1)
      join_lines_at_cursor(arg, spaces: true)
    end

    private def join_lines_at_cursor(count, spaces:)
      n = count.is_a?(Integer) && count > 1 ? count : 2
      last = [@line_index + n - 1, @buffer_of_lines.size - 1].min
      return if last <= @line_index

      @byte_pointer = join_lines(@line_index, last, spaces: spaces)
      @modified = true
    end

    # Join lines first..last into one. With spaces: true (J), leading
    # whitespace of each joined line is removed and one space inserted,
    # except after trailing whitespace, before ')' or for an empty line.
    # With spaces: false (gJ) lines are concatenated verbatim. Returns
    # the byte offset of the last join point (where vim leaves the cursor).
    def join_lines(first, last, spaces: true)
      result = @buffer_of_lines[first].to_s.dup
      cursor = 0
      ((first + 1)..last).each do |i|
        nxt = @buffer_of_lines[i].to_s
        pos = result.bytesize
        if spaces
          nxt = nxt.lstrip
          trailing_blank = result.end_with?(" ", "\t")
          sep = nxt.empty? || result.empty? || trailing_blank || nxt.start_with?(")") ? "" : " "
          cursor = trailing_blank && sep.empty? ? pos - 1 : pos
          result << sep << nxt
        else
          cursor = pos
          result << nxt
        end
      end
      @buffer_of_lines[first] = String.new(result, encoding: encoding)
      @buffer_of_lines.slice!(first + 1, last - first)
      @line_index = first
      cursor.clamp(0, [result.bytesize - 1, 0].max)
    end

    # `>{motion}` / `<{motion}` (and `>>` / `<<`) go through the generic
    # operator-pending machinery, so motions and text objects work.
    private def rvim_shift_right_prefix(key, arg: 1)
      enter_pending_op(:shift_right, arg)
    end

    private def rvim_shift_left_prefix(key, arg: 1)
      enter_pending_op(:shift_left, arg)
    end

    private def shift_lines_at_cursor(count, direction:)
      end_line = [@line_index + count - 1, @buffer_of_lines.size - 1].min
      sel = Rvim::Selection.from(:line, [@line_index, 0], [end_line, 0], @buffer_of_lines)
      if direction == :right
        Rvim::Operations.shift_right(self, sel)
      else
        Rvim::Operations.shift_left(self, sel)
      end
      @modified = true
    end

    private def vi_delete_meta(key, arg: nil)
      if @vi_waiting_operator == :vi_delete_meta_confirm && arg.nil?
        count = @vi_waiting_operator_arg || 1
        delete_lines_linewise(count)
        @vi_waiting_operator = nil
        @vi_waiting_operator_arg = nil
        return
      end
      super
    end

    private def vi_delete_meta_confirm(byte_pointer_diff)
      capture_charwise(byte_pointer_diff, op: :delete)
      super
    end

    private def vi_change_meta(key, arg: nil)
      if @vi_waiting_operator == :vi_change_meta_confirm && arg.nil?
        count = @vi_waiting_operator_arg || 1
        change_lines_linewise(count)
        @vi_waiting_operator = nil
        @vi_waiting_operator_arg = nil
        return
      end
      super
    end

    private def vi_change_meta_confirm(byte_pointer_diff)
      capture_charwise(byte_pointer_diff, op: :change)
      super
    end

    private def vi_yank(key, arg: nil)
      if @vi_waiting_operator == :vi_yank_confirm && arg.nil?
        count = @vi_waiting_operator_arg || 1
        yank_lines_linewise(count)
        @vi_waiting_operator = nil
        @vi_waiting_operator_arg = nil
        return
      end
      super
    end

    private def vi_yank_confirm(byte_pointer_diff)
      capture_charwise(byte_pointer_diff, op: :yank)
      super
    end

    private def capture_charwise(byte_pointer_diff, op: :yank)
      return if byte_pointer_diff.zero?

      if byte_pointer_diff > 0
        cut = current_line.byteslice(@byte_pointer, byte_pointer_diff)
      else
        cut = current_line.byteslice(@byte_pointer + byte_pointer_diff, -byte_pointer_diff)
      end
      set_clipboard(cut.to_s, :char, op: op)
    end

    private def delete_lines_linewise(count)
      return if @buffer_of_lines.empty?

      count = [count, @buffer_of_lines.size - @line_index].min
      cut_lines = @buffer_of_lines.slice!(@line_index, count) || []
      set_clipboard(cut_lines.join("\n"), :line, op: :delete)
      if @buffer_of_lines.empty?
        @buffer_of_lines = [String.new(encoding: encoding)]
        @line_index = 0
      elsif @line_index >= @buffer_of_lines.size
        @line_index = @buffer_of_lines.size - 1
      end
      @byte_pointer = 0
    end

    private def yank_lines_linewise(count)
      count = [count, @buffer_of_lines.size - @line_index].min
      text = @buffer_of_lines[@line_index, count].join("\n")
      set_clipboard(text, :line, op: :yank)
    end

    private def change_lines_linewise(count)
      return unless register_writable?

      count = [count, @buffer_of_lines.size - @line_index].min
      set_clipboard(@buffer_of_lines[@line_index, count].join("\n"), :line, op: :change)
      reopen_lines(@line_index, count)
    end

    # Replace lines with a single empty one, keeping the indent of the
    # first, and start inserting there.
    def reopen_lines(start_line, count)
      cut_lines = @buffer_of_lines.slice!(start_line, count)
      open_line_at(start_line, kept_indent_of(cut_lines.first || ''))
    end

    private def rvim_paste_after(key, arg: 1)
      entry = read_register(@pending_register)
      consume_pending_register
      return vi_paste_next(key, arg: arg) unless entry

      content = repeated_register_text(entry, arg)
      case entry.kind
      when :line then paste_lines_after(content)
      when :char then paste_char_after(content)
      when :block then paste_block(content, after: true)
      else vi_paste_next(key, arg: arg)
      end
    end

    private def rvim_paste_before(key, arg: 1)
      entry = read_register(@pending_register)
      consume_pending_register
      return vi_paste_prev(key, arg: arg) unless entry

      content = repeated_register_text(entry, arg)
      case entry.kind
      when :line then paste_lines_before(content)
      when :char then paste_char_before(content)
      when :block then paste_block(content, after: false)
      else vi_paste_prev(key, arg: arg)
      end
    end

    private def repeated_register_text(entry, count)
      case entry.kind
      when :block then block_rows(entry.text, count)
      when :line then ([entry.text.to_s] * count).join("\n")
      else entry.text.to_s * count
      end
    end

    # Visual `r`: replace every selected character with `char`.
    private def replace_selection(char)
      sel = selection
      return unless sel

      @last_visual_size = selection_size
      exit_visual
      # `gv` reselects the same characters, whose byte positions may change.
      ends = %i[anchor last_end].to_h do |name|
        line, col = @last_visual[name]
        [name, [line, @buffer_of_lines[line].byteslice(0, col).scrub('').length]]
      end
      Rvim::Operations.replace(self, sel, char)
      ends.each do |name, (line, chars)|
        @last_visual[name] = [line, @buffer_of_lines[line].to_s[0, chars].bytesize]
      end
    end

    # `p` / `P` in visual mode: replace the selection with the register.
    # `p` leaves the replaced text in the unnamed register, `P` drops it.
    private def paste_over_selection(keep_register:)
      sel = selection
      entry = read_register(@pending_register)
      consume_pending_register
      count = [@vi_arg.to_i, 1].max
      @vi_arg = nil
      exit_visual
      unless entry
        @status_message = 'E353: Nothing in register'
        return
      end

      @pending_register = '_' if keep_register
      # Deleting every line leaves one blank placeholder line behind.
      if sel.blockwise?
        row = sel.block_row(@buffer_of_lines[sel.start_line])
        block_col = row.first + row.left_out
      end
      placeholder = sel.linewise? && sel.start_line.zero? && sel.end_line >= @buffer_of_lines.size - 1
      Rvim::Operations.delete(self, sel)

      line = sel.start_line
      col = [block_col || sel.start_col, (@buffer_of_lines[line] || '').bytesize].min
      rows = repeated_register_text(entry, count)
      rows = register_rows(rows) unless entry.kind == :block

      if sel.linewise?
        insert_rows(line, rows)
        @buffer_of_lines.pop if placeholder
      elsif entry.kind == :line
        if sel.blockwise?
          insert_rows(sel.end_line + 1, rows)
        else
          head, tail = split_line_at(line, col)
          @buffer_of_lines[line] = head
          insert_rows(line + 1, rows + [tail])
        end
      elsif entry.kind == :block
        @line_index = line
        @byte_pointer = col
        paste_block(rows, after: false)
      elsif sel.blockwise? && rows.size == 1
        (line..sel.end_line).each do |li|
          next if Rvim::Selection.width(@buffer_of_lines[li], tab_columns) < sel.start_vcol # row outside the block

          @buffer_of_lines[li] = insert_at_column(@buffer_of_lines[li], sel.start_vcol, rows[0])
        end
        move_cursor_to(line, col + [rows[0].bytesize - last_mbchar_size(rows[0]), 0].max)
      else
        head, tail = split_line_at(line, col)
        last_char = rows.size == 1 ? [rows.first.bytesize - last_mbchar_size(rows.first), 0].max : 0
        rows[0] = head + rows[0]
        rows[-1] += tail
        @buffer_of_lines.delete_at(line)
        insert_rows(line, rows)
        move_cursor_to(line, col + last_char)
      end
      move_to_first_nonblank if entry.kind == :line || sel.linewise?
      @modified = true
    end

    private def insert_rows(index, rows)
      @buffer_of_lines.insert(index, *rows.map { |row| String.new(row, encoding: encoding) })
      move_cursor_to(index, 0)
    end

    private def split_line_at(index, col)
      line = @buffer_of_lines[index] || +''
      [line.byteslice(0, col), line.byteslice(col, line.bytesize - col)]
    end

    private def paste_lines_after(content)
      return unless content

      insert_rows(@line_index + 1, register_rows(content))
      move_to_first_nonblank
    end

    private def paste_lines_before(content)
      return unless content

      insert_rows(@line_index, register_rows(content))
      move_to_first_nonblank
    end

    # The lines in a register's text. Empty text is one empty line.
    private def register_rows(text)
      text = ensure_utf8(text.to_s)
      text.empty? ? [''] : text.split("\n", -1)
    end

    # On a line of blanks only, that is the last one.
    private def move_to_first_nonblank
      line = @buffer_of_lines[@line_index] || ''
      @byte_pointer = [first_non_whitespace_col(line), [line.bytesize - 1, 0].max].min
    end

    private def paste_char_after(content)
      return unless content

      lines = register_rows(content)
      return if lines == ['']

      current = @buffer_of_lines[@line_index] || (+'')
      # `p` pastes after the cursor — for multibyte cursors that means past
      # the whole codepoint, not just the next byte.
      insert_at = if current.bytesize.zero?
                    0
                  else
                    @byte_pointer + mbchar_size_forward(current, @byte_pointer)
                  end
      insert_at = [insert_at, current.bytesize].min

      head = current.byteslice(0, insert_at) || +''
      tail = current.byteslice(insert_at, current.bytesize - insert_at) || +''

      if lines.size == 1
        pasted = lines.first
        merged = head + pasted + tail
        @buffer_of_lines[@line_index] = String.new(merged, encoding: encoding)
        @byte_pointer = insert_at + pasted.bytesize - last_mbchar_size(pasted)
        @byte_pointer = 0 if @byte_pointer.negative?
      else
        @buffer_of_lines[@line_index] = String.new(head + lines.first, encoding: encoding)
        last = String.new(lines.last + tail, encoding: encoding)
        middle = lines[1..-2] || []
        offset = 1
        middle.each do |m|
          @buffer_of_lines.insert(@line_index + offset, String.new(m, encoding: encoding))
          offset += 1
        end
        @buffer_of_lines.insert(@line_index + offset, last)
        # At the start of the text, not at its end as for a single line.
        Rvim::Operations.keep_cursor_on_line(self, @line_index, insert_at)
      end
    end

    # Bytes consumed by the final character of `text`. For "あ" returns 3,
    # for "abc" returns 1, for "" returns 1 (cursor lands at 0).
    private def last_mbchar_size(text)
      return 1 if text.nil? || text.empty?

      size = Reline::Unicode.get_prev_mbchar_size(text, text.bytesize)
      size.positive? ? size : 1
    end

    private def paste_char_before(content)
      return unless content

      @byte_pointer -= 1
      @byte_pointer = -1 if @byte_pointer.negative?
      paste_char_after(content)
    end

    # The rows of a block, repeated side by side.
    private def block_rows(text, count = 1)
      rows = Array(text).map(&:to_s)
      width = rows.map { |row| Rvim::Selection.width(row, tab_columns) }.max.to_i
      rows.map { |row| (row + ' ' * (width - Rvim::Selection.width(row, tab_columns))) * (count - 1) + row }
    end

    private def paste_block(content, after:)
      return unless content

      cells = Rvim::Selection.cells(current_line, tab_columns)
      cell = cells.find { |c| @byte_pointer < c.end_byte }
      vcol = cell ? cell.vcol : cells.sum(&:width)
      vcol += cell.width if cell && after
      cursor = [@line_index, cell && after ? cell.end_byte : @byte_pointer]

      rows = Array(content).map(&:to_s)
      width = rows.map { |row| Rvim::Selection.width(row, tab_columns) }.max.to_i
      rows.each_with_index do |row, i|
        line = @buffer_of_lines[@line_index + i] || ''
        # Keep the text after the block aligned.
        row += ' ' * (width - Rvim::Selection.width(row, tab_columns)) if Rvim::Selection.width(line, tab_columns) > vcol
        @buffer_of_lines[@line_index + i] = insert_at_column(line, vcol, row)
      end
      move_cursor_to(*cursor)
    end

    def pending_register
      @pending_register
    end

    def consume_pending_register
      @pending_register = nil
    end

    private def rvim_z_prefix(key)
      @waiting_proc = lambda do |key_for_proc, _sym|
        @waiting_proc = nil
        ch = key_for_proc.is_a?(Integer) ? key_for_proc.chr : key_for_proc.to_s
        case ch
        when 'Z'
          save if @filepath
          @quit = true
        when 'Q'
          # Quit without saving — same as :q!
          @quit = true
        end
      end
    end

    def handle_signal
      return unless @interrupted

      @interrupted = false
      # Raise so the render loop's `rescue Interrupt` runs and
      # cancels the current input state. We deliberately do NOT
      # set @quit here — Ctrl-C in vim is a cancel, not an exit.
      raise Interrupt
    end

    RVIMRC_PATH = '~/.rvimrc'

    def self.init_vim_path
      base = ENV['XDG_CONFIG_HOME']
      base = File.expand_path('~/.config') if base.nil? || base.empty?
      File.join(base, 'rvim', 'init.vim')
    end

    def self.init_lua_path
      base = ENV['XDG_CONFIG_HOME']
      base = File.expand_path('~/.config') if base.nil? || base.empty?
      File.join(base, 'rvim', 'init.lua')
    end

    def self.user_config_dir
      base = ENV['XDG_CONFIG_HOME']
      base = File.expand_path('~/.config') if base.nil? || base.empty?
      File.join(base, 'rvim')
    end

    # A user init.lua with no Lua runtime means the whole config is
    # silently skipped — settings like clipboard=unnamedplus never take
    # effect and the editor otherwise looks healthy. Surface that loudly
    # at startup (nvim shows its config errors on a press-ENTER screen).
    def self.lua_config_warning
      return nil if Rvim::Lua::Runtime.available?

      rc = init_lua_path
      return nil unless File.exist?(rc)

      "rvim: Lua runtime unavailable — #{rc} was NOT loaded\n" \
        "  (#{Rvim::Lua::Runtime.unavailable_reason})"
    end

    # NeoVim auto-prepends $XDG_CONFIG_HOME/nvim and its after/ to runtimepath
    # so plugins authored as `~/.config/nvim/lua/<mod>.lua` are reachable via
    # require('<mod>'). Mirror that for rvim.
    def self.ensure_user_runtimepath(editor)
      cfg = user_config_dir
      after = File.join(cfg, 'after')
      rtp = editor.settings.get(:runtimepath).to_s.split(',')
      changed = false
      unless rtp.include?(cfg)
        rtp.unshift(cfg)
        changed = true
      end
      unless rtp.include?(after)
        rtp.push(after)
        changed = true
      end
      editor.settings.set(:runtimepath, rtp.join(',')) if changed
    end

    # NeoVim's $VIMRUNTIME is the bundled runtime directory. Plugins
    # source `$VIMRUNTIME/filetype.lua` at startup and expect it to
    # exist on disk. We ship one at Rvim::RUNTIME_PATH and point
    # VIMRUNTIME at it, then prepend it to runtimepath so
    # nvim_get_runtime_file('filetype.lua') / colorschemes / syntax
    # files are discoverable.
    def self.ensure_bundled_runtime(editor)
      ENV['VIMRUNTIME'] ||= Rvim::RUNTIME_PATH
      rtp = editor.settings.get(:runtimepath).to_s.split(',')
      return if rtp.include?(Rvim::RUNTIME_PATH)

      rtp.unshift(Rvim::RUNTIME_PATH)
      editor.settings.set(:runtimepath, rtp.join(','))
    end

    def self.start(*filepaths, norc: false)
      editor = new(Reline.core.config)
      filepaths = filepaths.flatten.compact
      editor.set_arg_list(filepaths)
      # Source the user's config BEFORE opening files, matching vim/nvim:
      # settings, autocmds, and feature flags (e.g. :lsp_enabled) need to
      # be in effect by the time BufRead fires for the first buffer.
      # --clean / --norc still wires the bundled $VIMRUNTIME (matches
      # NeoVim — only the user's config and rtp entries get skipped).
      ensure_bundled_runtime(editor)
      ensure_user_runtimepath(editor) unless norc
      unless norc
        [File.expand_path(RVIMRC_PATH), init_vim_path, init_lua_path].each do |rc|
          editor.source(rc) if File.exist?(rc)
        end
        if (warning = lua_config_warning)
          $stderr.puts warning
          if $stdin.tty?
            $stderr.print 'Press ENTER to continue'
            $stdin.gets
          end
        end
      end
      if filepaths.empty?
        # vim's [No Name] buffer: create an empty unnamed buffer and swap to it
        # so the screen has a current window/buffer to render into.
        editor.open(nil)
      else
        filepaths.each { |path| editor.open(path) }
      end
      editor.autocommands.fire(:vimenter, '*', editor)
      # Set vim.v.vim_did_enter / fire UIEnter so plugins (notably
      # lazy.nvim) that gate their post-startup hooks on either signal
      # finish bootstrapping. lazy's LazyDone callback only fires
      # `VeryLazy` once vim_did_enter is set OR UIEnter has fired —
      # without that, :Lazy / :LazyHealth never get registered.
      v_vars = editor.instance_variable_get(:@lua_v_vars)
      v_vars['vim_did_enter'] = 1 if v_vars
      editor.autocommands.fire(:uienter, '*', editor)
      # Land on the first file the user passed, mirroring vim's `vim a b c`
      # behavior of opening all into the buffer list with the first active.
      if (first = filepaths.first) && (buf = editor.buffers.values.find { |b| b.filepath == first })
        editor.swap_to_buffer(buf)
      end
      screen = Rvim::Screen.new(editor)
      editor.screen = screen

      Reline.core.line_editor = editor
      otio = nil
      begin
        otio = Reline::IOGate.prep
        screen.setup
        editor.set_signal_handlers
        Reline::IOGate.with_raw_input do
          loop do
            editor.redraw_if_resized
            screen.render
            # Drain any pending LSP messages (diagnostics, hover responses,
            # etc.) so they're visible before the next render. Cheap when
            # no clients are running.
            if editor.settings.get(:lsp_enabled)
              editor.lsp.pump
              # Detect buffer edits and send textDocument/didChange so the
              # server analyzes the current text, not whatever it saw at
              # didOpen. Debounced internally.
              editor.lsp.note_change(editor.current_buffer)
              # Pull-mode diagnostics: ruby-lsp 0.26+ doesn't push, so we
              # refresh on a 500ms cadence so signs/underlines appear without
              # the user invoking :LspDiagnostics manually.
              editor.lsp.maybe_pull_diagnostics(editor.current_buffer)
              # Inlay hints are also pull-mode in LSP 3.17. Refresh on
              # a 1s cadence so labels stay current as the buffer changes.
              editor.lsp.maybe_pull_inlay_hints(editor.current_buffer)
              # Document highlights track the cursor — pull when the
              # cursor moves to a new column / line, debounced so a fast
              # j/k roll doesn't flood the server.
              editor.lsp.maybe_pull_document_highlight(editor.current_buffer)
              # Semantic tokens are a function of the buffer text, so
              # pull only when the fingerprint changes (effectively
              # once on first render + once per edit settled).
              editor.lsp.maybe_pull_semantic_tokens(editor.current_buffer)
              # Open / close the diagnostic float based on whether the
              # cursor sits inside an underlined range. Runs after the
              # diagnostic pull so a freshly-arrived diagnostic at the
              # cursor's position shows up on the same render tick.
              editor.update_diagnostic_popup_for_cursor
              # Drain completionItem/resolve responses for the selected
              # candidate so the side-popup shows up-to-date docs.
              editor.pump_completion_detail
            end
            # Drain output from async shell commands (e.g. :LspCodeLens
            # test runs). Runs regardless of lsp_enabled so non-LSP
            # async jobs work too.
            editor.pump_async_commands
            # Drain Lua-managed jobs (vim.fn.jobstart family). Fires
            # on_stdout / on_stderr / on_exit callbacks on the main
            # thread, where buffer / state mutations are safe.
            editor.pump_jobs
            # Drain filesystem watchers (vim.uv.new_fs_event). Polls
            # paths on background threads; callbacks dispatch here.
            editor.pump_fs_events
            # Stream new window/log+showMessage entries into any open
            # :LspWatch buffers.
            editor.pump_lsp_watch_buffers
            # Drive the Lua libuv-style loop: fires vim.uv.new_timer
            # / vim.defer_fn / vim.schedule callbacks, plus drains
            # stdout/stderr from vim.uv.spawn processes (telescope's
            # finder pipeline). Bounded so a chatty process can't
            # starve keyboard input on a busy render.
            editor.drain_lua_until_idle
            begin
              # In insert mode, drop the wait-for-more-bytes window to
              # a tight value so Esc fires almost instantly (vim's
              # `set ttimeoutlen=10` equivalent). Without this, a bare
              # Esc sits for the full keyseq_timeout (500ms) while
              # Reline waits to see if it's the start of `\e[A` etc.,
              # which makes leaving insert mode feel sluggish.
              insert_mode = editor.editing_mode_label == :vi_insert
              timeout = insert_mode ? 25 : Reline.core.config.keyseq_timeout
              # Reline.read_io blocks indefinitely waiting for the first
              # byte of a keysequence (the keyseq_timeout only governs
              # the wait *between* bytes mid-sequence). When a libuv
              # process is producing output, that blocking prevents the
              # render loop from iterating, so telescope's drainer
              # never delivers chunks to the results buffer. Gate
              # read_io behind IO.select so the loop continues to spin
              # (and pump Lua) while finders are active.
              poll_s = editor.lua_loop_busy? ? 0.025 : 0.5
              ready = IO.select([STDIN], nil, nil, poll_s)
              if ready
                Reline.core.send(:read_io, timeout) do |inputs|
                  inputs.each do |key|
                    # Reline reports EOF / EIO on input as an empty key.
                    if key.char.nil? && key.method_symbol.nil?
                      raise TerminalClosed, 'error reading from the terminal'
                    end

                    editor.set_pasting_state(Reline::IOGate.in_pasting?)
                    editor.update(key)
                  end
                end
              end
            rescue Interrupt
              # Ctrl-C in vim doesn't quit the editor — it cancels
              # whatever input state we're in (pending operator,
              # waiting_proc, visual selection, insert mode, etc.).
              editor.handle_ctrl_c_interrupt
            end
            break if editor.quit?
          rescue Interrupt
            # Ctrl-C that lands outside read_io (mid-render, mid-pump).
            editor.handle_ctrl_c_interrupt
          rescue TerminalClosed
            raise
          rescue StandardError => e
            # A bug in one key handler, pump or the renderer must not take
            # the whole editor (and every unsaved buffer) down with it.
            # Report it, reset half-finished input state, keep going.
            editor.report_internal_error(e)
          end
        end
      rescue TerminalClosed => e
        recovered = editor.emergency_save
        ignoring_dead_terminal { screen.teardown }
        screen = nil
        ignoring_dead_terminal do
          $stderr.puts "rvim: #{e.message}, exiting"
          recovered.each { |path| $stderr.puts "rvim: unsaved changes written to #{path}" }
        end
        return 1
      rescue Exception => e # rubocop:disable Lint/RescueException
        recovered = editor&.emergency_save || []
        unless e.is_a?(SystemExit)
          ignoring_dead_terminal { screen&.teardown }
          screen = nil
          ignoring_dead_terminal do
            recovered.each { |path| $stderr.puts "rvim: unsaved changes written to #{path}" }
          end
        end
        raise
      ensure
        editor&.finalize
        ignoring_dead_terminal { screen&.teardown }
        ignoring_dead_terminal { Reline::IOGate.deprep(otio) } if otio
      end
      editor&.exit_code || 0
    end

    # Restoring the terminal on the way out is pointless, and must not
    # raise, when the terminal is what we just lost.
    def self.ignoring_dead_terminal
      yield
    rescue SystemCallError, IOError
      nil
    end
    private_class_method :ignoring_dead_terminal

    def self.state_dir
      base = ENV['XDG_STATE_HOME'].to_s
      base = File.expand_path('~/.local/state') if base.empty?
      File.join(base, 'rvim')
    end

    # Surface an unexpected exception from the main loop as an error
    # message (full backtrace in :messages and rvim.log) and drop any
    # half-entered command so the next key starts from a clean state.
    def report_internal_error(error)
      @waiting_proc = nil
      @rvim_pending_op = nil
      @rvim_text_object_pending = nil
      detail = ["#{error.class}: #{error.message}", *Array(error.backtrace).first(15).map { |l| "  #{l}" }]
      @messages.concat(detail)
      begin
        FileUtils.mkdir_p(self.class.state_dir)
        File.open(File.join(self.class.state_dir, 'rvim.log'), 'a') do |f|
          f.puts "[#{Time.now}] internal error", *detail
        end
      rescue SystemCallError
        nil
      end
      @status_message = "rvim: internal error: #{error.class}: #{error.message} (see :messages)"
    rescue StandardError
      nil
    end

    # Last-ditch rescue when the editor dies with an unexpected exception:
    # write every modified buffer to <state_dir>/recover/ (never over the
    # original file, which may be what triggered the failure). Returns
    # the paths written.
    def emergency_save
      save_current_buffer if @current_buffer
      dir = File.join(self.class.state_dir, 'recover')
      stamp = Time.now.strftime('%Y%m%d-%H%M%S')
      @buffers.values.select(&:modified).filter_map do |buf|
        name = buf.filepath ? File.basename(buf.filepath) : "noname-#{buf.id}"
        target = File.join(dir, "#{name}.#{stamp}.#{Process.pid}")
        FileUtils.mkdir_p(dir)
        File.write(target, buf.lines.join("\n") + "\n")
        target
      rescue StandardError
        nil
      end
    rescue StandardError
      []
    end
  end
end
