# frozen_string_literal: true

require_relative 'test_helper'

# Which commands keep the column that j and k go to. Expected values were
# taken from NeoVim, where the x at the end shows the column.
class TestWantColumnKeys < Test::Unit::TestCase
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

  LINES = 'abcd|a|abcd|abcd'

  # The keys are typed on the short second line.
  def test_commands_that_set_a_new_column_without_moving
    { '0' => 'a', '^' => 'a', 'yl' => 'a', "ib\e" => 'ba', "v\e" => 'a', 'rx' => 'x', '~' => 'A', ":s/a/b/\r" => 'b' }.each do |keys, line|
      assert_edit LINES, "llj#{keys}j", "abcd|#{line}|abcd|abcd", [2, 0]
    end
  end

  def test_commands_that_keep_the_column
    ["\e", 'ma', 'l', 'h', "3\e", ":nohl\r"].each do |keys|
      assert_edit LINES, "llj#{keys}j", LINES, [2, 2]
    end
  end

  def test_dollar_stays_at_the_end
    assert_edit 'abc|a|abcdef|abc', '$jjx', 'abc|a|abcde|abc', [2, 4]
    assert_edit 'abc|a|abcdef', '$2jx', 'abc|a|abcde'
    assert_edit 'abc|a|abcdef', '$gjgjx', 'abc|a|abcde'
    assert_edit 'abc|a|abcdef|abc', '$vjjd', 'ababc'
    assert_edit 'abc|a|abcdef|abc', "$\x16jjd", 'ab|a|ab|abc'
  end

  def test_column_beyond_the_line
    assert_edit 'ab|a|abcdef', '5|jjx', 'ab|a|abcdf'
  end

  def test_gj_keeps_the_column
    assert_edit LINES, 'llgjgjx', 'abcd|a|abd|abcd'
  end
end
