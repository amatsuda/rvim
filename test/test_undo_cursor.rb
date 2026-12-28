# frozen_string_literal: true

require_relative 'test_helper'

# Where undo and redo put the cursor. Expected values were taken from NeoVim.
class TestUndoCursor < Test::Unit::TestCase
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

  LINES = 'abcd|efgh|ijkl'

  def test_undo_of_a_visual_change_goes_to_its_start
    ['lvjd', 'lvlld', 'lvllrx', 'lvjU', 'lVjd', "l\x16jld", "l\x16jlcX\e", "l\x16jlIX\e", "lvjcX\e"].each do |keys|
      assert_edit LINES, "#{keys}u", LINES, [0, 1]
    end
    assert_edit LINES, 'ggVGdu', LINES, [0, 0]
  end

  def test_undo_after_moving_away
    assert_edit LINES, 'jlxggu', LINES, [1, 1]
    assert_edit LINES, 'jlddggu', LINES, [1, 1]
  end

  def test_redo_goes_to_the_change
    assert_edit LINES, "jlxggu\x12", 'abcd|egh|ijkl', [1, 1]
    assert_edit LINES, "jddggu\x12", 'abcd|ijkl', [1, 0]
    assert_edit LINES, "lxjxgguu\x12\x12", 'acd|egh|ijkl', [1, 1]
  end
end
