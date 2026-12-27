# frozen_string_literal: true

require_relative 'test_helper'

# Expected values were taken from NeoVim.
class TestDotRepeatCount < Test::Unit::TestCase
  LINES = 'a|b|c|d|e|f'

  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
  end

  def assert_repeat(text, keys, expected, register = nil)
    @editor.instance_variable_set(:@buffer_of_lines, text.split('|').map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.instance_variable_set(:@undo_redo_history, [[@editor.buffer_of_lines.map(&:dup), 0, 0]])
    @editor.instance_variable_set(:@undo_redo_index, 0)
    @editor.config.editing_mode = :vi_command
    @editor.write_register('old', :char)
    keys.each_char do |ch|
      sym = @editor.send(:synthesize_key, ch).method_symbol
      @editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal expected, @editor.buffer_of_lines.join('|'), keys
    assert_equal register, @editor.read_register.text, keys if register
  end

  def test_dot_keeps_the_count
    assert_repeat 'abcdefghij', '3x.', 'ghij', 'def'
    assert_repeat 'abcdefghij', '3x..', 'j', 'ghi'
    assert_repeat [*'a'..'z'].join, '12x.', 'yz'
    assert_repeat LINES, '2dd.', 'e|f', "c\nd"
    assert_repeat 'a b c d e f g h', '2dw.', 'e f g h'
    assert_repeat 'xy', 'yl2p.', 'xxxxxy'
    assert_repeat 'abcdefgh', "2sZ\el.", 'ZZefgh'
  end

  def test_a_count_on_dot_replaces_the_recorded_one
    assert_repeat 'abcdefghij', '3x2.', 'fghij', 'de'
    assert_repeat 'abcdefghij', '3x2..', 'hij', 'fg'
    assert_repeat 'abcdefghij', 'x3.', 'efghij', 'bcd'
    assert_repeat LINES, '2dd1.', 'd|e|f', 'c'
    assert_repeat LINES, 'dd2.', 'd|e|f', "b\nc"
  end

  def test_a_motion_count_is_not_part_of_the_change
    assert_repeat 'abcdefghij', '3lx.', 'abcfghij'
    assert_repeat 'abcdefghij', 'x3l.', 'bcdfghij'
  end

  def test_dot_keeps_the_register
    assert_repeat 'abcdefghij', '"q2x.', 'efghij'
    assert_equal 'cd', @editor.read_register('q').text
    assert_repeat 'abcdefghij', '"q2x3.', 'fghij'
    assert_equal 'cde', @editor.read_register('q').text
    assert_repeat LINES, '"_dd.', 'c|d|e|f', 'old'
  end

  def test_operator_and_motion_counts_multiply
    assert_repeat 'a b c d e f g h', '2d3w', 'g h'
    assert_repeat LINES, 'd2d', 'c|d|e|f'
    assert_repeat LINES, '2d2d', 'e|f'
    assert_repeat LINES, 'd2dx', '|d|e|f'
    assert_repeat 'a b c d e', "2c2wX\e", 'X e'
  end

  def test_a_count_on_dot_replaces_the_motion_count
    assert_repeat 'a b c d e f g h i', 'd2w3.', 'f g h i'
    assert_repeat 'a b c d e f g h i', '2d2w3.', 'h i'
    assert_repeat 'a b c d e f g h i j k l', 'd2w3..', 'i j k l'
    assert_repeat 'a b c d e f g h i', '"qd2w3.', 'f g h i'
    assert_repeat 'a|b|c|d|e|f|g|h', 'd2j1.', 'f|g|h'
  end

  def test_a_dot_as_the_target_is_part_of_the_change
    assert_repeat 'a.b.c.d', 'df..', 'c.d'
    assert_repeat 'a.b.c.d.e', 'df.2.', 'd.e'
    assert_repeat 'aa.bb.c', "ct.X\eww.", 'X.X.c'
    assert_repeat 'abc', 'r.l.', '..c'
  end

  def test_undo_and_redo_are_not_repeated
    assert_repeat 'abc', 'xu.', 'bc'
    assert_repeat 'abc', "xu\x12.", 'c'
    assert_repeat LINES, 'ddjxu.', 'b||d|e|f'
    assert_repeat 'abcd', 'x2u.', 'bcd'
  end
end
