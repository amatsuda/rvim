# frozen_string_literal: true

require_relative 'test_helper'

# Counts on $, D, C and Y, and g_ and other g motions in visual mode. Expected
# values were taken from NeoVim.
class TestEndOfLineCount < Test::Unit::TestCase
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

  LINES = 'ab|cd|ef|gh'

  def test_dollar
    assert_edit LINES, '2$', LINES, [1, 1]
    assert_edit 'ab|cd|ef', '9$', 'ab|cd|ef', [2, 1]
    assert_edit LINES, 'ld2$', 'a|ef|gh'
    assert_edit LINES, 'v2$d', 'ef|gh'
  end

  def test_shifted_operators
    assert_edit LINES, '2D', 'ef|gh'
    assert_edit LINES, 'l2D', 'a|ef|gh'
    assert_edit LINES, "l2CX\e", 'aX|ef|gh'
    assert_edit LINES, 'l2YP', 'ab|cdb|cd|ef|gh'
    assert_edit LINES, 'G2D', LINES
  end

  def test_g_motions
    assert_edit '  ab cd  ', 'g$', '  ab cd  ', [0, 8]
    assert_edit '  ab cd  ', '$g0', '  ab cd  ', [0, 0]
    assert_edit '  ab cd  ', '$g^', '  ab cd  ', [0, 2]
    assert_edit 'ab|cd', 'dg$', '|cd'
  end

  def test_g_motions_in_visual_mode
    assert_edit 'ab cd  |ef', 'vg_d', '  |ef'
    assert_edit 'ab|cd  |ef', 'v2g_d', '  |ef'
    assert_edit 'a  b  |c', '$vged', 'a  |c'
    assert_edit 'ab|cd', "vlg_\ex", 'a|cd'
  end
end
