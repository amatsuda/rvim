# frozen_string_literal: true

require_relative 'test_helper'

# gu, gU, g~ and g? with counts, motions and dot. Expected values were taken from NeoVim.
class TestCaseOperatorCount < Test::Unit::TestCase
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

  def test_counts
    assert_edit 'a b c d e', '3gUw', 'A B C d e', [0, 0]
    assert_edit 'a b c d e', 'gU3w', 'A B C d e', [0, 0]
    assert_edit 'a b c d e', '2gU2w', 'A B C D e', [0, 0]
    assert_edit 'ab|cd|ef', '2gUU', 'AB|CD|ef'
    assert_edit 'ab|cd|ef', 'gU2U', 'AB|CD|ef'
    assert_edit 'ab|cd|ef', '2gUgU', 'AB|CD|ef'
  end

  def test_dot
    assert_edit 'ab cd ef', 'gUww.', 'AB CD ef', [0, 3]
    assert_edit 'ab cd ef', 'gUiww.', 'AB CD ef', [0, 3]
    assert_edit 'ab|cd|ef', 'gUUj2.', 'AB|CD|EF', [1, 0]
    assert_edit 'a b c d e', 'gU2w3.', 'A B C d e'
  end

  def test_linewise_motions
    assert_edit 'ab|cd|ef', 'gUj', 'AB|CD|ef'
    assert_edit 'ab|cd|ef', 'gU2j', 'AB|CD|EF'
    assert_edit 'ab|cd|ef', 'gUG', 'AB|CD|EF'
    assert_edit 'ab|cd|ef', 'jgUgg', 'AB|CD|ef'
  end

  def test_find_character
    assert_edit 'ab,cd', 'gUf,', 'AB,cd', [0, 0]
    assert_edit 'ab,cd', 'gUt,', 'AB,cd', [0, 0]
    assert_edit 'ab cd', 'gUfz', 'ab cd', [0, 0]
  end

  def test_undo_and_redo
    assert_edit 'ab cd', 'gUwu', 'ab cd', [0, 0]
    assert_edit 'ab cd', "gUwu\x12", 'AB cd'
  end

  def test_macro
    assert_edit 'ab cd ef', 'qqgUwwq@q', 'AB CD ef'
  end

  def test_escape_cancels
    assert_edit 'ab cd', "gU\ex", 'b cd'
  end

  def test_visual
    assert_edit 'ab cd', 'vlgU', 'AB cd', [0, 0]
    assert_edit 'AB cd', 'vlgu', 'ab cd', [0, 0]
    assert_edit 'AB cd', 'vlg~', 'ab cd', [0, 0]
    assert_edit 'ab|cd', 'Vg?', 'no|cd'
    assert_edit 'abc|def', "l\x16jgU", 'aBc|dEf'
  end
end
