# frozen_string_literal: true

require_relative 'test_helper'

# Space and Backspace go on to the next and the previous line. Expected values
# were taken from NeoVim.
class TestCharMotionAcrossLines < Test::Unit::TestCase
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

  def test_motion
    assert_edit 'ab|cd|ef', '$ ', 'ab|cd|ef', [1, 0]
    assert_edit 'ab||cd', '2 ', 'ab||cd', [1, 0]
    assert_edit 'ab|cd', '9 ', 'ab|cd', [1, 1]
    assert_edit 'あい|うえ', 'l ', 'あい|うえ', [1, 0]
    assert_edit 'ab|cd', "j\x7F", 'ab|cd', [0, 1]
    assert_edit 'ab|cd', "j\b", 'ab|cd', [0, 1]
    assert_edit 'ab||cd', "jj2\x7F", 'ab||cd', [0, 1]
    assert_edit 'ab|cd', "\x7F", 'ab|cd', [0, 0]
  end

  def test_operators
    assert_edit 'ab|cd', '$d ', 'a|cd'
    assert_edit 'ab|cd|ef', 'ld2 ', 'a|cd|ef'
    assert_edit 'ab|cd|ef', 'ld3 ', 'ad|ef'
    assert_edit 'ab|cd|ef', 'y3 P', 'ab|ab|cd|ef'
    assert_edit 'ab|cd|ef', "jd\x7F", 'abcd|ef'
    assert_edit 'ab|cd|ef', "jd2\x7F", 'acd|ef'
    assert_edit 'ab|cd|ef', "jd\x7Fu", 'ab|cd|ef'
  end

  def test_visual
    assert_edit 'ab|cd|ef', 'v5 d', 'ef'
    assert_edit 'ab|cd|ef', '$v d', 'acd|ef'
    assert_edit 'ab|cd|ef', "jv\x7Fd", 'abd|ef'
  end

  # A charwise delete of several lines without any text left is linewise.
  def test_delete_whole_lines
    assert_edit 'ab|cd|ef', 'd2w', 'ef'
    assert_edit 'ab|cd|ef', 'jd2b', 'cd|ef'
    assert_edit 'ab|cd|ef', "d/cd/e\rp", 'ef|ab|cd'
    assert_edit '(ab|cd)|ef', 'd%', '|ef'
  end
end
