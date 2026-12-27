# frozen_string_literal: true

require_relative 'test_helper'

# A count in front of a register. Expected values were taken from NeoVim.
class TestCountBeforeRegister < Test::Unit::TestCase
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

  def test_paste
    assert_edit 'ab cd', '"ayw2"aP', 'ab ab ab cd', [0, 5]
    assert_edit 'ab|cd', '"ayy2"ap', 'ab|ab|ab|cd'
    assert_edit 'ab cd', 'ylw2""P', 'ab aacd'
  end

  def test_delete_and_yank
    assert_edit 'abcdef', '3"ax', 'def'
    assert_edit 'abcdef', '2"_x', 'cdef'
    assert_edit 'a b c d e', '2"adwu"aP', 'a b a b c d e'
    assert_edit 'ab|cd|ef', '2"addp', 'ef|ab|cd'
    assert_edit 'ab|cd|ef', '2"ayyG"ap', 'ab|cd|ef|ab|cd'
  end

  def test_multiplies_with_the_count_of_the_command
    assert_edit 'abcdefgh', '2"a3x', 'gh'
    assert_edit 'a b c d e', '2"a2dw', 'e'
    assert_edit 'a b c d e', '2"ad2w', 'e'
  end

  def test_dot
    assert_edit 'abcdef', '2"ax.', 'ef'
    assert_edit 'abcdefghi', '2"ax3..', 'i'
    assert_edit 'abcdef', 'qq2"axq@q', 'ef'
  end

  def test_escape_drops_the_count
    assert_edit 'abcd', "2\"a\ex", 'bcd'
    assert_edit 'abcd', "2\"\ex", 'bcd'
  end

  def test_count_in_visual_mode_is_not_kept
    assert_edit 'ab|cd|ef', 'V2yp', 'ab|ab|cd|ef'
  end
end
