# frozen_string_literal: true

require_relative 'test_helper'

# Expected values were taken from NeoVim.
class TestCountedInsert < Test::Unit::TestCase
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

  def assert_insert(text, keys, expected, cursor = nil)
    lines = text.split('|')
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    @editor.instance_variable_set(:@undo_redo_index, 0)
    @editor.config.editing_mode = :vi_command
    type(keys)
    assert_equal expected, @editor.buffer_of_lines.join('|'), keys
    assert_equal cursor, [@editor.line_index, @editor.byte_pointer], keys if cursor
  end

  def test_insert_commands
    assert_insert 'xy', "3ihi\e", 'hihihixy', [0, 5]
    assert_insert 'xy', "3ahi\e", 'xhihihiy', [0, 6]
    assert_insert '  xy', "3Ihi\e", '  hihihixy', [0, 7]
    assert_insert 'xy', "3Ahi\e", 'xyhihihi', [0, 7]
    assert_insert 'xy', "12i-\e", "#{'-' * 12}xy", [0, 11]
    assert_insert 'xy', "2aあ\e", 'xああy', [0, 4]
  end

  def test_open_line_commands
    assert_insert 'xy|z', "3ohi\e", 'xy|hi|hi|hi|z', [3, 1]
    assert_insert 'xy|z', "3Ohi\e", 'hi|hi|hi|xy|z', [2, 1]
    assert_insert 'xy|z', "3oa\rb\e", 'xy|a|b|a|b|a|b|z', [6, 0]
    assert_insert 'xy|z', "3o\e", 'xy||||z', [3, 0]
  end

  def test_repeats_the_resulting_text
    assert_insert 'xy', "3ia\rb\e", 'a|ba|ba|bxy', [3, 0]
    assert_insert 'xy', "3iab\x7Fc\e", 'acacacxy', [0, 5]
    assert_insert 'xy', "3i\e", 'xy', [0, 0]
  end

  def test_count_applies_to_one_insert
    assert_insert 'xy', "3ihi\eia\e", 'hihihaixy', [0, 5]
    assert_insert 'abc def', "2cwX\e", 'X'
  end

  def test_ctrl_c_drops_the_count
    assert_insert 'xy', '3ihi', 'hixy'
    @editor.handle_ctrl_c_interrupt
    assert_equal ['hixy'], @editor.buffer_of_lines
    type("0ia\e")
    assert_equal ['ahixy'], @editor.buffer_of_lines
  end

  def test_moving_the_cursor_drops_the_count
    assert_insert 'xy', '3ihi', 'hixy'
    @editor.update(Reline::Key.new("\e[D", :rvim_arrow_left, false))
    type("\e")
    assert_equal ['hixy'], @editor.buffer_of_lines
  end

  def test_undo_takes_one_step
    assert_insert 'xy', "3ihi\eu", 'xy'
  end

  def test_dot
    assert_insert 'xy|z', "3ohi\ej.", 'xy|hi|hi|hi|z|hi|hi|hi'
    assert_insert 'xy|zw', "2Ahi\e3.", 'xyhihihihihi|zw', [0, 11]
    assert_insert 'xy', "ihi\e3.", 'hhihihiixy', [0, 6]
    assert_insert 'xy', "3ihi\e2..", 'hihihhihhihiiixy', [0, 11]
  end

  def test_gI
    assert_insert '  xy', "l3gIa\e", 'aaa  xy', [0, 2]
    assert_insert '  xy', "2gIa\eu", '  xy'
    assert_insert '  xy', "l2gIa\e.", 'aaaa  xy', [0, 1]
    assert_insert '  xy', "gIa\e3.", 'aaaa  xy', [0, 2]
  end

  def test_replace_mode
    assert_insert 'abcdef', "3RX\e", 'XXXdef', [0, 2]
    assert_insert 'abcdef', "2Rxy\e", 'xyxyef', [0, 3]
    assert_insert 'abc', "3Rxy\e", 'xyxyxy', [0, 5]
    assert_insert 'abcdef', "2Rxyz\x7F\e", 'xyxyef', [0, 3]
    assert_insert 'あいう', "2Rx\e", 'xxう', [0, 1]
    assert_insert 'ab|cd', "2Rx\ry\e", 'x|yx|y|cd', [2, 0]
    assert_insert 'abc', "3R\e", 'abc', [0, 0]
    assert_insert 'abcdef', "3RX\eu", 'abcdef'
    assert_insert 'abcdef', "2RX\el3.", 'XXXXXf', [0, 4]
  end
end
