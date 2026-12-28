# frozen_string_literal: true

require_relative 'test_helper'

# Ctrl-R, Ctrl-U and Ctrl-W while typing a command or a search.
class TestPromptRegister < Test::Unit::TestCase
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

  def test_registers
    assert_edit 'ab cb', "yiw:s/\x12\"/X/\r", 'X cb'
    assert_edit 'ab cb', "\"ayiw:s/\x12a/X/\r", 'X cb'
    assert_edit 'ab cb ab', "yiw$/\x12\"\rx", 'b cb ab'
    assert_edit 'ab cb', "yy:s/\x12\"\x7F/X/\r", 'Xb'
  end

  def test_the_word_under_the_cursor
    assert_edit 'ab cb', "w:s/\x12\x17/X/\r", 'ab X'
    assert_edit 'ab a.b', "w:s/\x12\x01/X/\r", 'ab X'
  end

  def test_escape_cancels_only_the_register
    assert_edit 'ab cb', ":s/\x12\eab/X/\r", 'X cb'
  end

  def test_deleting_while_typing
    assert_edit 'ab cb', ":foo\x15s/ab/X/\r", 'X cb'
    assert_edit 'ab cb', ":foo bar\x17\x17s/ab/X/\r", 'X cb'
    assert_edit 'ab cb', "/ab\x17cb\rx", 'ab b'
  end
end
