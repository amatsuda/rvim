# frozen_string_literal: true

require_relative 'test_helper'

# Searches as motions, alone and after an operator. Expected values were taken from NeoVim.
class TestSearchMotion < Test::Unit::TestCase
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

  def test_operators
    assert_edit 'ab cd ab', "d/cd\r", 'cd ab', [0, 0]
    assert_edit 'ab cd ab', "$d?cd\r", 'ab b', [0, 3]
    assert_edit 'ab cd ab', "c/cd\rX\e", 'Xcd ab'
    assert_edit 'ab cd ab', "y/cd\rP", 'ab ab cd ab'
    assert_edit 'ab cd ab', "gU/cd\r", 'AB cd ab'
    assert_edit 'あい うえ', "d/うえ\r", 'うえ'
  end

  def test_across_lines
    assert_edit 'ab|cd|ef', "ld/f\r", 'af', [0, 1]
    assert_edit 'ab|cd|ef', "d/ef\r", 'ef'
    assert_edit 'ab|cd|ef', "ld/ef\r", 'a|ef'
    assert_edit 'ab|cd|ef', "jd?ab\r", 'cd|ef'
    assert_edit 'ab|cd|ef', ">/ef\r", '  ab|  cd|ef'
  end

  def test_counts
    assert_edit 'ab cd ab cd e', "d2/cd\r", 'cd e'
    assert_edit 'ab cd ab cd e', "2d/cd\r", 'cd e'
    assert_edit 'ab cd ab cd e', "/cd\r0d2n", 'cd e'
    assert_edit 'a cd cd cd', "2/cd\r", 'a cd cd cd', [0, 5]
    assert_edit 'a cd cd cd', "/cd\r2n", 'a cd cd cd', [0, 8]
  end

  def test_not_found_or_cancelled
    assert_edit 'ab cd', "d/zz\rx", 'b cd'
    assert_edit 'ab cd', "d/cd\ex", 'b cd'
    assert_edit 'ab cd', "d/cd\e/cd\r", 'ab cd', [0, 3]
    assert_edit 'ab cd', "d/\x7Fx", 'b cd'
  end

  def test_dot_undo_and_macro
    assert_edit 'ab cd ab cd e', "d/cd\r.", 'cd e'
    assert_edit 'ab cd ab cd e', "qqd/cd\rq@q", 'cd e'
    assert_edit 'ab cd', "xd/cd\ruu", 'ab cd'
    assert_edit 'ab cd ab cd', "d/cd\ru\x12", 'cd ab cd'
  end

  def test_register
    assert_edit 'ab cd ab', "\"ad/cd\r$\"ap", 'cd abab '
  end

  def test_starts_after_the_cursor
    assert_edit 'cd ab cd', "/cd\r", 'cd ab cd', [0, 6]
    assert_edit 'abcd', "$?cd\r", 'abcd', [0, 2]
  end

  def test_empty_pattern_is_the_last_one
    assert_edit 'ab cd ab cd e', "/cd\r0d/\r", 'cd ab cd e'
  end

  def test_n_after_an_edit
    assert_edit 'a cd b cd', "/cd\r0iXX \enx", 'a cd b cd'.sub('a cd', 'XX a d')
  end
end
