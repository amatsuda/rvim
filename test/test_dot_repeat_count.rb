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
end
