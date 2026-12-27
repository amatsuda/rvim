# frozen_string_literal: true

require_relative 'test_helper'

# `.` after a `:` command. Expected values were taken from NeoVim.
class TestDotAfterExCommand < Test::Unit::TestCase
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

  def test_repeats_the_change_before_the_command
    assert_edit 'ab|cb|db', "x:s/b/X/\rj.", 'X|b|db', [1, 0]
    assert_edit 'ab|cb|db|eb', "xVj:s/b/X/\rj.", 'X|cX|b|eb', [2, 0]
    assert_edit 'ab|cb|db|eb', "x:s/b/X/\rj@:j.", 'X|cX|b|eb', [2, 0]
    assert_edit 'ab|cb', "ihi\e:s/b/X/\rj.", 'hiaX|hicb'
    assert_edit 'a|b|c|d', "x:d\r.", '|c|d'
    assert_edit 'ab|cb', "x:a\rnew\r.\rj.", 'b|new|b'
  end

  def test_without_a_change_before_it
    assert_edit 'ab|cb', ":s/b/X/\rj.", 'aX|cb'
  end

  def test_change_made_by_normal
    assert_edit 'abcd|abcd', "dd:normal x\r.", 'cd'
  end

  def test_undo_command
    assert_edit 'abc|abc', "x:undo\r.", 'bc|abc'
  end
end
