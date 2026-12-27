# frozen_string_literal: true

require_relative 'test_helper'

# > and < on a block selection. Expected values were taken from NeoVim.
class TestBlockShift < Test::Unit::TestCase
  def assert_edit(text, keys, expected, cursor = nil, width: 2, expandtab: true)
    lines = text.split('|')
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.settings.set(:shiftwidth, width)
    editor.settings.set(:tabstop, 4)
    editor.settings.set(:expandtab, expandtab)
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


  def test_right
    assert_edit 'abcd|efgh|ij', "l\x16j>", 'a  bcd|e  fgh|ij', [0, 1]
    assert_edit 'abcd|efgh', "l\x16j2>", 'a    bcd|e    fgh', [0, 1]
    assert_edit 'abcd|efgh', "ll\x16jh>", 'a  bcd|e  fgh', [0, 1]
    assert_edit 'あいう|abcdef', "jll\x16k>", 'あ  いう|ab  cdef', [0, 3]
  end

  def test_left_removes_only_blanks_from_the_edge_on
    assert_edit 'ab    cd|ef gh', "ll\x16j<", 'ab  cd|efgh', [0, 2]
    assert_edit 'ab    cd|ef    gh', "ll\x16j2<", 'abcd|efgh', [0, 2]
    assert_edit 'ab cd|ef gh', "l\x16j<", 'ab cd|ef gh', [0, 1]
    assert_edit '  ab|  cd', "l\x16j<", ' ab| cd', [0, 1]
  end

  def test_short_lines
    assert_edit 'abcd|e|abcd', "ll\x16jj>", 'ab  cd|e|ab  cd'
    assert_edit 'abcd||abcd', "l\x16jj>", 'a  bcd||a  bcd'
  end

  def test_tabs
    assert_edit 'abcd|efgh', "l\x16j>", "a\t bcd|e\t fgh", [0, 1], width: 4, expandtab: false
    assert_edit 'ab  cd|ef  gh', "ll\x16j>", "ab\t\tcd|ef\t\tgh", width: 4, expandtab: false
    assert_edit "a\t\tb|a\t\tb", "l\x16j<", "a\tb|a\tb", width: 4, expandtab: false
  end

  def test_dot_undo_and_reselect
    assert_edit 'abcd|efgh', "l\x16j>.", 'a    bcd|e    fgh'
    assert_edit 'abcd|efgh', "l\x16j>u", 'abcd|efgh'
    assert_edit 'abcd|efgh', "l\x16j>gvd", 'a bcd|e fgh'
  end
end
