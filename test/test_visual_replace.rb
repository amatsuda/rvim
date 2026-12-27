# frozen_string_literal: true

require_relative 'test_helper'

# Visual `r`. Expected values were taken from NeoVim.
class TestVisualReplace < Test::Unit::TestCase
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

  def test_charwise
    assert_edit 'abcdef', 'lvllrx', 'axxxef', [0, 1]
    assert_edit 'abcdef', '$vhhrx', 'abcxxx', [0, 3]
    assert_edit 'abcdef', 'v$rx', 'xxxxxx', [0, 0]
    assert_edit 'abc|def|ghi', 'lvjrx', 'axx|xxf|ghi', [0, 1]
  end

  def test_linewise
    assert_edit 'abc||ghi', 'Vjjrx', 'xxx||xxx', [0, 0]
  end

  def test_blockwise
    assert_edit 'abcd|e|ijkl', "l\x16ljjrx", 'axxd|e|ixxl', [0, 1]
    assert_edit 'abcd|efgh', "l\x16jr\r", 'a|cd|e|gh', [0, 0]
  end

  def test_multibyte
    assert_edit 'あいう', 'vlrx', 'xxう', [0, 0]
    assert_edit 'abc', 'vlrあ', 'ああc', [0, 0]
    assert_edit 'ab cd', 'vlrあgvd', ' cd'
  end

  def test_command_characters_are_replacements
    assert_edit 'abcdef', 'vlrd', 'ddcdef'
    assert_edit 'abcdef', 'vlrvrz', 'zvcdef'
  end

  def test_escape_keeps_the_selection
    assert_edit 'abcdef', "vlr\ex", 'cdef'
  end

  def test_count_is_ignored
    assert_edit 'abcdef', 'vl3rx', 'xxcdef', [0, 0]
  end

  def test_keeps_the_register
    assert_edit 'abcdef', 'yyvlrxp', 'xxcdef|abcdef'
  end

  def test_repeat_undo_and_reselect
    assert_edit 'abcdefghij', 'vlrx3l.', 'xxcxxfghij'
    assert_edit 'abcdefghij', 'vlrx3l2.', 'xxcxxxxxij'
    assert_edit 'abcdef', 'vlr.w.', '....ef'
    assert_edit 'abcdef', 'vlrxu', 'abcdef'
    assert_edit 'abcdef', 'vlrxgvd', 'cdef'
  end
end
