# frozen_string_literal: true

require_relative 'test_helper'

# A selection that reaches past the end of a line contains the line break.
# Expected values were taken from NeoVim.
class TestVisualLineBreak < Test::Unit::TestCase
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

  def test_delete_and_change
    assert_edit 'ab cd|ef|gh', 'v$d', 'ef|gh', [0, 0]
    assert_edit 'ab cd|ef|gh', 'wv$d', 'ab ef|gh', [0, 3]
    assert_edit 'ab cd|ef|gh', "wv$cX\e", 'ab Xef|gh'
    assert_edit 'あい|うえ', 'v$d', 'うえ'
    assert_edit 'ab|cd|ef', 'v$od', 'cd|ef'
    assert_edit 'ab cd|ef|gh', 'wv$d.', 'ab gh'
    assert_edit 'ab cd|ef|gh', 'wv$du', 'ab cd|ef|gh'
  end

  def test_empty_line
    assert_edit 'ab||cd', 'jvd', 'ab|cd', [1, 0]
  end

  def test_last_line_has_none
    assert_edit 'ab|cd', 'jv$d', 'ab|'
    assert_edit 'ab|cd', 'jv$y$p', 'ab|cdcd'
  end

  def test_yank_and_paste
    assert_edit 'ab cd|ef|gh', 'wv$y$p', 'ab cdcd||ef|gh', [0, 5]
    assert_edit 'ab cd|ef|gh', 'wv$yP', 'ab cd|cd|ef|gh', [0, 3]
    assert_edit 'ab|cd|ef', 'ywjv$p', 'ab|abef', [1, 1]
    assert_edit 'ab|cd|ef', 'v$"ay"ap', 'aab|b|cd|ef', [0, 1]
  end

  def test_moving_after_dollar
    assert_edit 'ab|cdef|gh', 'v$jd', 'gh'
    assert_edit 'ab|cd|ef', 'v$ld', 'cd|ef'
    assert_edit 'ab|cd|ef', 'v$hd', '|cd|ef'
    assert_edit 'abcd|ef|gh|ij', 'lllvjd', 'abcgh|ij'
  end

  def test_reselect
    assert_edit 'ab|cd|ef', "v$\egvd", 'cd|ef'
    assert_edit 'ab|cd|ef', 'v$ygvd', 'cd|ef'
  end

  def test_cursor_stays_on_the_line_after_leaving_visual_mode
    assert_edit 'ab|cd|ef', "v$\ex", 'a|cd|ef'
  end
end
