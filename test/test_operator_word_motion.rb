# frozen_string_literal: true

require_relative 'test_helper'

# Operators with w and e at the end of a line. Expected values were taken from
# NeoVim.
class TestOperatorWordMotion < Test::Unit::TestCase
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

  def test_last_character_of_the_buffer
    assert_edit 'ab cd', '$dw', 'ab c', [0, 3]
    assert_edit 'ab cd', '$dW', 'ab c', [0, 3]
    assert_edit 'ab cd', '$de', 'ab c', [0, 3]
    assert_edit 'ab cd', '$d2w', 'ab c', [0, 3]
    assert_edit 'あい', '$dw', 'あ', [0, 0]
    assert_edit 'a', 'dw', '', [0, 0]
    assert_edit 'ab cd', '$ywP', 'ab cdd'
    assert_edit 'ab cd', '$dw.', 'ab ', [0, 2]
  end

  def test_last_character_of_a_line
    assert_edit 'ab cd|x', '$dw', 'ab c|x', [0, 3]
    assert_edit '漢字|x', 'ldw', '漢|x', [0, 0]
  end

  def test_does_not_join_the_next_line
    assert_edit 'ab cd|  x', 'wdw', 'ab |  x', [0, 2]
    assert_edit 'ab cd  |  x', 'wdw', 'ab |  x', [0, 2]
    assert_edit 'ab cd|  |x', 'wdw', 'ab |  |x', [0, 2]
    assert_edit 'ab |  x', "$cwQ\e", 'abQ|  x'
    assert_edit 'ab cd|  x', 'wywP', 'ab cdcd|  x', [0, 4]
  end

  def test_count_across_lines
    assert_edit 'ab|  x y', 'd2w', 'y'
    assert_edit 'ab cd||x', 'wd2w', 'ab |x', [0, 2]
    assert_edit 'a||b', 'jdw', 'a|b', [1, 0]
  end

  def test_linewise_operator_leaves_the_next_line_alone
    assert_edit 'ab|  x', '>w', '  ab|  x'
  end

  def test_change_case
    assert_edit 'ab cde', 'wgUw', 'ab CDE', [0, 3]
    assert_edit 'ab cd', '$gUw', 'ab cD'
    assert_edit 'ab cde|  fg', 'wgUw', 'ab CDE|  fg'
  end

  def test_cursor_stays_on_the_line
    { 'wde' => 'ab ', 'wd$' => 'ab ', 'wdiw' => 'ab ' }.each do |keys, expected|
      assert_edit 'ab cd', keys, expected, [0, 2]
    end
    assert_edit 'ab cd|x', 'wdaw', 'ab|x', [0, 1]
    assert_edit 'ab cd', "wd$ax\e", 'ab x'
    assert_edit 'ab cd', "wCx\e", 'ab x'
  end
end
