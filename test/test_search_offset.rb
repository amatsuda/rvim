# frozen_string_literal: true

require_relative 'test_helper'

# /pattern/offset. Expected values were taken from NeoVim.
class TestSearchOffset < Test::Unit::TestCase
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

  CD = 'ab cd ab cd'

  def assert_cursor(text, keys, cursor)
    assert_edit text, keys, text, cursor
  end

  def test_characters
    { 'e' => 4, 'e+1' => 5, 'e-1' => 3, 's+1' => 4, 'b+1' => 4, 's-1' => 2, '' => 3 }.each do |offset, column|
      assert_cursor CD, "/cd/#{offset}\r", [0, column]
    end
    assert_cursor CD, "$?cd?e\r", [0, 4]
    assert_cursor 'あい うえ お', "/うえ/e\r", [0, 10]
    assert_cursor 'ab|cd', "/cd/s-1\r", [0, 1]
    assert_cursor 'ab cd', "/cd/e+5\r", [0, 4]
  end

  def test_lines
    { '+1' => 2, '+' => 2, '2' => 3, '0' => 1, '-' => 0 }.each do |offset, line|
      assert_cursor 'ab|cd|ef|gh', "/cd/#{offset}\r", [line, 0]
    end
  end

  def test_repeating
    assert_cursor CD, "/cd/e\rn", [0, 10]
    assert_cursor CD, "/cd/e\rN", [0, 10]
    assert_cursor CD, "/cd/e\r/\r", [0, 10]
    assert_cursor CD, "/cd/e\r//\r", [0, 9]
    assert_cursor CD, "/cd\r//e\r", [0, 4]
    assert_cursor CD, "/cd/e\r*", [0, 9]
    assert_cursor 'a cd cd cd', "/cd/e\r2n", [0, 9]
  end

  def test_operators
    assert_edit CD, "d/cd/e\r", ' ab cd'
    assert_edit CD, "d/cd/s+1\r", 'd ab cd'
    assert_edit CD, "c/cd/e\rX\e", 'X ab cd'
    assert_edit CD, "d/cd/e\r.", ''
    assert_edit CD, "/cd/e\r0dn", ' ab cd'
    assert_edit CD, "v/cd/e\rd", ' ab cd'
    assert_edit 'ab|cd|ef|gh', "ld/cd/+1\r", 'gh'
    assert_edit 'ab|cd|ef', "y/cd/0\rP", 'ab|cd|ab|cd|ef'
  end

  def test_another_search_after_a_semicolon
    assert_cursor 'ab cd xy ab', "/cd/;/ab\r", [0, 9]
    assert_cursor 'ab cd ef ab', "/cd/;?ab\r", [0, 0]
    assert_edit 'ab cd', "/cd/;/zz\rx", 'b cd'
  end

  def test_slashes_in_the_pattern
    assert_cursor 'ab a/b cd', "/a\\/b\r", [0, 3]
    assert_cursor 'ab a/b cd', "/a\\/b/e\r", [0, 5]
    assert_cursor 'ab a/b cd', "/[/]\r", [0, 4]
    assert_cursor 'ab a/b cd', "$?a/b\r", [0, 3]
    assert_cursor 'in /usr/bin', "/usr/bin\r", [0, 4]
  end
end
