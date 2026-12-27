# frozen_string_literal: true

require_relative 'test_helper'

# Undoing an operator with a text object. Expected values were taken from NeoVim.
class TestUndoTextObject < Test::Unit::TestCase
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

  def test_undo_text_object
    assert_edit 'ab cd ef', 'wdiwu', 'ab cd ef', [0, 3]
    assert_edit 'ab(cd)ef', 'xfcdi(u', 'b(cd)ef'
    assert_edit 'ab cd ef', 'xgUiwu', 'b cd ef'
    assert_edit 'ab|cd||e', '>ipu', 'ab|cd||e'
    assert_edit 'ab cd ef', "ciwXY\eu", 'ab cd ef'
  end

  def test_redo_text_object
    assert_edit 'ab cd ef', "diwu\x12", ' cd ef'
  end
end
