# frozen_string_literal: true

require_relative 'test_helper'

# Blocks are rectangles on the screen, also on lines that mix characters of
# different widths. Expected values were taken from NeoVim.
class TestBlockColumns < Test::Unit::TestCase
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

  WIDE = 'abcdefgh|あいうえ|abcdefgh'

  def test_delete
    assert_edit 'あいうえ|abcdefgh', "l\x16jd", 'あうえ|abefgh', [0, 3]
    assert_edit 'あいう|abcdefgh', "\x16ljd", ' う|defgh', [0, 0]
    assert_edit WIDE, "l\x16ljjd", 'adefgh|  うえ|adefgh', [0, 1]
    assert_edit WIDE, "l\x16jjd", 'acdefgh| いうえ|acdefgh', [0, 1]
    assert_edit 'éa|abcd', "l\x16jd", 'é|acd', [0, 0]
  end

  def test_yank_and_paste
    assert_edit WIDE, "l\x16ljjyP", 'abcbcdefgh|   あいうえ|abcbcdefgh', [0, 1]
    assert_edit 'あいうえ|abcdefgh', "\x16jylp", 'あいあうえ|abcdabefgh', [0, 6]
    assert_edit 'あいうえ|abcdefgh', "\x16ljy$p", 'あいうえあ |abcdefghabc', [0, 12]
  end

  def test_paste_keeps_the_text_after_a_short_row_aligned
    assert_edit 'abcd|abcd|abcd', "\x16ljyjj0p", 'abcd|abcd|aabbcd| ab'
    assert_edit 'abcd|a|xyz', "l\x16ljjy03p", 'abcbcbcbcd|a    |xyzyzyzyz', [0, 1]
  end

  def test_paste_over
    assert_edit 'あいうえ|abcdefgh', "yll\x16ljp", 'ああ え|abあfgh', [0, 3]
    assert_edit 'あいうえ|abcdefgh', "\x16ljyl\x16ljp", 'ああ  え|ababcfgh', [0, 3]
    assert_edit 'abcdef|a|abcdef', "ylll\x16ljjp", 'abaef|a|abaef', [0, 2]
  end

  def test_insert_and_append
    assert_edit WIDE, "l\x16ljjIX\e", 'aXbcdefgh| Xあいうえ|aXbcdefgh', [0, 1]
    assert_edit WIDE, "ll\x16jjAX\e", 'abcXdefgh|あ Xいうえ|abcXdefgh', [0, 2]
    assert_edit 'abcdef|ab|abcdef', "lll\x16jjIX\e", 'abcXdef|ab|abcXdef', [0, 3]
    assert_edit 'abcdef|a|abcdef', "ll\x16ljjAX\e", 'abcdXef|a   X|abcdXef', [0, 2]
    assert_edit 'abcdef|ab|abcd', "ll\x16$jjAX\e", 'abcdefX|abX|abcdX', [0, 2]
    # The first line has to be extended.
    assert_edit 'abc|abcdef', "l\x16jlllAX\e", 'abc  X|abcdeXf', [0, 1]
  end

  # NeoVim leaves an invalid byte in the second line here.
  def test_append_after_a_wide_character_on_the_first_line
    assert_edit 'あいうえ|abcdefgh', "l\x16ljAX\e", 'あいうXえ|abcdeXfgh'
  end

  def test_change_is_repeated_on_every_line
    assert_edit 'abcdef|abcdef', "l\x16jcXY\x7F\e", 'aXcdef|aXcdef', [0, 1]
    assert_edit WIDE, "l\x16ljjcX\e", 'aXdefgh| X うえ|aXdefgh', [0, 1]
    assert_edit 'abcdef|a|abcdef', "ll\x16ljjcX\e", 'abXef|a|abXef', [0, 2]
    assert_edit 'abc|abc|abc', "\x16jcX\eu", 'abc|abc|abc'
  end

  def test_replace_and_change_case
    assert_edit 'あいうえ|abcdefgh', "l\x16ljrx", 'あxxx え|abxxxfgh', [0, 3]
    assert_edit 'abcdefgh|あいうえ', "l\x16ljrあ", 'aあ efgh| あ うえ', [0, 1]
    assert_edit WIDE, "l\x16ljjr\r", 'a|defgh| |うえ|a|defgh', [0, 0]
    assert_edit 'あいうえ|abcdefgh', "l\x16ljU", 'あいうえ|abCDEfgh', [0, 3]
  end

  def test_dollar_reaches_the_end_of_every_line
    assert_edit 'あいうえ|abcdefghijkl|ab', "l\x16$jjd", 'あ|ab|ab', [0, 0]
    assert_edit 'abcdef|abcd|abcdef', "l\x16$Gd", 'a|a|a', [0, 0]
    assert_edit 'abcdef|abcd|abcdef', "ll\x16$jjhd", 'ab|ab|ab'
  end

  def test_moving_to_a_shorter_line_keeps_the_block
    assert_edit 'abcdef|a|abcdef', "l\x16lljd", 'acdef|a|abcdef', [0, 1]
    assert_edit 'abcdef|a', "l\x16lljjd", 'acdef|a', [0, 1]
    assert_edit 'abcdef|abc', "\x16llljd", 'ef|'
    assert_edit 'abcdef|a|abcdef', "l\x16lljjd", 'aef|a|aef', [0, 1]
  end

  def test_tabs
    lines = ["\tx", 'abcdefg']
    sel = Rvim::Selection.from(:block, [0, 0], [1, 1], lines, tabstop: 4)
    assert_equal ["\t", 'abcd'], lines.map { |line| sel.block_row(line).text }

    lines = ['abcdefg', "a\tx"]
    sel = Rvim::Selection.from(:block, [0, 2], [1, 2], lines, tabstop: 4)
    assert_equal ['cde', '  x'], lines.map { |line| sel.block_row(line).text }

    assert_edit "a\tbcd|abcdefghijk", "ll\x16ljd", "a\td|abcdefghk", [0, 2]
    assert_edit "abcdefghij|a\tbcd|abcdefghij", "ll\x16ljjd", 'abefghij|a     bcd|abefghij', [0, 2]
    assert_edit "abcdefgh|a\tbcd|abcdefgh", "ll\x16jjIX\e", 'abXcdefgh|a X      bcd|abXcdefgh', [0, 2]
  end
end
