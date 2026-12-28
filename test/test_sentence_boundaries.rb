# frozen_string_literal: true

require_relative 'test_helper'

# Where ( and ) stop. Expected values were taken from NeoVim.
class TestSentenceBoundaries < Test::Unit::TestCase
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

  def test_paragraphs
    assert_edit 'ab||  cd', 'jj$(', 'ab||  cd', [2, 2]
    assert_edit 'ab||  cd', 'jj$((', 'ab||  cd', [1, 0]
    assert_edit 'ab|||cd', '))', 'ab|||cd', [3, 0]
    assert_edit 'ab||cd', 'Gd(', 'ab|cd'
    assert_edit 'ab. cd||ef', 'Gd2(', 'ab. |ef'
  end

  def test_punctuation_within_words
    assert_edit '3.14 is pi. ab', ')', '3.14 is pi. ab', [0, 12]
    assert_edit 'He (said.) ab', ')', 'He (said.) ab', [0, 11]
  end

  def test_start_of_the_buffer
    assert_edit '  ab cd. ef', 'fc(', '  ab cd. ef', [0, 0]
    assert_edit 'あい. うえ', ')', 'あい. うえ', [0, 8]
  end
end
