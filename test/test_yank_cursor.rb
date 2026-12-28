# frozen_string_literal: true

require_relative 'test_helper'

# Where a yank leaves the cursor. Expected values were taken from NeoVim.
class TestYankCursor < Test::Unit::TestCase
  def assert_edit(text, keys, expected, cursor = nil)
    lines = text.split('|')
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    editor.instance_variable_set(:@undo_redo_index, 0)
    editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      sym = editor.send(:synthesize_key, ch).method_symbol
      editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal expected, editor.buffer_of_lines.join('|'), keys
    assert_equal cursor, [editor.line_index, editor.byte_pointer], keys if cursor
  end

  LINES = 'abcd|efgh|ijkl'

  def test_yanking_lines_down_does_not_move_the_cursor
    ['yy', '2yy', '"ayy', 'yj', 'y+', 'y_', 'yG'].each do |keys|
      assert_edit LINES, "ll#{keys}", LINES, [0, 2]
    end
    assert_edit 'あいう|えおか', 'llyy', 'あいう|えおか', [0, 6]
  end

  def test_yanking_lines_up_goes_to_the_first_line
    assert_edit LINES, 'jllyk', LINES, [0, 2]
    assert_edit 'abcd|ef|ijkl', 'jjlllyk', 'abcd|ef|ijkl', [1, 1]
  end

  def test_visual_lines
    assert_edit LINES, 'jllVky', LINES, [0, 2]
    assert_edit LINES, 'llVjy', LINES, [0, 0]
  end

  def test_yank_still_pastes_whole_lines
    assert_edit LINES, 'llyyjp', 'abcd|efgh|abcd|ijkl', [2, 0]
    assert_edit LINES, 'llyjP', 'abcd|efgh|abcd|efgh|ijkl', [0, 0]
  end
end
