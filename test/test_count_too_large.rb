# frozen_string_literal: true

require_relative 'test_helper'

# Commands that do nothing when there is less text than their count asks for.
# Expected values were taken from NeoVim.
class TestCountTooLarge < Test::Unit::TestCase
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

  def test_several_lines_from_the_last_line
    ['2dd', "2ccX\e", "2SX\e", '2>>', '2gUU'].each do |keys|
      assert_edit 'ab|cd', "G#{keys}", 'ab|cd'
    end
    assert_edit 'ab|cd|ef', 'j9dd', 'ab'
  end

  def test_replace
    assert_edit 'ab|cd', '9rx', 'ab|cd', [0, 0]
    assert_edit 'あい', '3rx', 'あい'
    assert_edit 'あい', '2rx', 'xx', [0, 1]
  end

  def test_replace_with_a_line_break
    assert_edit 'abc', "2r\r", '|c', [1, 0]
    assert_edit 'abc', "lr\r", 'a|c', [1, 0]
  end
end
