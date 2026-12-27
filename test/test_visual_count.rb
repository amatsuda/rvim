# frozen_string_literal: true

require_relative 'test_helper'

# `[count]v` and a count on repeating a visual change. Expected values
# were taken from NeoVim 0.13, which repeats the keys of a visual change
# and not, as Vim does, its size.
class TestVisualCount < Test::Unit::TestCase
  ALPHABET = [*'a'..'z'].join

  def assert_edit(text, keys, expected)
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.instance_variable_set(:@buffer_of_lines, text.split('|').map { |l| +l })
    editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      sym = editor.send(:synthesize_key, ch).method_symbol
      editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal expected, editor.buffer_of_lines.join('|'), keys
  end

  def test_without_a_previous_visual_operation
    assert_edit 'abcdefghij', '3vd', 'defghij'
    assert_edit 'a|b|c|d', '2Vd', 'c|d'
    assert_edit 'abcdefghij', "vl\e2vd", 'adefghij'
  end

  def test_multiplies_the_previous_area
    assert_edit 'abcdefghij', 'vly2vd', 'efghij'
    assert_edit 'あいうえおかき', 'vly2vd', 'おかき'
    assert_edit 'a|b|c|d|e|f|g', 'Vjy2Vd', 'e|f|g'
    assert_edit 'a|b|c|d|e|f|g', 'Vjy2vd', 'e|f|g'
    assert_edit 'abcdef|abcdef|abcdef|abcdef', "\x16ly2\x16d", 'ef|ef|abcdef|abcdef'
    assert_edit 'abcdefghij', 'vlyvd', 'bcdefghij'
  end

  def test_count_on_dot
    assert_edit ALPHABET, 'vd3.', ALPHABET[4..]
    assert_edit ALPHABET, 'vld2.', ALPHABET[7..]
    assert_edit ALPHABET, 'vld2..', ALPHABET[18..]
    assert_edit 'a|b|c|d|e|f|g|h', 'Vjd2.', 'h'
    assert_edit 'ab ab ab ab ab', "vlcX\ew2.", 'X X ab ab'
  end

  def test_plain_dot_repeats_the_keys
    assert_edit 'ab cdefg hi', 'viwdw.', '  hi'
    assert_edit 'a|b|c|d|e|f', 'Vjd.', 'e|f'
  end

  def test_iw_and_aw_extend_a_selection
    assert_edit 'ab cd ef gh', 'viwiwiwd', ' ef gh'
    assert_edit 'ab cd ef gh', 'vawawd', 'ef gh'
    assert_edit 'あい うえ お', 'viwiwiwd', ' お'
  end
end
