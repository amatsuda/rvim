# frozen_string_literal: true

require_relative 'test_helper'

# `gv` after an operator. Expected values were taken from NeoVim.
class TestReselectAfterOperator < Test::Unit::TestCase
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

  def test_selects_the_same_text_again
    assert_edit 'abcdef', 'vlygvd', 'cdef'
    assert_edit 'abcdef', 'vlUgvd', 'cdef'
    assert_edit 'abcdef', 'lvhygvd', 'cdef'
    assert_edit 'abc|def|ghi', 'Vjygvd', 'ghi'
    assert_edit 'abc|def|ghi', 'Vj>gvd', 'ghi'
  end

  def test_block
    assert_edit 'あいうえ|abcdefgh', "l\x16ljygvd", 'あ え|abfgh'
    assert_edit 'abcdef|abcd|abcdef', "l\x16$jjygvd", 'a|a|a'
  end
end
