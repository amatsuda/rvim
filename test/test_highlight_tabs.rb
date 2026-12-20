# frozen_string_literal: true

require_relative 'test_helper'

# Highlight positions are offsets into the raw buffer line, but highlights are
# painted on the rendered line, where a tab is 'tabstop' cells. They used to
# be painted (tabstop - 1) cells too far left per preceding tab.
class TestHighlightTabs < Test::Unit::TestCase
  LINE = "\tremote = origin"
  REMOTE = [1, 7].freeze # raw byte (and char) range of "remote"

  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:tabstop, 4)
    @editor.settings.set(:syntax, :off)
    @screen = Rvim::Screen.new(@editor)
    open_lines(LINE, 'other')
  end

  def open_lines(*lines)
    @buffer = Rvim::Buffer.new(1)
    @buffer.lines = lines.map { |l| +l }
    @win = Rvim::Window.new(@buffer)
    @win.row = 0
    @win.col = 0
    @win.height = 5
    @win.width = 40
    @editor.instance_variable_set(:@current_buffer, @buffer)
    @editor.instance_variable_set(:@buffer_of_lines, @buffer.lines)
    @editor.instance_variable_set(:@current_window, @win)
    @editor.instance_variable_set(:@windows, [@win])
    @editor.instance_variable_set(:@line_index, lines.size - 1)
    @editor.instance_variable_set(:@byte_pointer, 0)
  end

  def feed(source, value)
    @screen.define_singleton_method(source) { |_buffer| { 0 => value } }
  end

  def select(mode, anchor, cursor)
    sel = Rvim::Selection.from(mode, anchor, cursor, @buffer.lines)
    @editor.define_singleton_method(:selection) { sel }
  end

  # The text painted between the first `open` and the following `close`.
  def painted(open, close)
    out = @screen.send(:render_window, @win)
    out[/#{Regexp.escape(open)}(.*?)#{Regexp.escape(close)}/m, 1]
  end

  def selected
    painted(Rvim::Screen::REVERSE_ON, Rvim::Screen::REVERSE_OFF)
  end

  def test_charwise_selection
    select(:char, [0, 3], [0, 3])
    assert_equal 'm', selected
  end

  def test_selecting_the_tab_covers_all_its_cells
    select(:char, [0, 0], [0, 1])
    assert_equal '    r', selected
  end

  def test_selection_through_end_of_line
    select(:char, [0, 10], [1, 0])
    assert_equal 'origin', selected
  end

  def test_blockwise_selection
    select(:block, [0, 1], [0, 2])
    assert_equal 're', selected
  end

  def test_selection_ending_on_a_multibyte_char
    open_lines("\taあb", 'other')
    select(:char, [0, 2], [0, 2])
    assert_equal 'あ', selected
  end

  def test_selection_with_list_markers
    @editor.settings.set(:list, true)
    @editor.settings.set(:listchars, 'tab:»·,trail:·')
    open_lines("\tab  ", 'other')
    select(:char, [0, 2], [0, 3])
    assert_equal 'b·', selected
  end

  def test_search_match
    @editor.settings.set(:hlsearch, true)
    @editor.define_singleton_method(:search_matches) { [[0, 1, 6]] }
    assert_equal 'remote', selected
  end

  def test_diagnostic
    feed(:lsp_ranges_for, [{ first_col: REMOTE[0], last_col: REMOTE[1], severity: 1 }])
    assert_equal 'remote', painted("\e[4;38;5;196m", "\e[24;39m")
  end

  def test_extmark
    @editor.hl_groups.define('TabTest', bold: true)
    @screen.define_singleton_method(:extmarks_intersecting) do |_buffer, idx|
      idx.zero? ? [{ start_byte: 1, end_byte: 7, hl_group: 'TabTest', priority: 100 }] : []
    end
    pair = @editor.hl_groups.lookup('TabTest')
    assert_equal 'remote', painted(pair.open, pair.close)
  end

  def test_document_highlight
    feed(:lsp_document_highlights_for,
         [{ range: { start: { line: 0, character: REMOTE[0] }, end: { line: 0, character: REMOTE[1] } } }])
    assert_equal 'remote', painted(Rvim::Screen::DOC_HIGHLIGHT_BG_OPEN, Rvim::Screen::DOC_HIGHLIGHT_BG_CLOSE)
  end

  def test_semantic_token
    feed(:lsp_semantic_tokens_for, [{ start: REMOTE[0], length: 6, type: 'keyword' }])
    assert_equal 'remote', painted("\e[38;5;197m", "\e[39m")
  end

  def test_inlay_hint
    feed(:lsp_inlay_hints_for, [{ position: { line: 0, character: 7 }, label: ': String' }])
    out = @screen.send(:render_window, @win).gsub(/\e\[[\d;]*[a-zA-Z]/, '')
    assert_include out, '    remote: String = origin'
  end
end
