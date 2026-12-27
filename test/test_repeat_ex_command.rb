# frozen_string_literal: true

require_relative 'test_helper'

# `@:`. Expected values were taken from NeoVim.
class TestRepeatExCommand < Test::Unit::TestCase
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

  def test_repeats_the_last_command
    assert_edit 'ab|cb|db', ":s/b/X/\rj@:", 'aX|cX|db', [1, 0]
    assert_edit 'ab|cb|db', ":s/b/X/\r/d\r@:", 'aX|cb|dX', [2, 0]
    assert_edit 'a|b|c|d|e|f', ":2,3d\r@:", 'a|f'
  end

  def test_at_sign_twice_repeats_it_again
    assert_edit 'ab|cb|db', ":s/b/X/\rj@:j@@", 'aX|cX|dX'
    assert_edit 'ab|cb|db|eb', "qqxq:s/b/X/\rj@:j@q", 'X|cX|b|eb'
  end

  def test_count
    assert_edit 'a|b|c|d|e|f', ":d\r3@:", 'e|f'
    assert_edit 'a|b|c|d|e|f', ":d\r@:2@@", 'e|f'
  end

  def test_is_one_undo_step
    assert_edit 'a|b|c|d|e|f', ":d\r3@:u", 'b|c|d|e|f'
    assert_edit 'a|b|c|d|e|f', ":d\r@:uu", 'a|b|c|d|e|f'
    assert_edit 'a|b|c|d|e|f', ":d\r@:u\x12", 'c|d|e|f'
  end

  def test_with_confirmation
    assert_edit 'ab ab|cb cb', ":s/b/X/c\ryj@:y", 'aX ab|cX cb'
  end

  def test_in_a_macro
    assert_edit 'ab|cb|db|eb', ":s/b/X/\rqqj@:qj@q", 'aX|cX|db|eX'
  end

  def test_dot_does_not_repeat_it
    assert_edit 'ab|cb|db', ":s/b/X/\rjxj@:.", 'aX|b|X'
  end

  def test_normal_that_repeats_itself_ends
    assert_edit 'abc', ":normal x@:\r", 'c'
  end

  def test_without_a_previous_command
    assert_edit 'ab', '@:', 'ab', [0, 0]
  end
end
