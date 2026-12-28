# frozen_string_literal: true

require_relative 'test_helper'

# Which registers deleted text goes to. Expected values were taken from NeoVim.
class TestDeleteRegisters < Test::Unit::TestCase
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

  def test_small_deletes
    assert_edit 'ab cd ef', 'dwyw"-P', 'ab cd ef'
    assert_edit 'ab cd', 'x"-p', 'ba cd'
    assert_edit 'ab cd', "sX\e\"-p", 'Xab cd'
    assert_edit 'ab cd ef', "cwX\e\"-p", 'Xab cd ef'
    assert_edit 'ab cd', "dwA\x12-\e", 'cdab '
  end

  def test_small_deletes_leave_the_numbered_registers_alone
    assert_edit 'ab cd ef|x|y', 'ddjdw"1P', 'x|ab cd ef|'
    assert_edit 'ab cd ef|x', 'dwdd"-P', 'ab x'
  end

  def test_some_motions_always_use_the_numbered_registers
    assert_edit '(c) d', 'd%"1P', '(c) d'
    assert_edit 'ab. cd', 'd)"1P', 'ab. cd'
  end
end
