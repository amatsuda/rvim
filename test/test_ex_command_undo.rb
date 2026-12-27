# frozen_string_literal: true

require_relative 'test_helper'

# A `:` command is one undo step. Expected values were taken from NeoVim.
class TestExCommandUndo < Test::Unit::TestCase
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

  def test_undo_takes_back_only_the_command
    assert_edit 'ab|cb|db', "x:%s/b/X/\ru", 'b|cb|db'
    assert_edit 'ab|cb|db', "x:%s/b/X/\ruu", 'ab|cb|db'
    assert_edit 'ab|cb|db', "x:%s/b/X/\r:%s/X/Y/\ru", 'X|cX|dX'
    assert_edit 'abcd|abcd', "x:g/b/d\ru", 'bcd|abcd'
    assert_edit 'c|b|a', "jx:sort\ru", 'c||a'
    assert_edit 'ab|cd', ":a\rnew\r.\ru", 'ab|cd'
  end

  def test_undo_of_the_first_change
    assert_edit 'ab|cb|db', ":%s/b/X/\ru", 'ab|cb|db'
  end

  def test_redo
    assert_edit 'ab|cb|db', ":%s/b/X/\ru\x12", 'aX|cX|dX'
    assert_edit 'abcd', "xxuu:set nu\r\x12", 'bcd'
  end

  def test_normal_is_one_step
    assert_edit 'abcd|abcd', "x:%normal xx\ru", 'bcd|abcd'
  end

  def test_undo_and_redo_commands
    assert_edit 'abcd', "xx:undo\r", 'bcd'
    assert_edit 'abcd', "xx:undo\r:redo\r", 'cd'
    assert_edit 'abcd', "xx:undo\r:redo\ru", 'bcd'
    assert_edit 'abcd', "xxuu:redo\r\x12", 'cd'
    assert_edit 'abcd', "xx:undo\rxu", 'bcd'
  end

  def test_a_command_that_changes_nothing
    assert_edit 'ab', "x:s/zz/Q/e\ru", 'ab'
  end

  def test_substitute_with_confirmation_is_one_step
    assert_edit 'ab|cb|db', "x:%s/b/X/c\ryyyu", 'b|cb|db'
    assert_edit 'ab|cb|db', "x:%s/b/X/c\ryqu", 'b|cb|db'
    assert_edit 'ab|cb|db', "x:%s/b/X/c\ryy\eu", 'b|cb|db'
  end

  def test_mapping_with_a_callback
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.instance_variable_set(:@buffer_of_lines, [+'abc'])
    editor.instance_variable_set(:@undo_redo_history, [[[+'abc'], 0, 0]])
    editor.instance_variable_set(:@undo_redo_index, 0)
    editor.config.editing_mode = :vi_command
    callback = -> { Rvim::Command.execute(editor, Rvim::Command.parse('s/c/X/')) }
    editor.keymap.add([:normal], 'Q', '', recursive: false, silent: false, callback: callback)
    { 'xQ' => 'bX', 'u' => 'bc' }.each do |keys, expected|
      keys.each_char { |ch| editor.feed_key(ch) }
      assert_equal [expected], editor.buffer_of_lines, keys
    end
  end
end
