# frozen_string_literal: true

require_relative 'test_helper'

# ( and ). Expected values were taken from NeoVim.
class TestSentenceMotion < Test::Unit::TestCase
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

  def test_delete_to_a_sentence_on_the_last_line
    assert_edit 'aaa. bbb', 'd)', 'bbb', [0, 0]
    assert_edit 'a. b', 'd)', 'b', [0, 0]
    assert_edit 'aaa. bbb. ccc', 'wd)', 'aaabbb. ccc', [0, 3]
    assert_edit 'aaa.  bbb', "c)X\e", 'Xbbb'
    assert_edit 'aaa.|bbb', 'd)', 'bbb'
  end

  def test_delete_to_the_end_of_the_buffer
    assert_edit 'aaa bbb', 'd)', ''
    assert_edit '日本 語', 'd)', ''
    assert_edit 'aaa bbb', 'd}', ''
  end

  def test_backward_from_the_start_of_a_sentence
    assert_edit 'aaa. bbb. c', '$(', 'aaa. bbb. c', [0, 5]
    assert_edit 'aaa. bbb. c', '$((', 'aaa. bbb. c', [0, 0]
    assert_edit 'aaa.|bbb.|c', 'jj(', 'aaa.|bbb.|c', [1, 0]
    assert_edit 'aaa. bbb. c', '$d(', 'aaa. c', [0, 5]
  end
end
