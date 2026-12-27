# frozen_string_literal: true

require_relative 'test_helper'

# `.` and macros with the `!` operator. Expected values were taken from NeoVim.
class TestFilterRepeat < Test::Unit::TestCase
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

  def test_dot
    assert_edit 'b|a|d|c', "!jsort\r2j.", 'a|b|c|d'
    assert_edit 'b|a|d|c', "!!tr a-z A-Z\rj.", 'B|A|d|c'
    assert_edit 'b|a|d|c', "!!tr a-z A-Z\rj:s/$/_/\rj.", 'B|a_|D|c'
  end

  def test_macro
    assert_edit 'b|a|d|c', "qx!jsort\rq2j@x", 'a|b|c|d'
  end
end
