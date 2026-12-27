# frozen_string_literal: true

require_relative 'test_helper'

# Counts on `u` and Ctrl-R. Expected values were taken from NeoVim.
class TestUndoCount < Test::Unit::TestCase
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

  def test_undo_count
    assert_edit 'abcdef', 'xxx2u', 'bcdef'
    assert_edit 'a|b|c|d', 'dddddd2u', 'b|c|d'
    assert_edit 'abcdef', "ihi\ex2u", 'abcdef'
  end

  def test_redo_count
    assert_edit 'abcdef', "xxxuuu2\x12", 'cdef'
    assert_edit 'abcdef', "xxx3u2\x12", 'cdef'
  end

  def test_count_past_the_end_goes_as_far_as_it_can
    assert_edit 'abcdef', 'xx5u', 'abcdef'
    assert_edit 'abcdef', "xxx3u9\x12", 'def'
    assert_edit 'abcdef', '2u', 'abcdef'
  end

  def test_count_applies_once
    assert_edit 'abcdef', 'xxx2uu', 'abcdef'
    assert_edit 'abcdef', "xxx2u\x12", 'cdef'
    assert_edit 'abcdef', 'xxxx2ux', 'def'
  end

  def test_dot_repeats_the_change_and_not_the_undo
    assert_edit 'abcdef', 'xxxx2u.', 'def'
    assert_edit 'abcdef', "xxxxxuuuuu2\x12.", 'def'
  end
end
