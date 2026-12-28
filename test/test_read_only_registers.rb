# frozen_string_literal: true

require_relative 'test_helper'

# Commands that would write to "% or ": fail and leave the text alone.
# Expected values were taken from NeoVim.
class TestReadOnlyRegisters < Test::Unit::TestCase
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

  def test_delete_and_yank
    ['"%dd', '"%x', '"%D', 'v"%d', 'V"%d', '"%yy', '":dd'].each do |keys|
      assert_edit 'ab cd|x', keys, 'ab cd|x'
    end
  end

  def test_the_register_applies_once
    assert_edit 'ab cd|x', '"%ddx', 'b cd|x'
  end

  def test_change_only_inserts
    assert_edit 'ab cd|x', "\"%cwZ\e", 'Zab cd|x'
    assert_edit 'ab cd|x', "\"%sZ\e", 'Zab cd|x'
  end
end
