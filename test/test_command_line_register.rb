# frozen_string_literal: true

require_relative 'test_helper'

# The `:` register. Expected values were taken from NeoVim.
class TestCommandLineRegister < Test::Unit::TestCase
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
    assert_edit 'ab|cb', ":s/b/X/\r\":p", 'as/b/X/X|cb', [0, 6]
    assert_edit 'ab|cb', ":s/b/X/\r\":P", 's/b/X/aX|cb', [0, 5]
    assert_edit 'ab|cb', ":s/b/X/\r\":2p", 'as/b/X/s/b/X/X|cb'
    assert_edit 'ab|cb', ":s/b/X/\rv\":p", 's/b/X/X|cb'
  end

  def test_repeating_the_command_keeps_it
    assert_edit 'ab|cb', ":s/b/X/\rj@:\":p", 'aX|cs/b/X/X'
  end

  def test_dot
    assert_edit 'ab|cb', ":s/b/X/\r\":pj.", 'as/b/X/X|cbs/b/X/'
  end

  def test_without_a_command
    assert_edit 'ab', '":p', 'ab'
  end

  def test_is_read_only
    assert_edit 'ab|cb', ":s/b/X/\r\":yy\":p", 'as/b/X/X|cb'
  end
end
