# frozen_string_literal: true

require_relative 'test_helper'

# Expected values were taken from NeoVim.
class TestPasteCount < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
  end

  def type(keys)
    keys.each_char do |ch|
      sym = @editor.send(:synthesize_key, ch).method_symbol
      @editor.update(Reline::Key.new(ch, sym, false))
    end
  end

  def assert_paste(lines, text, kind, keys, expected, cursor = nil)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    @editor.instance_variable_set(:@undo_redo_index, 0)
    @editor.config.editing_mode = :vi_command
    @editor.write_register(text, kind)
    type(keys)
    assert_equal expected, @editor.buffer_of_lines, keys
    assert_equal cursor, [@editor.line_index, @editor.byte_pointer], keys if cursor
  end

  def test_charwise
    assert_paste ['xy'], 'AB', :char, '3p', ['xABABABy'], [0, 6]
    assert_paste ['xy'], 'AB', :char, '3P', ['ABABABxy'], [0, 5]
    assert_paste [''], 'あ', :char, '3p', ['あああ'], [0, 6]
    assert_paste %w[x y], "A\nB", :char, '2p', %w[xA BA B y]
    assert_paste %w[x y], "A\nB", :char, '2P', %w[A BA Bx y]
  end

  def test_linewise
    assert_paste %w[x y], 'L', :line, '2p', %w[x L L y], [1, 0]
    assert_paste %w[x y], 'L', :line, '2P', %w[L L x y], [0, 0]
    assert_paste %w[x y], "L\nM", :line, '2p', %w[x L M L M y], [1, 0]
  end

  def test_blockwise
    assert_paste %w[xy zw], %w[A B], :block, '2p', %w[xAAy zBBw], [0, 1]
    assert_paste %w[xy zw], %w[A B], :block, '2P', %w[AAxy BBzw], [0, 0]
  end

  def test_undo
    assert_paste ['xy'], 'A', :char, '2pu', ['xy']
  end

  def test_cursor_lands_on_the_first_nonblank_of_pasted_lines
    assert_paste ['x'], '  a', :line, 'p', ['x', '  a'], [1, 2]
    assert_paste ['x'], '  a', :line, 'P', ['  a', 'x'], [0, 2]
    assert_paste ['x'], '  ', :line, 'p', ['x', '  '], [1, 1]
    assert_paste %w[x y], '  a', :line, 'Vp', ['  a', 'y'], [0, 2]
    assert_paste ['xyz'], '  a', :line, 'lvp', ['x', '  a', 'z'], [1, 2]
  end

  def test_empty_line
    assert_paste %w[x y], '', :line, 'p', ['x', '', 'y'], [1, 0]
    assert_paste %w[x y], '', :line, '2P', ['', '', 'x', 'y'], [0, 0]
    assert_paste ['x'], '', :char, 'p', ['x'], [0, 0]
  end
end
